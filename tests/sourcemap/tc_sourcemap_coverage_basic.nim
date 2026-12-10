discard """
  action: "run"
  targets: "c"
"""

## Property test: every expression in a small focused Nim program
## must be covered by the JSON sourcemap.
##
## At M1 (`sourcemap-v3-merge-into`), the refactor preserves V2's
## marker-based emit, which is per-line granular. The basic test
## program below has one meaningful expression per line, so a
## per-line marker model trivially gives 100% coverage. This is the
## "smoke check" that the property-test framework is wired up and
## that the marker design isn't dropping mappings on simple input.

import std/[os, osproc, strutils, sequtils, assertions]

import sourcemap_coverage_helpers

const
  testsDir = currentSourcePath().parentDir
  buildDir = testsDir / "build_tc_sourcemap_coverage_basic"

const testProgram = """
proc add(a, b: int): int =
  result = a + b

proc multiply(a, b: int): int =
  result = a * b

when isMainModule:
  let x = add(3, 4)
  let y = multiply(x, 2)
  echo y
"""

proc main() =
  let nim = getCurrentCompilerExe()
  let nimcache = buildDir / "nimcache"
  let srcFile = buildDir / "test_prog.nim"
  let outFile = buildDir / "test_prog"

  removeDir(buildDir)
  createDir(buildDir)
  writeFile(srcFile, testProgram)

  let cmd = nim & " c --nimcache:" & nimcache &
    " --sourcemap:on --hints:off -o:" & outFile & " " & srcFile
  let (output, exitCode) = execCmdEx(cmd)
  doAssert exitCode == 0, "Compilation failed:\n" & output

  # V3 sourcemap: per-`.c` `.map` sidecars live in the nimcache dir.
  # Verify at least one was produced before walking them.
  var foundMaps = 0
  for f in walkDir(nimcache):
    if f.path.endsWith(".c.map"): inc foundMaps
  doAssert foundMaps > 0,
    "No V3 `.map` sidecars in " & nimcache & "; build dir:\n" &
      toSeq(walkDirRec(buildDir)).join("\n")

  let cov = verifyCoverage(srcFile, nimcache, strictness = "strict")

  echo "[basic-coverage] total expressions: ", cov.total
  echo "[basic-coverage] covered:           ", cov.covered
  echo "[basic-coverage] uncovered:         ", cov.uncovered
  echo "[basic-coverage] coverage:          ",
       formatFloat(cov.coveragePercent, ffDecimal, 2), "%"

  if cov.uncovered > 0:
    cov.reportMissing(20)

  # Every expression of this small program must be covered: one
  # uncovered position fails the test. An empty denominator would make
  # the check pass vacuously, so it fails the test too.
  doAssert cov.total > 0,
    "no expression positions were collected from " & srcFile
  doAssert cov.ok,
    "basic coverage below 100%: " & $cov.uncovered & " of " & $cov.total &
      " expressions uncovered (" &
      formatFloat(cov.coveragePercent, ffDecimal, 2) & "%)"

  echo "Basic sourcemap coverage test passed"

when isMainModule:
  # `buildDir` lies inside this test category, and testament collects every
  # `t*.nim` under it recursively (`isTestFile` in testament/categories.nim),
  # so the generated `test_prog.nim` would run as an extra test on the next
  # `koch tests cat sourcemap` if it were left behind, pass or fail.
  try:
    main()
  finally:
    removeDir(buildDir)
