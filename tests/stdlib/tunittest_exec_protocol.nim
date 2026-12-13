discard """
  targets: "c"
  joinable: false
"""

# `std/unittest` has no test-only mode: it writes no Executable Protocol Note
# and answers no protocol in any build, `-d:entrypoint=tests` included (a
# test-only build of a program's tests needs an adapter outside the standard
# library, added with `--import:unittest_entry`). What this suite checks is
# what every build does with a command line that is not its own:
#
# * after `--exec-protocol=<id>` or `--entrypoint[=<name>]` as the first
#   argument, none of the classic flags is read, no positional argument is a
#   filter and `NIMTEST_RESULT_FILE` is not read; without nim-entrypoints
#   the program then runs no test and exits with 64
#   (`tunittest_not_addressed` covers that refusal in detail);
# * a program that runs no `suite` or `test` reads no argument at all;
# * a program whose arguments belong to nim-entrypoints, represented by
#   `munittest_exec_protocol_standin` (see there for why a stand-in), takes
#   its filters and leaves its standard output alone.
#
# The programs under test are fixtures compiled here, because one of them
# carries a failing test on purpose and this binary has to pass:
# `munittest_exec_protocol_fixture` (through `std/unittest` alone) and
# `munittest_exec_protocol_linked_fixture` (through the stand-in).
#
# Negative controls: every build is checked for the absence of a note with
# a minimal ELF note reader (below), which first reads a note written by
# hand; each refused command line is paired with the classic command line,
# which must run the tests. This suite runs on Linux.

import std/[assertions, os, osproc, strutils, syncio, tempfiles]

type Run = tuple[outp, errp: string, exitCode: int]

var buildDir: string
let here = currentSourcePath().parentDir

proc compileSource(nim, libDir, source, name: string;
                   extra: openArray[string] = []; backend = "c";
                   expectFailure = false): tuple[exe, output: string] =
  ## Compiles `source` (already in the build directory) as a user would,
  ## outside `tests/`, without this directory's test configuration.
  result.exe = buildDir / addFileExt(name, ExeExt)
  var command = quoteShell(nim) & " " & backend & " --hints:off --verbosity:0" &
    " --lib:" & quoteShell(libDir) &
    " --nimcache:" & quoteShell(buildDir / (name & "_nimcache")) &
    " -o:" & quoteShell(result.exe)
  for arg in extra:
    command.add " " & quoteShell(arg)
  command.add " " & quoteShell(source)
  let compiled = execCmdEx(command)
  result.output = compiled.output
  if expectFailure:
    doAssert compiled.exitCode != 0, "compiled, but must not:\n" & command
  else:
    doAssert compiled.exitCode == 0, command & "\n" & compiled.output
    doAssert fileExists(result.exe), "compiler did not produce " & result.exe

proc place(fixture, dir: string): string =
  ## Copies the fixture `fixture` into `dir`.
  createDir(dir)
  result = dir / fixture
  writeFile(result, readFile(here / fixture))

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

# ---------------------------------------------------------------------------
# Reading notes
# ---------------------------------------------------------------------------

proc u16(s: string; at: int): int =
  int(s[at].uint8) or (int(s[at + 1].uint8) shl 8)

proc u32(s: string; at: int): int =
  u16(s, at) or (u16(s, at + 2) shl 16)

proc u64(s: string; at: int): int =
  u32(s, at) or (u32(s, at + 4) shl 32)

proc elfNoteDocuments(path: string): seq[string] =
  ## The documents of every `EXECPROTO` type-1 record in every `SHT_NOTE`
  ## section of a little-endian ELF64 image: the minimal reader this suite
  ## needs (the layout is the System V gABI's note section,
  ## https://refspecs.linuxfoundation.org/elf/gabi4+/ch5.pheader.html#note_section).
  let s = readFile(path)
  doAssert s.len > 64 and s[0 .. 3] == "\x7fELF" and s[4] == '\x02' and
    s[5] == '\x01', path & " is not a little-endian ELF64 image"
  let shoff = u64(s, 0x28)
  let shentsize = u16(s, 0x3A)
  let shnum = u16(s, 0x3C)
  for i in 0 ..< shnum:
    let sh = shoff + i * shentsize
    if u32(s, sh + 4) != 7: # SHT_NOTE
      continue
    let offset = u64(s, sh + 0x18)
    let size = u64(s, sh + 0x20)
    var at = offset
    while at + 12 <= offset + size:
      let namesz = u32(s, at)
      let descsz = u32(s, at + 4)
      let kind = u32(s, at + 8)
      let nameAt = at + 12
      let descAt = nameAt + ((namesz + 3) and not 3)
      if namesz == 10 and kind == 1 and s[nameAt ..< nameAt + 9] == "EXECPROTO":
        var doc = s[descAt ..< descAt + descsz]
        if doc.endsWith('\0'):
          doc.setLen(doc.len - 1)
        result.add doc
      if namesz == 0 and descsz == 0 and kind == 0:
        break # padding
      at = descAt + ((descsz + 3) and not 3)

