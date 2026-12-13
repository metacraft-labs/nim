discard """
  targets: "c"
  joinable: false
"""

# `std/unittest` answers the `test/1` protocol of the Executable Protocol Note
# in a test-only build (`-d:entrypoint=tests`): it runs each test where it is
# declared, skipping the ones not selected, writes the program's note, and
# keeps the classic command line. Its tests entry is declared in a module of
# its own (`std/private/unittestentry`), as one that cannot be combined with
# another entry point, so a test-only program that also puts another entry
# point in the program does not compile. A classic build compiles none of
# that module, writes no note and answers no protocol. In every build, the
# classic flags are not read after `--exec-protocol=<id>` or `--entrypoint`.
#
# The programs under test are fixtures compiled here, because one of them
# carries a failing test on purpose and this binary has to pass:
#
# * `munittest_exec_protocol_fixture`, through `std/unittest` alone, compiled
#   test-only (inside a Nimble package, so its tests have a package name),
#   classic, and with defines that make a test end the process.
# * `munittest_exec_protocol_shapes_fixture`: nested suites, a loop of tests,
#   a block around a test, a procedure in a suite and module code.
# * `munittest_exec_protocol_linked_fixture`, whose arguments belong to a
#   stand-in for nim-entrypoints (see `munittest_exec_protocol_standin` for
#   why a stand-in), and `munittest_exec_protocol_combinable`, a stand-in for
#   any library that declares an entry point that can be combined.
#
# The vendored copy of nim-exec-protocols is checked against the blob ids
# its VENDORED.md lists, and a second copy of it, at another path, stands in
# for the package: the two share one registry and write records that do not
# clash, also in the C generated for MSVC.
#
# When checkouts of nim-entrypoints, nim-exec-protocols and nim-cli-spec sit
# next to this repository (or `NIM_ENTRYPOINTS_SRC`, `NIM_EXEC_PROTOCOLS_SRC`
# and `NIM_CLI_SPEC_SRC` name their `src` directories), the notes are also
# read back with nim-exec-protocols' own reader, the blob ids are compared
# with the package's, and programs built with the real nim-entrypoints and
# clispec, and with the package beside the vendored copy, are checked. Those
# checks print what they skipped when the checkouts are absent; everything
# else needs nothing outside this repository. A minimal ELF note reader below
# reads the notes then: this suite runs on Linux.
#
# Negative controls: each check that a note is present is paired with a
# program that must not have one (a classic build, a build where another
# library owns the note), read by the same reader; each compile that must
# stop is paired with one that must compile.

import std/[algorithm, assertions, envvars, json, os, osproc, strutils,
  syncio, tempfiles, sequtils]

type Run = tuple[outp, errp: string, exitCode: int]

var buildDir: string
let
  here = currentSourcePath().parentDir
  forkRoot = here.parentDir.parentDir
  vendoredDir = forkRoot / "dist" / "nim-exec-protocols"

proc siblingSrc(env, repo: string): string =
  ## The `src` directory of a sibling checkout, or "" when there is none.
  result = getEnv(env)
  if result.len == 0:
    result = forkRoot.parentDir / repo / "src"
  if not dirExists(result):
    result = ""

let
  execProtocolsSrc = siblingSrc("NIM_EXEC_PROTOCOLS_SRC", "nim-exec-protocols")
  entrypointsSrc = siblingSrc("NIM_ENTRYPOINTS_SRC", "nim-entrypoints")
  cliSpecSrc = siblingSrc("NIM_CLI_SPEC_SRC", "nim-cli-spec")
  adapterBy = "std/unittest's suite and test (std/unittest, built with " &
    "-d:entrypoint=tests)"
    ## How the tests entry names itself in the registry's messages.

proc compileSource(nim, libDir, source, name: string;
                   extra: openArray[string] = []; backend = "c";
                   expectFailure = false): tuple[exe, output: string] =
  ## Compiles `source` (already in the build directory) as a user would,
  ## outside `tests/`, without this directory's test configuration. Its
  ## generated C is kept in `nimcacheOf(name)`.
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

proc nimcacheOf(name: string): string =
  buildDir / (name & "_nimcache")

proc compiledAdapter(name: string): bool =
  ## Whether the program built as `name` compiled the tests entry's module:
  ## its generated C names every module it compiled.
  for kind, path in walkDir(nimcacheOf(name)):
    if "unittestentry" in path.extractFilename:
      return true

proc place(fixture, dir: string): string =
  ## Copies the fixture `fixture` into `dir`; the stand-in's import of the
  ## vendored registry is pointed at this repository's copy.
  createDir(dir)
  result = dir / fixture
  var text = readFile(here / fixture)
  text = text.replace("\"../../dist/nim-exec-protocols/",
    "\"" & vendoredDir.replace('\\', '/') & "/")
  writeFile(result, text)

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

var answerCount = 0

proc answerPath(): string =
  ## A path that does not exist yet, one per process, as `test/1` requires.
  inc answerCount
  buildDir / ("answer-" & $answerCount & ".json")

proc protocol(binary: string; args: openArray[string];
              env: openArray[(string, string)] = []):
    tuple[ran: Run, answer: string, wrote: bool] =
  ## Runs `binary --exec-protocol=test/1 --out=<new path> args...`.
  let path = answerPath()
  result.ran = run(binary, @["--exec-protocol=test/1", "--out=" & path] &
    @args, env)
  result.wrote = fileExists(path)
  result.answer = if result.wrote: readFile(path) else: ""

proc describe(r: Run): string =
  "exit " & $r.exitCode & "\n--- stdout\n" & r.outp & "\n--- stderr\n" & r.errp

proc expectContains(haystack, needle: string) =
  doAssert haystack.contains(needle), haystack & "\nmissing: " & needle

proc expectNotContains(haystack, needle: string) =
  doAssert not haystack.contains(needle), haystack & "\nunexpected: " & needle

proc expectCombiningRefusal(output, otherBy: string) =
  ## The compile stopped at nim-exec-protocols' registry (`addProgramEntry`):
  ## the tests entry of a test-only `std/unittest` program, which cannot be
  ## combined, met another entry point, declared by `otherBy`. The message
  ## names both, and says which one needs an executable of its own.
  expectContains output, "exec_protocols: "
  expectContains output, adapterBy
  expectContains output, otherBy
  expectContains output, "'tests' (" & adapterBy & ") cannot be combined " &
    "with any other entry point in one executable"

proc markersRun(r: Run): seq[string] =
  ## The tests whose bodies ran, from their markers on standard output.
  for line in r.outp.splitLines:
    let at = line.find("marker: ")
    if at >= 0:
      result.add line.substr(at + "marker: ".len)

