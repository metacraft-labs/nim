discard """
  action: "run"
  targets: "c"
"""

## Stress-test the C sourcemap coverage on a curated 200+ line Nim
## program, `tests/system/tsystem_misc.nim`.
##
## `sourcemap_coverage_helpers` leaves the positions that generate no C
## bytes (template and macro bodies, field declarations, compile-time
## constants of `system`) out of the denominator, and cgen gives the
## line of every remaining position a segment, so the test requires full
## coverage: one uncovered position fails it. A lower floor lets real
## regressions through. Without the segment `genSingleVar`
## (`ccgstmts.nim`) records for each `var`/`let` statement, for
## instance, only the two positions of the program's multi-line `var`
## section are lost, which a 99% floor still accepts.

import std/[os, osproc, strutils, assertions]

import sourcemap_coverage_helpers

const
  testsDir = currentSourcePath().parentDir
  buildDir = testsDir / "build_tc_sourcemap_coverage_bigprogram"
  sourceFile = testsDir.parentDir / "system" / "tsystem_misc.nim"

proc main() =
  doAssert fileExists(sourceFile), "missing source: " & sourceFile

  let nim = getCurrentCompilerExe()
  let nimcache = buildDir / "nimcache"
  let srcCopy = buildDir / "big_prog.nim"
  let outFile = buildDir / "big_prog"

  removeDir(buildDir)
  createDir(buildDir)
  copyFile(sourceFile, srcCopy)

  let cmd = nim & " c --nimcache:" & nimcache &
    " --sourcemap:on --hints:off -o:" & outFile & " " & srcCopy
  let (output, exitCode) = execCmdEx(cmd)
  doAssert exitCode == 0, "Compilation failed:\n" & output

  # V3: per-`.c` sidecars in nimcache. Aggregate across all of them
  # that reference the test source.
  var foundMaps = 0
  for f in walkDir(nimcache):
    if f.path.endsWith(".c.map"): inc foundMaps
  doAssert foundMaps > 0,
    "No V3 `.map` sidecars produced in " & nimcache

  let cov = verifyCoverage(srcCopy, nimcache, strictness = "strict")

  echo "[bigprogram-coverage] source:    ", sourceFile
  echo "[bigprogram-coverage] total:     ", cov.total
  echo "[bigprogram-coverage] covered:   ", cov.covered
  echo "[bigprogram-coverage] uncovered: ", cov.uncovered
  echo "[bigprogram-coverage] coverage:  ",
       formatFloat(cov.coveragePercent, ffDecimal, 2), "%"

  if cov.uncovered > 0:
    cov.reportMissing(30)

  doAssert cov.total > 0,
    "no expression positions were collected from " & srcCopy
  doAssert cov.ok,
    "big-program coverage below 100%: " & $cov.uncovered & " of " &
      $cov.total & " expressions uncovered (" &
      formatFloat(cov.coveragePercent, ffDecimal, 2) & "%)"

  echo "Big-program sourcemap coverage test passed"

when isMainModule:
  main()