proc documentIds(doc: string): seq[string] =
  ## The id lines of a document (`exec-protocols/1`, ids, an empty line).
  let lines = doc.split('\n')
  doAssert lines.len >= 2 and lines[0] == "exec-protocols/1", doc.escape
  for line in lines[1 .. ^1]:
    if line.len == 0:
      break
    result.add line

proc checkReaderSeesANote(nim, libDir: string) =
  ## The positive control of `checkNoNote`: a program that carries a note
  ## (a record written by hand, as the note's specification lays it out)
  ## is read by the same reader.
  let dir = buildDir / "note_source"
  createDir(dir)
  # The record's C, emitted as it is: a raw string, so `\n` reaches the C
  # compiler as an escape.
  const record = """static const struct {
  unsigned namesz, descsz, type;
  char name[12];
  char desc[28];
} withNoteRecord __attribute__((section(".note.exec-protocols"), used,
    aligned(4))) = {10, 26, 1, "EXECPROTO", "exec-protocols/1\ntest/2\n\n"};
"""
  const quotes = "\"\"\""
  writeFile(dir / "with_note.nim", "{.emit: " & quotes & "\n" & record &
    quotes & ".}\necho \"with note\"\n")
  let binary = compileSource(nim, libDir, dir / "with_note.nim",
    "with_note").exe
  let docs = elfNoteDocuments(binary)
  doAssert docs.len == 1, $docs
  doAssert documentIds(docs[0]) == @["test/2"], $docs

proc checkNoNote(binary: string) =
  ## `binary` carries no Executable Protocol Note.
  let docs = elfNoteDocuments(binary)
  doAssert docs.len == 0, binary & " carries a note: " & $docs

proc checkClassicFlagsNotRead(binary: string) =
  ## After `--exec-protocol=<id>` or `--entrypoint[=<name>]` as the first
  ## argument a build without nim-entrypoints reads none of its classic
  ## flags and no test filter, reads no `NIMTEST_RESULT_FILE`, runs no test,
  ## and writes no answer: the command line is not addressed to it. It
  ## refuses it at its first `test`, with exit code 64 and a message naming
  ## what a test-only build needs (`tunittest_not_addressed` covers the
  ## refusal itself).
  let resultFile = buildDir / "not-addressed-result.json"
  let catalogFile = buildDir / "not-addressed-catalog.json"
  for first in [@["--exec-protocol=test/2"], @["--entrypoint=tests"],
                @["--entrypoint", "tests"]]:
    for rest in [@["--list"], @["--list-json"], @["--catalog", "-"],
                 @["--catalog", catalogFile], @["--run", "math::skipped"],
                 @["--run=math::add"], @["math::add"], @[]]:
      let args = first & rest
      let r = run(binary, args, [("NIMTEST_RESULT_FILE", resultFile)])
      doAssert r.exitCode == 64, $args & ": " & describe(r)
      doAssert markersRun(r).len == 0, $args & ": " & describe(r)
      for document in ["::outside", "{\"tests\":", "{\"version\":"]:
        expectNotContains r.outp, document
        expectNotContains r.errp, document
      expectContains r.errp, "not a test-only build"
      # The refusal comes at the first `test`, ahead of the suite body.
      expectNotContains r.outp, "suite body noise"
      doAssert not fileExists(resultFile), $args & " wrote " & resultFile
      doAssert not fileExists(catalogFile), $args & " wrote " & catalogFile

proc checkClassicBuild(binary: string) =
  checkNoNote(binary)
  checkClassicFlagsNotRead(binary)
  # The classic command line, as before.
  let all = run(binary, [])
  doAssert all.exitCode == 1, describe(all)
  doAssert markersRun(all) == @["outside", "math::add", "math::mul",
    "math::skipped", "other::outer", "other::inner"], describe(all)
  let listed = run(binary, ["--list"])
  doAssert listed.exitCode == 0, describe(listed)
  doAssert listed.outp.startsWith("::outside\nmath::add\n"), describe(listed)
  let one = run(binary, ["--run", "math::skipped"],
    [("NIMTEST_RESULT_FILE", buildDir / "classic-result.json")])
  doAssert one.exitCode == 2, describe(one)
  expectContains readFile(buildDir / "classic-result.json"),
    "\"status\":\"SKIP\""
  let filtered = run(binary, ["math::add"])
  doAssert markersRun(filtered) == @["math::add"], describe(filtered)

proc checkNoTestRuns(nim, libDir: string) =
  ## A program that imports `std/unittest` and runs no `suite` or `test`
  ## reads no argument through it and keeps its standard output, whatever
  ## its command line: standard output is claimed only by the first `suite`
  ## or `test` that runs, and the refusal of a command line that is not its
  ## own comes from there too.
  let dir = buildDir / "no_test_runs"
  createDir(dir)
  writeFile(dir / "no_test_runs.nim", "import std/unittest\n\n" &
    "echo \"program output\"\n")
  for (name, define) in [("no_test_runs_tests_define", @["-d:entrypoint=tests"]),
      ("no_test_runs_classic", newSeq[string]())]:
    let binary = compileSource(nim, libDir, dir / "no_test_runs.nim", name,
      define).exe
    checkNoNote(binary)
    let resultFile = buildDir / (name & "-result.json")
    for args in [@["--list"], @["--list-json"], @["--catalog", "-"],
                 @["--exec-protocol=test/2", "--list"],
                 @["--exec-protocol=test/2"], @["--entrypoint=tests"],
                 @["--run"], @["--bogus"], @[]]:
      let r = run(binary, args, [("NIMTEST_RESULT_FILE", resultFile)])
      doAssert r.exitCode == 0, name & " " & $args & ": " & describe(r)
      doAssert r.outp == "program output\n", name & " " & $args & ": " &
        describe(r)
      doAssert r.errp.len == 0, name & " " & $args & ": " & describe(r)
      doAssert not fileExists(resultFile), $args & " wrote " & resultFile