proc noBuildDirFiles(prefix: string): bool =
  ## Whether no file in the build directory starts with `prefix` (an answer
  ## path's temporary files included).
  for kind, path in walkDir(buildDir):
    if path.extractFilename.startsWith(prefix):
      return false
  true

# ---------------------------------------------------------------------------
# Reading the note back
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
  ## needs when nim-exec-protocols' own is not available (the layout is the
  ## System V gABI's note section,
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

var packageReader = ""

proc readerProgram(nim, libDir: string): string =
  ## nim-exec-protocols' reader as a program, built from the sibling
  ## checkout, or "" when there is none.
  if execProtocolsSrc.len == 0:
    return ""
  if packageReader.len == 0:
    let source = buildDir / "readnote.nim"
    writeFile(source, "import std/os\nimport exec_protocols/reader\n" &
      "let found = readExecProtocols(paramStr(1))\n" &
      "echo found.documents.len, \" \", found.foundByScan, \" \", " &
      "found.diagnostics.len, \" \", found.ids.len\n" &
      "for id in found.ids: echo id\n")
    packageReader = compileSource(nim, libDir, source, "readnote",
      ["--path:" & execProtocolsSrc]).exe
  packageReader

proc noteIds(nim, libDir, binary: string): tuple[records: int, ids: seq[string]] =
  ## The note of `binary`: how many records, and the ids of all of them, in
  ## the order the records list them. Read by the minimal reader, and
  ## checked against nim-exec-protocols' reader when it is available.
  let docs = elfNoteDocuments(binary)
  result.records = docs.len
  for doc in docs:
    result.ids.add documentIds(doc)
  let reader = readerProgram(nim, libDir)
  if reader.len > 0:
    let r = run(reader, [binary])
    doAssert r.exitCode == 0, describe(r)
    let lines = r.outp.strip.splitLines
    let head = lines[0].splitWhitespace
    doAssert head[0] == $docs.len, "the package reader found " & head[0] &
      " documents, the minimal reader " & $docs.len & "\n" & describe(r)
    doAssert head[1] == "false", "a scan hit, not a record: " & describe(r)
    doAssert head[2] == "0", "diagnostics: " & describe(r)
    var sorted = result.ids.deduplicate
    sorted.sort()
    doAssert lines[1 .. ^1].filterIt(it.len > 0) == sorted, describe(r)

# ---------------------------------------------------------------------------
# The test-only fixture
# ---------------------------------------------------------------------------

const
  pkg = "xpkg::sub/munittest_exec_protocol_fixture"
  listedNames = ["outside", "add", "mul", "skipped", "star*", "add", "twin",
    "twin", "run values", "outer"]
  listedQualified = [pkg & "::outside", pkg & "::math::add",
    pkg & "::math::mul", pkg & "::math::skipped", pkg & "::math::star*",
    pkg & "::other::add", pkg & "::other::twin", pkg & "::other::twin",
    pkg & "::other::run values", pkg & "::other::outer"]

proc checkNote(nim, libDir, binary: string; want: seq[string]) =
  let note = noteIds(nim, libDir, binary)
  if want.len == 0:
    doAssert note.records == 0, binary & " carries a note: " & $note
  else:
    doAssert note.records == 1, binary & ": " & $note
    doAssert note.ids == want, binary & ": " & $note

proc tests(answer: string; schema: string): JsonNode =
  let doc = parseJson(answer)
  doAssert doc["schema"].getStr == schema, answer
  doc["tests"]

proc statuses(answer: string): seq[string] =
  ## `qualified id status` of each result, in document order.
  for t in tests(answer, "test-result/1"):
    result.add t["qualified"].getStr & " " & t["id"].getStr & " " &
      t["status"].getStr

proc checkListing(binary: string) =
  let listed = protocol(binary, ["--list"])
  doAssert listed.ran.exitCode == 0, describe(listed.ran)
  doAssert markersRun(listed.ran).len == 0, describe(listed.ran)
  # Nothing is redirected: the suite body's output stays on standard output.
  expectContains listed.ran.outp, "suite body noise"
  # The protocol's `--list` is not the classic one: no `suite::test` lines,
  # and no suite announces itself.
  expectNotContains listed.ran.outp, "::outside"
  expectNotContains listed.ran.outp, "[Suite]"
  doAssert listed.wrote, describe(listed.ran)
  let list = tests(listed.answer, "test-list/1")
  doAssert list.len == listedNames.len, listed.answer
  for i, t in list.getElems:
    doAssert t["name"].getStr == listedNames[i], listed.answer
    doAssert t["qualified"].getStr == listedQualified[i], listed.answer
    doAssert t["id"].getStr == "#" & $(i + 1), listed.answer
  # The nested test is part of `outer`: not listed.
  expectNotContains listed.answer, "inner"
  doAssert noBuildDirFiles("answer-" & $answerCount & ".json.tmp"),
    "a temporary answer file was left behind"

proc checkArgumentOrder(binary: string) =
  # `--out` last and the operation first: the same listing.
  let path = answerPath()
  let r = run(binary, ["--exec-protocol=test/1", "--list", "--out=" & path])
  doAssert r.exitCode == 0, describe(r)
  doAssert tests(readFile(path), "test-list/1").len == listedNames.len

proc checkRunAll(binary: string) =
  let all = protocol(binary, [])
  # `math::mul` and `other::outer` (its nested test fails) fail.
  doAssert all.ran.exitCode == 1, describe(all.ran)
  doAssert all.wrote, describe(all.ran)
  doAssert statuses(all.answer) == @[
    pkg & "::outside #1 pass", pkg & "::math::add #2 pass",
    pkg & "::math::mul #3 fail", pkg & "::math::skipped #4 skip",
    pkg & "::math::star* #5 pass", pkg & "::other::add #6 pass",
    pkg & "::other::twin #7 pass", pkg & "::other::twin #8 pass",
    pkg & "::other::run values #9 pass", pkg & "::other::outer #10 fail"],
    all.answer
  let docTests = tests(all.answer, "test-result/1")
  expectContains docTests[2]["message"].getStr, "Check failed: 2 * 3 == 7"
  expectContains docTests[2]["message"].getStr, "2 * 3 was 6"
  doAssert docTests[3]["message"].getStr == "not here", all.answer
  doAssert not docTests[1].hasKey("message"), all.answer
  for t in docTests:
    doAssert t["durationMs"].kind == JInt and t["durationMs"].getInt >= 0
  doAssert markersRun(all.ran) == @["outside", "math::add", "math::mul",
    "math::skipped", "math::star*", "other::add", "other::twin 1",
    "other::twin 2", "other::run values id= slot=-1 env=/",
    "other::outer", "other::inner"], describe(all.ran)
  # The console formatter reports as in an ordinary run, on standard output.
  expectContains all.ran.outp, "[FAILED] mul"

