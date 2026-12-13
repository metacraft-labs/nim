discard """
  targets: "c"
  joinable: false
"""

# Two ways a test program's command line is not `std/unittest`'s:
#
# * A command line for a protocol or an entry selector (first argument
#   `--exec-protocol=<id>`, `--entrypoint=<name>`, `--entrypoint` or
#   `--entrypoint <name>`) given to a classic build without nim-entrypoints.
#   It is meant for a test-only build of the program's tests, so the first
#   `suite` or `test` refuses it: no test runs, standard error says the
#   binary is not a test-only build and names `-d:entrypoint=tests` and
#   `--import:unittest_entry`, no answer file is written, no exit procedure
#   runs, and the exit code is 64. With nim-entrypoints, or once it has
#   taken the arguments, nothing is refused.
# * `disableParamFiltering()`: `std/unittest` then reads no argument at all,
#   the runner flags and `NIMTEST_RESULT_FILE` included, claims no standard
#   output, and runs every test.
#
# The programs under test are fixtures written and compiled here, because a
# refused run ends its process with exit code 64 and this binary has to
# pass.
#
# Why a stand-in for nim-entrypoints rather than nim-entrypoints itself: the
# standard library's test suite cannot depend on a package outside this
# repository (`tunittest_exec_protocol` runs the real one when its checkout
# sits next to this repository). What `std/unittest` looks for is two
# names visible where a `suite` or `test` is written: `entryArgs` and
# `parseSelector`, or the tests entry's `frameworkArgs` and `testsSelected`
# (a module that writes a `tests:` block may import that entry alone). Each
# stand-in declares one of the two pairs, with nim-entrypoints'
# signatures, and nothing else.
#
# Negative controls: each refused command line is paired with command lines
# that are the program's own (no argument, a runner flag, the selector as a
# later argument, a near miss of its spelling), which must run the tests.

import std/[assertions, envvars, os, osproc, strutils, syncio, tempfiles]

type Run = tuple[outp, errp: string, exitCode: int]

var buildDir: string
let
  here = currentSourcePath().parentDir
  libDir = here.parentDir.parentDir / "lib"

const
  refusal = "not a test-only build"
  defineHint = "-d:entrypoint=tests"
  importHint = "--import:unittest_entry"
  exitProcMark = "exit procedure ran"

  plainSource = """
import std/[exitprocs, syncio, unittest]

addExitProc(proc () = stderr.writeLine "exit procedure ran")
echo "module code"

suite "s":
  echo "suite body"
  test "a":
    echo "marker: s::a"
  test "b":
    echo "marker: s::b"
    skip("not here")
"""
    ## A classic program: module code, a suite with a body, two tests and
    ## an exit procedure that says when it runs.

  topLevelSource = """
import std/[syncio, unittest]

echo "module code"

test "alone":
  echo "marker: ::alone"
"""
    ## The first `test` outside any suite refuses too.

  disabledSource = """
import std/[syncio, unittest]

disableParamFiltering()

suite "s":
  echo "suite body"
  test "a":
    echo "marker: s::a"
  test "b":
    echo "marker: s::b"
"""
    ## A program that reads its arguments itself.

  earlySource = """
import std/[syncio, unittest]

# A failing `check` outside any test reads the command line before the
# program hands it over.
check 1 + 1 == 3
disableParamFiltering()

suite "s":
  test "a":
    echo "marker: s::a"
"""
    ## A program that hands its arguments over after `std/unittest` met
    ## them.

  earlyListSource = """
import std/[syncio, unittest]

# A failing `check` outside any test reads `--list` as a runner flag before
# the program hands the command line over; the listing stays in force.
check 1 + 1 == 3
disableParamFiltering()

suite "s":
  echo "suite body"
  test "a":
    echo "marker: s::a"
"""
    ## A program that hands its arguments over after a runner flag was read.

  standinSource = """
proc entryArgs*(): seq[string] =
  ## nim-entrypoints' signature; never called by `std/unittest`.
  @[]

proc parseSelector*(argv: openArray[string]): tuple[name: string, taken: int] =
  ## nim-entrypoints' signature; never called by `std/unittest`.
  ("", 0)
"""

  testsStandinSource = """
proc testsSelected*(): bool =
  ## nim-entrypoints' signature: the tests entry was not selected.
  false

proc frameworkArgs*(): seq[string] =
  ## nim-entrypoints' signature; not called while `testsSelected` is false.
  @[]
"""

  helperSource = """
import std/[syncio, unittest]

proc helperTests*() =
  # Written in a module that does not import the stand-in.
  suite "helper":
    test "h":
      echo "marker: helper::h"
"""

  linkedSource = """
import std/[syncio, unittest]
import standin, helper

when defined(helperFirst):
  helperTests()

suite "s":
  test "a":
    echo "marker: s::a"

when not defined(helperFirst):
  helperTests()
"""
    ## Tests written where the stand-in is visible, and tests written in a
    ## module where it is not, run after (or, with `-d:helperFirst`, before)
    ## the first ones.

  linkedTestsSource = """
import std/[syncio, unittest]
import teststandin

suite "s":
  test "a":
    echo "marker: s::a"
  test "b":
    echo "marker: s::b"
"""
    ## Tests written where only the tests entry's names are visible.