proc checkLinked(binary: string) =
  # The stand-in owns the arguments: no note from std/unittest, no answer,
  # no claim on standard output, and its filters select the tests.
  checkNoNote(binary)
  let answer = buildDir / "linked-answer.json"
  let p = run(binary, ["--exec-protocol=test/2", "--out=" & answer, "--list"])
  doAssert p.exitCode == 0, describe(p)
  doAssert not fileExists(answer), describe(p)
  expectContains p.outp, "linked suite body"
  # A bare `--list`, or another classic document flag, is the program's own
  # (its `main:` answers it): std/unittest claims no standard output for it,
  # prints no classic document, and the program's own output stays there.
  for args in [@["--list"], @["--list-json"], @["--catalog", "-"]]:
    let own = run(binary, args)
    doAssert own.exitCode == 0, $args & ": " & describe(own)
    expectContains own.outp, "linked suite body"
    doAssert markersRun(own) == @["linked::first", "linked::second"],
      $args & ": " & describe(own)
    # The classic documents: a `--list` line is a bare `suite::test`, which
    # the markers only contain.
    for stream in [own.outp, own.errp]:
      for line in stream.splitLines:
        doAssert line notin ["linked::first", "linked::second"],
          $args & ": " & describe(own)
      expectNotContains stream, "{\"tests\":"
      expectNotContains stream, "{\"version\":"
    if args == @["--list"]:
      expectContains own.outp, "linked main listing"
    expectNotContains own.errp, "linked"
  # A person's form, as nim-entrypoints takes it: the selector, then what
  # it hands the framework. `--list` is not read as a classic flag.
  let all = run(binary, ["--entrypoint=tests", "--list"],
    [("STANDIN_TESTS_SELECTED", "1")])
  doAssert all.exitCode == 0, describe(all)
  doAssert markersRun(all) == @["linked::first", "linked::second"],
    describe(all)
  let filtered = run(binary, ["--entrypoint=tests", "linked::first"], [
    ("STANDIN_TESTS_SELECTED", "1"), ("STANDIN_FILTER", "linked::second")])
  doAssert markersRun(filtered) == @["linked::second"], describe(filtered)
  # Not selected: the stand-in hands no filter.
  let unselected = run(binary, [], [("STANDIN_FILTER", "linked::second")])
  doAssert markersRun(unselected) == @["linked::first", "linked::second"],
    describe(unselected)

proc main() =
  let nim = getCurrentCompilerExe()
  doAssert fileExists(nim), "compiler binary not found at: " & nim
  let libDir = here.parentDir.parentDir / "lib"
  doAssert dirExists(libDir), "Nim library directory not found at: " & libDir
  # The library holds no test-only mode.
  doAssert not fileExists(libDir / "std" / "private" / "unittestentry.nim")
  buildDir = createTempDir("tunittest_exec_protocol_", "")
  try:
    checkReaderSeesANote(nim, libDir)
    let fixture = place("munittest_exec_protocol_fixture.nim",
      buildDir / "fixture")
    # Every build is classic: no define, an entry list that is not `tests`
    # alone, `-d:entrypoint=tests` alone (the adapter is not added), and
    # `-d:testutils_test_build`.
    for (name, define) in [("classic", newSeq[string]()),
        ("classic_main_tests", @["-d:entrypoint=main,tests"]),
        ("classic_tests_define", @["-d:entrypoint=tests"]),
        ("classic_testutils", @["-d:entrypoint=tests",
          "-d:testutils_test_build"])]:
      checkClassicBuild(compileSource(nim, libDir, fixture, name, define).exe)

    # Another owner of the program's arguments: it takes them, and
    # std/unittest stands down, wherever the stand-in is imported ahead of
    # the first `suite`, and in a build with `-d:entrypoint=tests` as well.
    let linkedDir = buildDir / "linked"
    discard place("munittest_exec_protocol_standin.nim", linkedDir)
    let linked = place("munittest_exec_protocol_linked_fixture.nim", linkedDir)
    for (name, define) in [("linked_program", newSeq[string]()),
        ("linked_main_tests", @["-d:entrypoint=main,tests"]),
        ("linked_tests_define", @["-d:entrypoint=tests"]),
        ("linked_late_owner", @["-d:fixtureLateOwner"])]:
      checkLinked(compileSource(nim, libDir, linked, name, define).exe)

    checkNoTestRuns(nim, libDir)
  finally:
    removeDir(buildDir)

main()