proc checkBatches(binary: string) =
  # A batch runs in the program's order (std/unittest runs a test where the
  # program declares it), each test once however often it is named, and the
  # results are in the order the tests ran. The selection here uses all
  # three spellings.
  let batch = protocol(binary, ["--run-exact=" & pkg & "::other::add",
    "--run-exact=#2", "--run-exact=star*", "--run-exact=#6"])
  doAssert batch.ran.exitCode == 0, describe(batch.ran)
  doAssert markersRun(batch.ran) == @["math::add", "math::star*",
    "other::add"], describe(batch.ran)
  doAssert statuses(batch.answer) == @[pkg & "::math::add #2 pass",
    pkg & "::math::star* #5 pass", pkg & "::other::add #6 pass"], batch.answer

  # The exit code is the document's: 1 with a failure in the batch.
  let failing = protocol(binary, ["--run-exact=mul", "--run-exact=outside"])
  doAssert failing.ran.exitCode == 1, describe(failing.ran)
  doAssert statuses(failing.answer) == @[pkg & "::outside #1 pass",
    pkg & "::math::mul #3 fail"], failing.answer

  # A skip alone is exit 0, and the document tells it from a pass.
  let skipped = protocol(binary, ["--run-exact=skipped"])
  doAssert skipped.ran.exitCode == 0, describe(skipped.ran)
  doAssert statuses(skipped.answer) == @[pkg & "::math::skipped #4 skip"]

  # Two tests with one qualified name: each is selected by its id.
  let twin = protocol(binary, ["--run-exact=#8"])
  doAssert twin.ran.exitCode == 0, describe(twin.ran)
  doAssert markersRun(twin.ran) == @["other::twin 2"], describe(twin.ran)

  # A short name that holds `*` is a name, not a pattern.
  let star = protocol(binary, ["--run-exact=star*"])
  doAssert markersRun(star.ran) == @["math::star*"], describe(star.ran)

proc checkRefusedNames(binary: string) =
  # An ambiguous short name: 64, each candidate's qualified name and id on
  # standard error, no answer.
  let ambiguous = protocol(binary, ["--run-exact=add"])
  doAssert ambiguous.ran.exitCode == 64, describe(ambiguous.ran)
  doAssert not ambiguous.wrote
  expectContains ambiguous.ran.errp, pkg & "::math::add #2"
  expectContains ambiguous.ran.errp, pkg & "::other::add #6"
  # An ambiguous qualified name.
  let twins = protocol(binary, ["--run-exact=" & pkg & "::other::twin"])
  doAssert twins.ran.exitCode == 64, describe(twins.ran)
  doAssert not twins.wrote
  expectContains twins.ran.errp, pkg & "::other::twin #7"
  expectContains twins.ran.errp, pkg & "::other::twin #8"
  # Unknown: a name, an id past the end, a partial qualification, the old
  # `suite::test` spelling, and the nested test, which is not listed.
  for test in ["nope", "#11", "#0", "math::add", "other::inner", "inner"]:
    let unknown = protocol(binary, ["--run-exact=" & test])
    doAssert unknown.ran.exitCode == 64, test & ": " & describe(unknown.ran)
    doAssert not unknown.wrote, test
    expectContains unknown.ran.errp, "--run-exact=" & test & ": no test"

proc checkRunValues(binary: string) =
  let sel = "--run-exact=run values"
  let byArgs = protocol(binary, [sel, "--run-id=r-1", "--slot=3"])
  doAssert byArgs.ran.exitCode == 0, describe(byArgs.ran)
  doAssert markersRun(byArgs.ran) == @["other::run values id=r-1 slot=3 env=/"],
    describe(byArgs.ran)
  let byEnv = protocol(binary, [sel], [("EXEC_PROTOCOL_RUN_ID", "r-2"),
    ("EXEC_PROTOCOL_SLOT", "7")])
  doAssert byEnv.ran.exitCode == 0, describe(byEnv.ran)
  # The values reach the test, and the variables are gone from the
  # environment a program the test starts would inherit.
  doAssert markersRun(byEnv.ran) == @["other::run values id=r-2 slot=7 env=/"],
    describe(byEnv.ran)
  let both = protocol(binary, [sel, "--run-id=arg", "--slot=0"],
    [("EXEC_PROTOCOL_RUN_ID", "env"), ("EXEC_PROTOCOL_SLOT", "9")])
  doAssert markersRun(both.ran) == @["other::run values id=arg slot=0 env=/"],
    describe(both.ran)
  for bad in [@["--slot=-1"], @["--slot=x"], @["--slot="], @["--run-id="],
              @["--slot=99999999999999999999999"]]:
    let r = protocol(binary, @[sel] & bad)
    doAssert r.ran.exitCode == 64, $bad & ": " & describe(r.ran)
    doAssert not r.wrote and markersRun(r.ran).len == 0, $bad
  let badEnv = protocol(binary, [sel], [("EXEC_PROTOCOL_SLOT", "two")])
  doAssert badEnv.ran.exitCode == 64, describe(badEnv.ran)
  doAssert not badEnv.wrote and markersRun(badEnv.ran).len == 0
  expectContains badEnv.ran.errp, "EXEC_PROTOCOL_SLOT=two"

proc checkUsage(binary: string) =
  # Each refusal: 64 before any test (or suite body) runs, no answer.
  let paths = @[answerPath(), answerPath(), answerPath(), answerPath(),
    answerPath()]
  let cases = [
    @["--exec-protocol=test/1", "--list"],                        # no --out
    @["--exec-protocol=test/1", "--out=" & paths[0], "--bogus"],
    @["--exec-protocol=test/1", "--out=" & paths[1], "add"],
    @["--exec-protocol=test/1", "--out=" & paths[2], "--list",
      "--run-exact=add"],
    @["--exec-protocol=test/1", "--out=" & paths[3], "--run-exact="],
    @["--exec-protocol=test/1", "--out=", "--list"],
    @["--exec-protocol=help-json/1"],
    @["--exec-protocol=test/2", "--out=" & paths[4], "--list"],
    # A test-only program has no entry selector, in any spelling.
    @["--entrypoint=tests"],
    @["--entrypoint", "tests", "--list"],
    @["--entrypoint=list"],
    @["--entrypoint"]]
  for args in cases:
    let r = run(binary, args)
    doAssert r.exitCode == 64, $args & ": " & describe(r)
    doAssert markersRun(r).len == 0, $args & ": " & describe(r)
    expectNotContains r.outp, "suite body noise"
    expectContains r.errp, "unittest: "
    if args[0].startsWith("--entrypoint"):
      expectContains r.errp, "has no entry selector"
  for path in paths:
    doAssert not fileExists(path), "a refused run wrote " & path

