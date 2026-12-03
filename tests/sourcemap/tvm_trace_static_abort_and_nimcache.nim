discard """
  action: "run"
  targets: "c"
"""

## Regression tests for:
## 1. `nimsuggest tracestatic` & `traceexpand` when a compile-time `static:`
##    block or macro raises an unhandled `AssertionDefect` (e.g. `doAssert`):
##    the `.ct` trace must still be flushed/closed in `finally:` and reported,
##    and subsequent queries must not be suppressed by a stale `errorCounter`.
##    Also verifies cursor matching on the `static:` header line as well as
##    lines inside the block.
## 2. `nim c --sourcemap:on --nimcache:<fresh_dir>` when a module expands macros
##    or templates (like `std/unittest`): `expanded.nim` must be auto-created
##    before `fileInfoIdx` / semantic checks touch it (no `OSError: expanded.nim`).

import std/[os, osproc, assertions, strutils]

const
  testsDir = currentSourcePath().parentDir
  buildDir = testsDir / "build_tvm_trace_static_abort_and_nimcache"

const failingStaticSource = """
const WireSize = 7

static:
  let actual = WireSize
  echo "Computed wireSize = ", actual
  doAssert actual == 9, "Expected 9, got " & $actual
"""

const failingMacroSource = """
import std/macros

macro checkLayout(x: static int): untyped =
  result = newStmtList()
  doAssert x == 9, "macro layout mismatch: " & $x

checkLayout(7)
"""

const customNimcacheSource = """
import std/unittest

suite "custom nimcache sourcemap":
  test "expands unittest macros cleanly":
    let x = 2 + 2
    check x == 4
"""

proc readLE32(data: string, offset: int): uint32 =
  for i in 0..3:
    result = result or (uint32(data[offset + i]) shl (i * 8))

proc readLE64(data: string, offset: int): uint64 =
  for i in 0..7:
    result = result or (uint64(data[offset + i]) shl (i * 8))

proc verifyCtfsFile(path: string) =
  doAssert fileExists(path), "trace file missing: " & path
  let data = readFile(path)
  doAssert data.len >= 40, "trace file too small: " & $data.len & " bytes"
  doAssert data[0] == '\xC0' and data[1] == '\xDE' and
           data[2] == '\x72' and data[3] == '\xAC' and
           data[4] == '\xE2', "invalid CTFS magic in " & path
  doAssert uint8(data[5]) == 5, "unexpected CTFS version"
  doAssert readLE32(data, 8) >= 64, "invalid CTFS block size"
  doAssert readLE64(data, 16) > 0, "events.log has zero size in " & path

proc extractTracePath(output, needle: string): string =
  for line in output.splitLines():
    if needle in line and ".ct" in line:
      for part in line.split('\t'):
        if needle in part and ".ct" in part:
          return part.strip().strip(chars = {'"'})
  return ""

proc main() =
  let nim = getCurrentCompilerExe()
  let nimsuggestExe = nim.parentDir / "nimsuggest"
  doAssert fileExists(nimsuggestExe), "nimsuggest binary not found at: " & nimsuggestExe

  removeDir(buildDir)
  createDir(buildDir)

  # 1a. Failing static: block — test cursor on `static:` line (line 3) AND inside block (line 4, line 6).
  let staticFile = buildDir / "failing_static.nim"
  writeFile(staticFile, failingStaticSource)
  let staticCache = buildDir / "cache_static"
  createDir(staticCache)
  let staticCmd = quoteShell(nimsuggestExe) & " --stdin --v3 --nimcache:" &
    quoteShell(staticCache) & " " & quoteShell(staticFile)
  let staticInput =
    "tracestatic " & staticFile & ":3:0\n" &
    "tracestatic " & staticFile & ":4:0\n" &
    "tracestatic " & staticFile & ":6:0\n" &
    "quit\n"
  let (staticOut, staticExit) = execCmdEx(staticCmd, input = staticInput)
  doAssert staticExit >= 0 and staticExit < 128,
    "nimsuggest crashed on failing static: " & staticOut
  let staticTrace = extractTracePath(staticOut, "static_trace_")
  doAssert staticTrace.len > 0,
    "nimsuggest did not return a static_trace_*.ct on failing static block:\n" & staticOut
  verifyCtfsFile(staticTrace)
  # Ensure all three cursor positions (header line 3, body line 4, failing doAssert line 6) matched.
  var staticHits = 0
  for line in staticOut.splitLines():
    if "static_trace_" in line and ".ct" in line:
      inc staticHits
  doAssert staticHits == 3,
    "expected 3 tracestatic hits (lines 3, 4, 6), got " & $staticHits & ":\n" & staticOut
  echo "PASS: failing static: block flushed valid CTFS trace at ", staticTrace

  # 1b. Failing macro expansion — doAssert inside macro must still flush `.ct`.
  let macroFile = buildDir / "failing_macro.nim"
  writeFile(macroFile, failingMacroSource)
  let macroCache = buildDir / "cache_macro"
  createDir(macroCache)
  let macroCmd = quoteShell(nimsuggestExe) & " --stdin --v3 --nimcache:" &
    quoteShell(macroCache) & " " & quoteShell(macroFile)
  let (macroOut, macroExit) = execCmdEx(macroCmd,
    input = "traceexpand " & macroFile & ":7:0\nquit\n")
  doAssert macroExit >= 0 and macroExit < 128,
    "nimsuggest crashed on failing macro: " & macroOut
  let macroTrace = extractTracePath(macroOut, "macro_trace_")
  doAssert macroTrace.len > 0,
    "nimsuggest did not return a macro_trace_*.ct on failing macro:\n" & macroOut
  verifyCtfsFile(macroTrace)
  echo "PASS: failing macro flushed valid CTFS trace at ", macroTrace

  # 2. Fresh custom --nimcache under --sourcemap:on must auto-create expanded.nim.
  let smapFile = buildDir / "custom_nimcache_smap.nim"
  writeFile(smapFile, customNimcacheSource)
  let freshCache = buildDir / "fresh_custom_nc"
  let outBin = buildDir / "custom_nimcache_smap"
  let smapCmd = quoteShell(nim) & " c --sourcemap:on --nimcache:" &
    quoteShell(freshCache) & " -o:" & quoteShell(outBin) & " " & quoteShell(smapFile)
  let (smapOut, smapExit) = execCmdEx(smapCmd)
  doAssert smapExit == 0,
    "nim c --sourcemap:on --nimcache:<fresh> failed (exit " & $smapExit & "):\n" & smapOut
  doAssert fileExists(freshCache / "expanded.nim"),
    "expanded.nim was not created in custom nimcache: " & freshCache
  echo "PASS: --sourcemap:on auto-created expanded.nim in fresh --nimcache"

  removeDir(buildDir)

main()