proc compileProgram(source, name: string;
                    extra: openArray[string] = []): string =
  ## Writes `source` as `<name>.nim` in its own directory under the build
  ## directory (beside `standin.nim` and `helper.nim`) and compiles it as a
  ## user would, outside `tests/`, with this repository's library.
  let dir = buildDir / name
  createDir(dir)
  writeFile(dir / "standin.nim", standinSource)
  writeFile(dir / "teststandin.nim", testsStandinSource)
  writeFile(dir / "helper.nim", helperSource)
  writeFile(dir / (name & ".nim"), source)
  result = dir / addFileExt(name, ExeExt)
  var command = quoteShell(getCurrentCompilerExe()) &
    " c --hints:off --verbosity:0 --lib:" & quoteShell(libDir) &
    " --nimcache:" & quoteShell(dir / "nimcache") &
    " -o:" & quoteShell(result)
  for arg in extra:
    command.add " " & quoteShell(arg)
  command.add " " & quoteShell(dir / (name & ".nim"))
  let compiled = execCmdEx(command)
  doAssert compiled.exitCode == 0, command & "\n" & compiled.output

proc run(binary: string; args: openArray[string];
         env: openArray[(string, string)] = []): Run =
  ## Runs `binary` with `args`, standard output and standard error apart.
  let errPath = buildDir / "stderr.txt"
  var cmd = ""
  for (k, v) in env:
    cmd.add k & "=" & quoteShell(v) & " "
  cmd.add quoteShell(binary)
  for arg in args:
    cmd.add " " & quoteShell(arg)
  cmd.add " 2>" & quoteShell(errPath) & " </dev/null"
  let ran = execCmdEx(cmd, options = {poEvalCommand, poUsePath})
  let errText = if fileExists(errPath): readFile(errPath) else: ""
  if fileExists(errPath):
    removeFile(errPath)
  result = (ran.output, errText, ran.exitCode)

proc describe(r: Run): string =
  "exit " & $r.exitCode & "\n--- stdout\n" & r.outp & "\n--- stderr\n" & r.errp

proc expectContains(haystack, needle: string) =
  doAssert haystack.contains(needle), haystack & "\nmissing: " & needle

proc expectNotContains(haystack, needle: string) =
  doAssert not haystack.contains(needle), haystack & "\nunexpected: " & needle

proc markersRun(r: Run): seq[string] =
  ## The tests whose bodies ran, from their markers on standard output.
  for line in r.outp.splitLines:
    let at = line.find("marker: ")
    if at >= 0:
      result.add line.substr(at + "marker: ".len)