proc checkUnwritable(binary: string) =
  let path = buildDir / "no-such-dir" / "answer.json"
  let r = run(binary, ["--exec-protocol=test/1", "--out=" & path, "--list"])
  doAssert r.exitCode == 70, describe(r)
  expectContains r.errp, path

proc checkClassicInTestOnly(binary: string) =
  # Without the protocol argument a test-only program reads the classic
  # command line, as before.
  let plain = run(binary, [])
  doAssert plain.exitCode == 1, describe(plain)
  doAssert markersRun(plain).len == 11, describe(plain)
  let listed = run(binary, ["--list"])
  doAssert listed.exitCode == 0, describe(listed)
  doAssert listed.outp.startsWith("::outside\nmath::add\nmath::mul\n"),
    describe(listed)
  expectContains listed.errp, "suite body noise"
  let filtered = run(binary, ["math::add"])
  doAssert filtered.exitCode == 0, describe(filtered)
  doAssert markersRun(filtered) == @["math::add"], describe(filtered)

proc checkEndsTheProcess(quitting, hardExit, aborting: string) =
  # A test that calls `quit(0)`: the exit procedures still run, so the
  # document names it as failed, and the exit code is 1.
  let q = protocol(quitting, ["--run-exact=quits", "--run-exact=outside"])
  doAssert q.ran.exitCode == 1, describe(q.ran)
  doAssert statuses(q.answer) == @[pkg & "::outside #1 pass",
    pkg & "::ends::quits #11 fail"], q.answer
  expectContains tests(q.answer, "test-result/1")[1]["message"].getStr,
    "the test ended the process before it finished"
  # A test that ends the process with exit code 0 behind the exit
  # procedures' back: no answer file, which a runner reads as a failure
  # (`test/1`, "What the caller concludes"), never as a pass.
  let h = protocol(hardExit, ["--run-exact=exits"])
  doAssert h.ran.exitCode == 0, describe(h.ran)
  doAssert markersRun(h.ran) == @["ends::exits"], describe(h.ran)
  doAssert not h.wrote, h.answer
  # `abortOnError` ends the process inside `math::mul`: that test failed
  # with its check's message, and no later name is called unknown.
  let a = protocol(aborting, ["--run-exact=mul", "--run-exact=other::nope"])
  doAssert a.ran.exitCode == 1, describe(a.ran)
  doAssert statuses(a.answer) == @[pkg & "::math::mul #3 fail"], a.answer
  expectContains a.answer, "Check failed: 2 * 3 == 7"

proc checkLineBreak(binary: string) =
  for args in [@["--list"], @[]]:
    let r = protocol(binary, args)
    doAssert r.ran.exitCode == 70, describe(r.ran)
    doAssert not r.wrote, r.answer
    expectContains r.ran.errp, "cannot be named"