proc refusedLines(): seq[seq[string]] =
  ## Every spelling of a command line for a protocol or an entry selector,
  ## with and without what would follow it.
  let answer = buildDir / "answer.json"
  @[@["--exec-protocol=test/2"],
    @["--exec-protocol=test/2", "--out=" & answer, "--list"],
    @["--exec-protocol=test/2", "--out=" & answer, "--run-exact=a"],
    @["--exec-protocol=help-json/1"],
    @["--entrypoint=tests"],
    @["--entrypoint=tests", "--list"],
    @["--entrypoint=main"],
    @["--entrypoint"],
    @["--entrypoint", "tests"],
    @["--entrypoint", "tests", "s::a"]]

proc checkRefused(binary, label: string; firstOutput: string) =
  ## Every refused command line: exit 64, no test, the message on standard
  ## error naming the define and the adapter import, no answer file, no
  ## `NIMTEST_RESULT_FILE`, no exit procedure, and on standard output only
  ## what the module code wrote before the first `suite` or `test`.
  let answer = buildDir / "answer.json"
  let resultFile = buildDir / "result.json"
  for args in refusedLines():
    let r = run(binary, args, [("NIMTEST_RESULT_FILE", resultFile)])
    let what = label & " " & $args & ": " & describe(r)
    doAssert r.exitCode == 64, what
    doAssert markersRun(r).len == 0, what
    doAssert r.outp == firstOutput, what
    expectContains r.errp, refusal
    expectContains r.errp, defineHint
    expectContains r.errp, importHint
    # The argument that was refused is named.
    expectContains r.errp, "unittest: " & args[0] & ": "
    expectNotContains r.errp, exitProcMark
    doAssert not fileExists(answer), what
    doAssert not fileExists(resultFile), what

proc checkOwnCommandLines(binary, label: string) =
  ## The program's own command lines still run its tests: the refusal reads
  ## the first argument only, and its exact spellings only.
  let plain = run(binary, [])
  doAssert plain.exitCode == 0, label & ": " & describe(plain)
  doAssert markersRun(plain) == @["s::a", "s::b"], label & ": " & describe(plain)
  expectContains plain.errp, exitProcMark
  for args in [@["s::a", "--entrypoint=tests"], @["s::a", "--exec-protocol=test/2"]]:
    let r = run(binary, args)
    doAssert r.exitCode == 0, label & " " & $args & ": " & describe(r)
    doAssert markersRun(r) == @["s::a"], label & " " & $args & ": " & describe(r)
  # Near misses are positional filters that select nothing.
  for args in [@["--entrypoints"], @["--exec-protocol"], @["--entrypointx=tests"]]:
    let r = run(binary, args)
    doAssert r.exitCode == 0, label & " " & $args & ": " & describe(r)
    expectNotContains r.errp, refusal
    doAssert markersRun(r).len == 0, label & " " & $args & ": " & describe(r)
  let listed = run(binary, ["--list"])
  doAssert listed.exitCode == 0, label & ": " & describe(listed)
  doAssert listed.outp == "module code\ns::a\ns::b\n", label & ": " & describe(listed)

proc checkClassicRefuses() =
  # The classic builds: no define, an entry list that is not `tests` alone,
  # and `-d:testutils_test_build`, which keeps `-d:entrypoint=tests` classic.
  for (name, define) in [("plain", newSeq[string]()),
      ("plain_main_tests", @["-d:entrypoint=main,tests"]),
      ("plain_testutils", @["-d:entrypoint=tests", "-d:testutils_test_build"])]:
    let binary = compileProgram(plainSource, name, define)
    checkRefused(binary, name, "module code\n")
    checkOwnCommandLines(binary, name)
  let alone = compileProgram(topLevelSource, "top_level")
  checkRefused(alone, "top_level", "module code\n")
  let r = run(alone, [])
  doAssert r.exitCode == 0 and markersRun(r) == @["::alone"], describe(r)