proc checkClassicFlagsNotRead(binary: string) =
  ## After `--exec-protocol=<id>` or `--entrypoint[=<name>]` as the first
  ## argument a classic build reads none of its classic flags and no test
  ## filter, reads no `NIMTEST_RESULT_FILE`, runs no test, and writes no
  ## answer: the command line is not addressed to it. Without
  ## nim-entrypoints it refuses it at its first `test`, with exit code 64
  ## and a message naming what a test-only build needs
  ## (`tunittest_not_addressed` covers the refusal itself).
  let resultFile = buildDir / "not-addressed-result.json"
  let catalogFile = buildDir / "not-addressed-catalog.json"
  for first in [@["--exec-protocol=test/1"], @["--entrypoint=tests"],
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

proc checkClassicBuild(nim, libDir, name, binary: string) =
  checkNote(nim, libDir, binary, @[])
  doAssert not compiledAdapter(name),
    name & " compiled the tests entry's module"
  # No protocol, and no answer.
  let p = protocol(binary, [])
  doAssert not p.wrote, p.answer
  doAssert markersRun(p.ran).len == 0, describe(p.ran)
  checkClassicFlagsNotRead(binary)
  # The classic command line, as before.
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
  ## or `test` that runs. Test-only (a nim-entrypoints program built for
  ## one test whose `tests:` block is gone is one) and classic alike.
  let dir = buildDir / "no_test_runs"
  createDir(dir)
  writeFile(dir / "no_test_runs.nim", "import std/unittest\n\n" &
    "echo \"program output\"\n")
  for (name, define) in [("no_test_runs_test_only", @["-d:entrypoint=tests"]),
      ("no_test_runs_classic", newSeq[string]())]:
    let binary = compileSource(nim, libDir, dir / "no_test_runs.nim", name,
      define).exe
    # No `suite` or `test`: no tests entry and no note.
    checkNote(nim, libDir, binary, @[])
    let resultFile = buildDir / (name & "-result.json")
    for args in [@["--list"], @["--list-json"], @["--catalog", "-"],
                 @["--exec-protocol=test/1", "--list"],
                 @["--exec-protocol=test/2"], @["--entrypoint=tests"],
                 @["--run"], @["--bogus"], @[]]:
      let r = run(binary, args, [("NIMTEST_RESULT_FILE", resultFile)])
      doAssert r.exitCode == 0, name & " " & $args & ": " & describe(r)
      doAssert r.outp == "program output\n", name & " " & $args & ": " &
        describe(r)
      doAssert r.errp.len == 0, name & " " & $args & ": " & describe(r)
      doAssert not fileExists(resultFile), $args & " wrote " & resultFile

proc checkLinked(nim, libDir, binary: string) =
  # The stand-in owns the arguments: no note from std/unittest, no answer,
  # no claim on standard output, and its filters select the tests.
  checkNote(nim, libDir, binary, @[])
  let p = protocol(binary, ["--list"])
  doAssert not p.wrote, p.answer
  expectContains p.ran.outp, "linked suite body"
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

# ---------------------------------------------------------------------------
# The shapes around the tests, and one entry point per test program
# ---------------------------------------------------------------------------

const
  shapesPkg = "munittest_exec_protocol_shapes_fixture::" &
    "munittest_exec_protocol_shapes_fixture"
    ## The fixture is in no package: the program's name, and its module.
  shapesQualified = [shapesPkg & "::outer::inner::deep",
    shapesPkg & "::outer::shallow", shapesPkg & "::loop 1",
    shapesPkg & "::loop 2", shapesPkg & "::in block",
    shapesPkg & "::procs::nimcall"]
  shapesCode = ["module code", "outer code", "loop code 1", "loop code 2"]
    ## The markers of the code between the tests, in the order it runs.

proc qualifiedListed(answer: string): seq[string] =
  for t in tests(answer, "test-list/1"):
    result.add t["qualified"].getStr

proc checkShapes(nim, libDir, binary: string) =
  ## The test-only build runs the code around the tests where it stands, as
  ## a classic build does: once per process, whichever tests the process
  ## selects, `--list` included.
  checkNote(nim, libDir, binary, @["test/1"])
  let listed = protocol(binary, ["--list"])
  doAssert listed.ran.exitCode == 0, describe(listed.ran)
  # A nested suite gives one part per enclosing suite, outermost first.
  doAssert qualifiedListed(listed.answer) == @shapesQualified, listed.answer
  doAssert markersRun(listed.ran) == @shapesCode, describe(listed.ran)
  # One test of the loop: the loop's code runs both times, its other test
  # does not.
  let loop2 = protocol(binary, ["--run-exact=loop 2"])
  doAssert loop2.ran.exitCode == 0, describe(loop2.ran)
  doAssert markersRun(loop2.ran) == @shapesCode & @["loop 2"],
    describe(loop2.ran)
  doAssert statuses(loop2.answer) == @[shapesPkg & "::loop 2 #4 pass"]
  # A batch, named out of order, runs in declaration order.
  let batch = protocol(binary, ["--run-exact=nimcall",
    "--run-exact=" & shapesPkg & "::outer::inner::deep", "--run-exact=#5"])
  doAssert batch.ran.exitCode == 0, describe(batch.ran)
  doAssert markersRun(batch.ran) == @["module code", "outer code",
    "outer::inner::deep", "loop code 1", "loop code 2", "in block 42",
    "procs::nimcall 4"], describe(batch.ran)
  doAssert statuses(batch.answer) == @[
    shapesPkg & "::outer::inner::deep #1 pass", shapesPkg & "::in block #5 pass",
    shapesPkg & "::procs::nimcall #6 pass"], batch.answer
  # Every test: each body once, the code between them once.
  let all = protocol(binary, [])
  doAssert all.ran.exitCode == 0, describe(all.ran)
  doAssert markersRun(all.ran) == @["module code", "outer code",
    "outer::inner::deep", "outer::shallow", "loop code 1", "loop 1",
    "loop code 2", "loop 2", "in block 42", "procs::nimcall 4"],
    describe(all.ran)
  doAssert statuses(all.answer).len == shapesQualified.len, all.answer
  # An unknown name is found when the program ends: the tests named before
  # it have run, the answer is not written, and the exit code is 64.
  let unknown = protocol(binary, ["--run-exact=loop 1", "--run-exact=loop 3"])
  doAssert unknown.ran.exitCode == 64, describe(unknown.ran)
  doAssert not unknown.wrote, unknown.answer
  doAssert "loop 1" in markersRun(unknown.ran), describe(unknown.ran)
  expectContains unknown.ran.errp, "--run-exact=loop 3: no test is named so"
  expectContains unknown.ran.errp, shapesPkg & "::loop 2 #4"
  # The same program in a classic build: the same markers.
  let classic = compileSource(nim, libDir,
    buildDir / "shapes" / "munittest_exec_protocol_shapes_fixture.nim",
    "shapes_classic").exe
  doAssert markersRun(run(classic, [])) == markersRun(all.ran)

proc checkFirstInProc(nim, libDir, binary: string) =
  ## The program's first `suite` is in a procedure: the note is written
  ## there, and the program answers as before.
  checkNote(nim, libDir, binary, @["test/1"])
  let listed = protocol(binary, ["--list"])
  doAssert listed.ran.exitCode == 0, describe(listed.ran)
  doAssert qualifiedListed(listed.answer) ==
    @[shapesPkg & "::in proc::first"] & @shapesQualified, listed.answer
  let first = protocol(binary, ["--run-exact=first"])
  doAssert first.ran.exitCode == 0, describe(first.ran)
  doAssert statuses(first.answer) == @[shapesPkg & "::in proc::first #1 pass"]

proc checkCombining(nim, libDir: string) =
  ## A test-only program whose tests meet another entry point does not
  ## compile, whichever is declared first, and the registry's message names
  ## both. The other entry point here is the combinable stand-in's `main`,
  ## declared when its module is imported: before `std/unittest`, between
  ## `std/unittest` and the first `suite`, and after the last `test`.
  let dir = buildDir / "combining"
  discard place("munittest_exec_protocol_combinable.nim", dir)
  const
    standinBy = "a combinable stand-in's main " &
      "(munittest_exec_protocol_combinable)"
    tests = "suite \"s\":\n  test \"t\":\n    check true\n"
  let programs = [
    ("before", "import munittest_exec_protocol_combinable\n" &
      "import std/unittest\n" & tests),
    ("between", "import std/unittest\n" &
      "import munittest_exec_protocol_combinable\n" & tests),
    ("after_last", "import std/unittest\n" & tests &
      "import munittest_exec_protocol_combinable\n"),
    ("test_first", "import std/unittest\ntest \"t\":\n  check true\n" &
      "import munittest_exec_protocol_combinable\n")]
  for (name, source) in programs:
    writeFile(dir / (name & ".nim"), source)
    let stopped = compileSource(nim, libDir, dir / (name & ".nim"),
      "combining_" & name, ["-d:entrypoint=tests"], expectFailure = true)
    expectCombiningRefusal(stopped.output, standinBy)
    # Negative control: the same program in a classic build compiles, with
    # no note.
    for define in [@[], @["-d:entrypoint=main,tests"]]:
      let classic = compileSource(nim, libDir, dir / (name & ".nim"),
        "combining_" & name & "_classic" & $define.len, define)
      checkNote(nim, libDir, classic.exe, @[])
  # A test-only program that imports `std/unittest` only for `check` and
  # `expect` declares no tests entry: it compiles beside the stand-in, has
  # no note, and reads no protocol.
  writeFile(dir / "check_only.nim", "import std/unittest\n" &
    "import munittest_exec_protocol_combinable\n" &
    "check 1 + 1 == 2\nexpect(ValueError): raise newException(ValueError, " &
    "\"x\")\necho \"check only ran\"\n")
  let checkOnly = compileSource(nim, libDir, dir / "check_only.nim",
    "combining_check_only", ["-d:entrypoint=tests"])
  checkNote(nim, libDir, checkOnly.exe, @[])
  let ran = run(checkOnly.exe, [])
  doAssert ran.exitCode == 0 and ran.outp == "check only ran\n", describe(ran)

proc checkAdapterAlone(nim, libDir: string) =
  ## The tests entry's module compiles on its own, and in a program that
  ## imports it alone, which then declares nothing and has no note.
  let adapter = libDir / "std" / "private" / "unittestentry.nim"
  let checked = execCmdEx(quoteShell(nim) & " check --hints:off --lib:" &
    quoteShell(libDir) & " " & quoteShell(adapter))
  doAssert checked.exitCode == 0, checked.output
  let dir = buildDir / "adapter_alone_src"
  createDir(dir)
  writeFile(dir / "alone.nim",
    "import std/private/unittestentry\necho unittestEntrySlot()\n")
  let alone = compileSource(nim, libDir, dir / "alone.nim", "adapter_alone")
  checkNote(nim, libDir, alone.exe, @[])
  doAssert run(alone.exe, []).outp == "-1\n"

# ---------------------------------------------------------------------------
# The vendored copy, and the packages when their checkouts are next to this
# repository
# ---------------------------------------------------------------------------

proc checkVendoredCopy() =
  ## Every file of the copy has the git blob id VENDORED.md lists for it, and
  ## the copy holds no other file, so a local edit fails here. With a
  ## nim-exec-protocols checkout next to this repository, the listed ids are
  ## also the package's at the revision VENDORED.md names.
  var rev = ""
  var listed: seq[tuple[id, path: string]] = @[]
  for line in readFile(vendoredDir / "VENDORED.md").splitLines:
    if line.startsWith("- Revision: `"):
      rev = line.split('`')[1]
    let parts = line.strip.splitWhitespace
    if parts.len == 2 and parts[0].len == 40 and
        parts[0].allCharsInSet(HexDigits):
      listed.add (parts[0], parts[1])
  doAssert rev.len == 40, "VENDORED.md names no revision"
  doAssert listed.len == 6, "VENDORED.md lists " & $listed.len & " blob ids"
  var present: seq[string] = @[]
  for path in walkDirRec(vendoredDir, relative = true):
    let slashed = path.replace('\\', '/')
    if slashed != "VENDORED.md":
      present.add slashed
  doAssert present.sorted == listed.mapIt(it.path).sorted,
    "the copy holds " & $present.sorted & ", VENDORED.md lists " &
    $listed.mapIt(it.path).sorted
  if findExe("git").len == 0:
    echo "SKIPPED: the vendored copy's blob ids are not checked: no git"
    return
  for (id, path) in listed:
    let hashed = execCmdEx("git hash-object --no-filters " &
      quoteShell(vendoredDir / path))
    doAssert hashed.exitCode == 0, hashed.output
    doAssert hashed.output.strip == id, path & " is " & hashed.output.strip &
      ", not the blob " & id & " VENDORED.md lists; the copy is never " &
      "edited here (see VENDORED.md, \"Updating\")"
  let repo = execProtocolsSrc.parentDir
  if execProtocolsSrc.len == 0 or not dirExists(repo / ".git") and
      not fileExists(repo / ".git"):
    echo "SKIPPED: the blob ids are not compared with the package: no " &
      "nim-exec-protocols checkout"
    return
  for (id, path) in listed:
    let upstream = execCmdEx("git -C " & quoteShell(repo) & " rev-parse " &
      quoteShell(rev & ":" & path))
    if upstream.exitCode != 0:
      echo "SKIPPED: the nim-exec-protocols checkout lacks ", rev
      return
    doAssert upstream.output.strip == id, path & " is " &
      upstream.output.strip & " in nim-exec-protocols " & rev &
      ", VENDORED.md lists " & id

proc checkTwoCopies(nim, libDir, packageSrc, label: string) =
  ## The vendored copy and another copy of nim-exec-protocols (the package,
  ## found through `--path:<packageSrc>`) in one program, C and C++: they
  ## share one registry, so the program carries one note; and two records
  ## written directly, one through each copy, do not clash (their symbols
  ## are unique per program, also where MSVC gives them external linkage).
  ## `label` keeps the build products of each `packageSrc` apart.
  let dir = buildDir / ("copies_" & label)
  createDir(dir)
  let paths = ["--path:" & packageSrc]
  # The package's copy adds `test/1` before std/unittest writes the note:
  # the note lists it once.
  writeFile(dir / "both_program.nim", """
import exec_protocols/[ids, registry, writer]
static: addProgramProtocol(testProtocol, "the package's copy")
import std/unittest

test "t":
  check true
""")
  # Another id added after std/unittest wrote the note: the package's copy
  # sees the note the vendored copy wrote, and stops the compile.
  writeFile(dir / "both_late_program.nim", """
import exec_protocols/[ids, registry, writer]
import std/unittest

test "t":
  check true

static: addProgramProtocol(completeRequestProtocol, "the package's copy")
""")
  let bothLate = compileSource(nim, libDir, dir / "both_late_program.nim",
    label & "_both_late", @paths & @["-d:entrypoint=tests"],
    expectFailure = true)
  expectContains bothLate.output, adapterBy & " already wrote the note"
  # An entry point declared through the package's copy meets the tests
  # entry declared through the vendored one: the two share the entries
  # too, in either order.
  for (name, source) in [("entry_before", """
import exec_protocols/registry
static: addProgramEntry("main", "the package's copy (registry)", true)
import std/unittest

test "t":
  check true
"""), ("entry_after", """
import exec_protocols/registry
import std/unittest

test "t":
  check true

static: addProgramEntry("main", "the package's copy (registry)", true)
""")]:
    writeFile(dir / (name & ".nim"), source)
    let stopped = compileSource(nim, libDir, dir / (name & ".nim"),
      label & "_" & name, @paths & @["-d:entrypoint=tests"],
      expectFailure = true)
    expectCombiningRefusal(stopped.output, "the package's copy (registry)")
  writeFile(dir / "two_writers.nim", """
from exec_protocols/writer import nil
from "$1/src/exec_protocols/writer" as vendoredWriter import nil

writer.embedExecProtocols(["test/1"])
vendoredWriter.embedExecProtocols(["help-json/1"])
echo "ok"
""" % vendoredDir.replace('\\', '/'))
  for backend in ["c", "cpp"]:
    let both = compileSource(nim, libDir, dir / "both_program.nim",
      label & "_both_" & backend, @paths & @["-d:entrypoint=tests"],
      backend).exe
    # The package's copy added the id before std/unittest wrote the note.
    checkNote(nim, libDir, both, @["test/1"])
    let two = compileSource(nim, libDir, dir / "two_writers.nim",
      label & "_two_writers_" & backend, paths, backend).exe
    let note = noteIds(nim, libDir, two)
    doAssert note.records == 2 and
      note.ids.sorted == @["help-json/1", "test/1"], $note
    doAssert run(two, []).outp == "ok\n"
  # Under MSVC's conventions the record has external linkage: the generated
  # C of the two copies must define two different symbols. No MSVC here, so
  # the C is generated for it and read.
  let msvcCache = buildDir / (label & "_two_writers_vcc_nimcache")
  let gen = execCmdEx(quoteShell(nim) & " c --hints:off --compileOnly " &
    "--os:windows --cc:vcc --lib:" & quoteShell(libDir) & " --nimcache:" &
    quoteShell(msvcCache) & " " & paths.mapIt(quoteShell(it)).join(" ") &
    " " & quoteShell(dir / "two_writers.nim"))
  doAssert gen.exitCode == 0, gen.output
  var symbols: seq[string] = @[]
  for kind, path in walkDir(msvcCache):
    if path.endsWith(".c"):
      for line in readFile(path).splitLines:
        let at = line.find("pragma comment(linker, \"/include:")
        if at >= 0:
          symbols.add line.substr(at).split(':')[1].strip(chars = {'_', '"', ')'})
  doAssert symbols.len == 4 and symbols.deduplicate.len == 2, $symbols

proc checkSecondCopy(nim, libDir: string) =
  ## `checkTwoCopies` without the package's checkout: a second copy of the
  ## vendored modules, at another path, is another copy of the package as
  ## far as the compiler can tell (two modules, two sets of symbols), which
  ## is all the sharing depends on.
  let second = buildDir / "second_copy"
  createDir(second / "exec_protocols")
  for m in ["ids", "payload", "record", "writer", "registry"]:
    copyFile(vendoredDir / "src" / "exec_protocols" / (m & ".nim"),
      second / "exec_protocols" / (m & ".nim"))
  checkTwoCopies(nim, libDir, second, "second_copy")

proc checkWithPackages(nim, libDir: string) =
  if execProtocolsSrc.len == 0 or entrypointsSrc.len == 0:
    echo "SKIPPED: nim-entrypoints / nim-exec-protocols checkouts are absent"
    return
  let dir = buildDir / "packages"
  createDir(dir)
  let paths = ["--path:" & execProtocolsSrc, "--path:" & entrypointsSrc]
  # How nim-entrypoints names itself where it declares its entries; the
  # registry's message quotes it.
  const entrypointsBy = "(entrypoints)"

  # The fork's tests in a `tests:` block of a nim-entrypoints program.
  writeFile(dir / "ep_program.nim", """
import entrypoints
import entrypoints/tests
import std/unittest

tests:
  suite "blk":
    test "one":
      echo "marker: blk::one"
      check true
    test "two":
      echo "marker: blk::two"
      check true

main:
  echo "main"
""")
  # Built with `main` and `tests`, std/unittest is classic: one note,
  # nim-entrypoints' own, listing test/1 once, and its tests entry answers
  # through the fork's tests in its `tests:` block.
  let both = compileSource(nim, libDir, dir / "ep_program.nim",
    "ep_program_main_tests", @paths & @["-d:entrypoint=main,tests"])
  doAssert not compiledAdapter("ep_program_main_tests")
  checkNote(nim, libDir, both.exe, @["test/1"])
  let listed = protocol(both.exe, ["--list"])
  doAssert listed.ran.exitCode == 0, describe(listed.ran)
  let names = tests(listed.answer, "test-list/1").getElems.mapIt(
    it["name"].getStr)
  doAssert names == @["one", "two"], listed.answer
  # Under nim-entrypoints `std/unittest` reads no argument: the protocol's
  # own are not test filters, so the selected test runs.
  let one = protocol(both.exe, ["--run-exact=two"])
  doAssert one.ran.exitCode == 0, describe(one.ran)
  doAssert markersRun(one.ran) == @["blk::two"], describe(one.ran)
  expectContains one.answer, "\"status\":\"pass\""
  # A person's form: `--entrypoint=tests` and a filter nim-entrypoints
  # hands the framework.
  let person = run(both.exe, ["--entrypoint=tests", "blk::one"])
  doAssert markersRun(person) == @["blk::one"], describe(person)
  # A bare `--list` is the program's `main:`'s: its output stays on standard
  # output, where std/unittest claims nothing.
  let own = run(both.exe, ["--list"])
  doAssert own.exitCode == 0, describe(own)
  doAssert own.outp == "main\n", describe(own)
  doAssert markersRun(own).len == 0, describe(own)

  # Built test-only, the fork's tests entry meets nim-entrypoints' entries:
  # the compile stops, whichever is imported first, also with
  # nim-entrypoints imported after the last `suite` and `test`.
  let topLevelTests = """
suite "blk":
  test "one":
    echo "marker: blk::one"
    check true
"""
  writeFile(dir / "late_program.nim", readFile(dir / "ep_program.nim").replace(
    "import entrypoints\nimport entrypoints/tests\nimport std/unittest\n",
    "import std/unittest\nimport entrypoints\nimport entrypoints/tests\n"))
  writeFile(dir / "after_last_program.nim", "import std/unittest\n\n" &
    topLevelTests & "\nimport entrypoints\nimport entrypoints/tests\n\n" &
    "main:\n  echo \"main\"\n")
  writeFile(dir / "first_program.nim",
    "import entrypoints\nimport entrypoints/tests\nimport std/unittest\n\n" &
    topLevelTests & "\nmain:\n  echo \"main\"\n")
  for name in ["ep_program", "late_program", "after_last_program",
               "first_program"]:
    let stopped = compileSource(nim, libDir, dir / (name & ".nim"),
      name & "_tests", @paths & @["-d:entrypoint=tests"], expectFailure = true)
    expectCombiningRefusal(stopped.output, entrypointsBy)
    # Negative control: built with `main` and `tests`, each compiles.
    checkNote(nim, libDir, compileSource(nim, libDir, dir / (name & ".nim"),
      name & "_main_tests", @paths & @["-d:entrypoint=main,tests"]).exe,
      @["test/1"])

  # clispec's own command line, when its checkout is next to this one.
  if cliSpecSrc.len == 0:
    echo "SKIPPED: the nim-cli-spec checkout is absent"
  else:
    let cliPaths = ["--path:" & execProtocolsSrc, "--path:" & cliSpecSrc]
    const description = """
import clispec
import clispec/program_note

cliProgram(Tool, "tool"):
  flag jobs is int, default = 4

cliOwnCommandLine(Tool)
"""
    for (name, source) in [
        ("cli_first", "import std/unittest\n" & description &
          "\ntest \"t\":\n  check true\n"),
        ("cli_last", "import std/unittest\n\ntest \"t\":\n  check true\n\n" &
          description)]:
      writeFile(dir / (name & ".nim"), source)
      let stopped = compileSource(nim, libDir, dir / (name & ".nim"),
        name & "_tests", @cliPaths & @["-d:entrypoint=tests"],
        expectFailure = true)
      expectCombiningRefusal(stopped.output,
        "clispec's cliOwnCommandLine (clispec/program_note)")
      # Negative control: a classic build compiles.
      discard compileSource(nim, libDir, dir / (name & ".nim"),
        name & "_classic", cliPaths)

  checkTwoCopies(nim, libDir, execProtocolsSrc, "package")

proc main() =
  let nim = getCurrentCompilerExe()
  doAssert fileExists(nim), "compiler binary not found at: " & nim
  let libDir = forkRoot / "lib"
  doAssert dirExists(libDir), "Nim library directory not found at: " & libDir
  buildDir = createTempDir("tunittest_exec_protocol_", "")
  try:
    # The test-only fixture lives in a Nimble package whose `srcDir` is
    # `src`, so its module is `sub/<file>` in package `xpkg`.
    let pkgDir = buildDir / "xpkg"
    createDir(pkgDir / "src" / "sub")
    writeFile(pkgDir / "xpkg.nimble", "version = \"0.1.0\"\nsrcDir = \"src\"\n")
    let fixture = place("munittest_exec_protocol_fixture.nim",
      pkgDir / "src" / "sub")
    let testOnly = compileSource(nim, libDir, fixture, "test_only",
      ["-d:entrypoint=tests"]).exe
    doAssert compiledAdapter("test_only")
    checkNote(nim, libDir, testOnly, @["test/1"])
    checkListing(testOnly)
    checkArgumentOrder(testOnly)
    checkRunAll(testOnly)
    checkBatches(testOnly)
    checkRefusedNames(testOnly)
    checkRunValues(testOnly)
    checkUsage(testOnly)
    checkUnwritable(testOnly)
    checkClassicInTestOnly(testOnly)

    # The nested test passes here, so its enclosing test does too.
    let innerPasses = compileSource(nim, libDir, fixture, "inner_passes",
      ["-d:entrypoint=tests", "-d:fixtureInnerPasses"]).exe
    let outer = protocol(innerPasses, ["--run-exact=outer"])
    doAssert outer.ran.exitCode == 0, describe(outer.ran)
    doAssert statuses(outer.answer) == @[pkg & "::other::outer #10 pass"]

    checkEndsTheProcess(
      compileSource(nim, libDir, fixture, "quitting",
        ["-d:entrypoint=tests", "-d:fixtureQuit"]).exe,
      compileSource(nim, libDir, fixture, "hard_exit",
        ["-d:entrypoint=tests", "-d:fixtureHardExit"]).exe,
      compileSource(nim, libDir, fixture, "aborting",
        ["-d:entrypoint=tests", "-d:fixtureAbort"]).exe)
    checkLineBreak(compileSource(nim, libDir, fixture, "line_break",
      ["-d:entrypoint=tests", "-d:fixtureLineBreak"]).exe)

    # Classic builds: no define, and an entry list that is not `tests` alone.
    for (name, define) in [("classic", @[]),
        ("classic_main_tests", @["-d:entrypoint=main,tests"]),
        ("classic_testutils", @["-d:entrypoint=tests",
          "-d:testutils_test_build"])]:
      checkClassicBuild(nim, libDir, name,
        compileSource(nim, libDir, fixture, name, define).exe)

    # The shapes around the tests.
    let shapes = place("munittest_exec_protocol_shapes_fixture.nim",
      buildDir / "shapes")
    checkShapes(nim, libDir, compileSource(nim, libDir, shapes, "shapes_test_only",
      ["-d:entrypoint=tests"]).exe)
    checkFirstInProc(nim, libDir, compileSource(nim, libDir, shapes,
      "shapes_first_in_proc", ["-d:entrypoint=tests",
      "-d:fixtureFirstInProc"]).exe)

    # Another owner of the program's arguments, in a classic build: it takes
    # them, and std/unittest stands down.
    let linkedDir = buildDir / "linked"
    discard place("munittest_exec_protocol_standin.nim", linkedDir)
    let linked = place("munittest_exec_protocol_linked_fixture.nim", linkedDir)
    for (name, define) in [("linked_program", @[]),
        ("linked_main_tests", @["-d:entrypoint=main,tests"])]:
      checkLinked(nim, libDir, compileSource(nim, libDir, linked, name,
        define).exe)
    # Built test-only, the program stops at the registry, wherever the
    # stand-in is imported: before std/unittest, between it and the first
    # `suite`, and after the last `test`, where no `suite` or `test`
    # expands after it.
    const standinBy = "the stand-in's entries (munittest_exec_protocol_standin)"
    for (name, define) in [("early_owner", ""),
        ("late_owner", "-d:fixtureLateOwner"),
        ("owner_after_last_test", "-d:fixtureOwnerAfterLastTest")]:
      var defines = @["-d:entrypoint=tests"]
      if define.len > 0:
        defines.add define
      let late = compileSource(nim, libDir, linked, name, defines,
        expectFailure = true)
      expectCombiningRefusal(late.output, standinBy)
      # A classic build has nothing to refuse. Where the stand-in is
      # imported after std/unittest but ahead of the first `suite`, it owns
      # the arguments there as it does when imported first.
      if define == "-d:fixtureLateOwner":
        checkLinked(nim, libDir, compileSource(nim, libDir, linked,
          name & "_classic", [define]).exe)
      elif define.len > 0:
        checkNote(nim, libDir, compileSource(nim, libDir, linked,
          name & "_classic", [define]).exe, @[])

    checkNoTestRuns(nim, libDir)
    checkCombining(nim, libDir)
    checkAdapterAlone(nim, libDir)
    checkVendoredCopy()
    checkSecondCopy(nim, libDir)
    checkWithPackages(nim, libDir)
  finally:
    removeDir(buildDir)

main()