proc checkNimEntrypointsOwns() =
  # With nim-entrypoints visible where the first `suite` is written, the
  # arguments are its own: nothing is refused, and the tests written later
  # in a module that does not see it run too.
  for define in [newSeq[string](), @["-d:entrypoint=main,tests"]]:
    let binary = compileProgram(linkedSource, "linked" & $define.len, define)
    for args in refusedLines() & @[newSeq[string](), @["--list"]]:
      let r = run(binary, args)
      let what = $define & " " & $args & ": " & describe(r)
      doAssert r.exitCode == 0, what
      expectNotContains r.errp, refusal
      doAssert markersRun(r) == @["s::a", "helper::h"], what
  # A module that sees only the tests entry's names has nim-entrypoints
  # too.
  let testsOnly = compileProgram(linkedTestsSource, "linked_tests",
    ["-d:entrypoint=main,tests"])
  for args in refusedLines() & @[newSeq[string](), @["--list"]]:
    let r = run(testsOnly, args)
    let what = "tests entry only " & $args & ": " & describe(r)
    doAssert r.exitCode == 0, what
    expectNotContains r.errp, refusal
    doAssert markersRun(r) == @["s::a", "s::b"], what
  # The tests written where the stand-in is not visible run first: there
  # the program has no nim-entrypoints, so they refuse.
  let first = compileProgram(linkedSource, "helper_first", ["-d:helperFirst"])
  let r = run(first, ["--entrypoint=tests"])
  doAssert r.exitCode == 64, describe(r)
  expectContains r.errp, refusal
  doAssert markersRun(r).len == 0, describe(r)

proc checkFilteringDisabled() =
  # After `disableParamFiltering()` no argument is read: no runner flag, no
  # positional filter, no `NIMTEST_RESULT_FILE`, and no refusal. Standard
  # output is not claimed, every test runs, and nothing is written.
  let binary = compileProgram(disabledSource, "disabled")
  let resultFile = buildDir / "disabled-result.json"
  let catalogFile = buildDir / "disabled-catalog.json"
  for args in @[@["--list"], @["--list-json"], @["--catalog", "-"],
                @["--catalog", catalogFile], @["--catalog=" & catalogFile],
                @["--run", "s::a"], @["--run=s::b"], @["--run"],
                @["s::a"], @["--exec-protocol=test/2"],
                @["--entrypoint=tests"], @["--entrypoint", "tests"],
                newSeq[string]()]:
    let r = run(binary, args, [("NIMTEST_RESULT_FILE", resultFile)])
    let what = $args & ": " & describe(r)
    doAssert r.exitCode == 0, what
    doAssert markersRun(r) == @["s::a", "s::b"], what
    # Nothing claimed standard output: the suite body is still there, and
    # no document is anywhere.
    expectContains r.outp, "suite body"
    for stream in [r.outp, r.errp]:
      for line in stream.splitLines:
        doAssert line notin ["s::a", "s::b"], what
      expectNotContains stream, "{\"tests\":"
      expectNotContains stream, "{\"version\":"
    expectNotContains r.errp, refusal
    doAssert not fileExists(resultFile), what & "\nwrote " & resultFile
    doAssert not fileExists(catalogFile), what & "\nwrote " & catalogFile
  # Handed over after a failing `check` met a command line for a protocol:
  # the tests run all the same (the exit code is the failed check's).
  let early = compileProgram(earlySource, "early")
  for args in [@["--exec-protocol=test/2"], @["--entrypoint=tests"]]:
    let r = run(early, args)
    doAssert r.exitCode == 1, $args & ": " & describe(r)
    doAssert markersRun(r) == @["s::a"], $args & ": " & describe(r)
    expectNotContains r.errp, refusal
  # Handed over after `--list` was read as a runner flag: the listing stays,
  # and so does its claim on standard output, which holds the document
  # alone.
  let earlyList = compileProgram(earlyListSource, "early_list")
  let listed = run(earlyList, ["--list"])
  doAssert listed.outp == "s::a\n", describe(listed)
  expectContains listed.errp, "suite body"
  doAssert markersRun(listed).len == 0, describe(listed)

proc main() =
  doAssert dirExists(libDir), "Nim library directory not found at: " & libDir
  buildDir = createTempDir("tunittest_not_addressed_", "")
  try:
    checkClassicRefuses()
    checkNimEntrypointsOwns()
    checkFilteringDisabled()
  finally:
    removeDir(buildDir)

main()
