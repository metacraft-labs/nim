discard """
  targets: "c"
  joinable: false
"""

# `std/unittest` in a test-only build (`-d:entrypoint=tests`) registers its
# tests instead of running them where they are declared, writes the
# program's Executable Protocol Note, and answers the `test/1` protocol (or
# its classic command line) itself, after the program's main code, unless an
# owner of the program's arguments took the tests; a classic build runs its
# tests where they are declared, registers nothing, writes no note and
# answers no protocol.
#
# The programs under test are fixtures compiled here, because one of them
# carries a failing test on purpose and this binary has to pass:
#
# * `munittest_exec_protocol_fixture`, through `std/unittest` alone, compiled
#   test-only (inside a Nimble package, so its tests have a package name),
#   classic, and with defines that make a test end the process. Its module
#   code prints `init: ` markers, so a run shows that it ran once, before any
#   test, and its tests read a suite's variable and the module's variables
#   after the module's code returned.
# * `munittest_exec_protocol_rerun_fixture`, test-only and classic: a
#   suite's code runs once to list its tests and once for each test that
#   runs, in a pass that runs only that test's body; tests a loop declares
#   see their own values, a test in a `block` reads the block's variables, a
#   suite variable's value is destroyed when its pass ends, and the module's
#   code runs once. A test outside a suite in a loop or a module-level
#   `block`, and a `{.nimcall.}` procedure that uses a suite's variable,
#   stop a test-only compile. A test its suite no longer declares, and
#   suite code that raises, fail the test or end the listing.
# * `munittest_exec_protocol_linked_fixture`, whose arguments belong to a
#   stand-in owner (see `munittest_exec_protocol_standin` for why a
#   stand-in): it takes the registered tests, runs them and a block of tests
#   whose tests run where they are declared, and answers in its own words,
#   so that a second answer by `std/unittest` would show.
#
# The vendored copy of nim-exec-protocols is checked against the blob ids
# its VENDORED.md lists, and a second copy of it, at another path, stands in
# for the package: the two share one registry and write records that do not
# clash, also in the C generated for MSVC.
#
# When checkouts of nim-entrypoints and nim-exec-protocols sit next to this
# repository (or `NIM_ENTRYPOINTS_SRC` / `NIM_EXEC_PROTOCOLS_SRC` name their
# `src` directories), the notes are also read back with nim-exec-protocols'
# own reader, the blob ids are compared with the package's, and programs
# built with the real nim-entrypoints are checked: imported first and after
# the last `suite`, the program has one answerer, nim-entrypoints, and one
# note; a `suite` after its `main:` stops the compile. Those checks print
# what they skipped when the checkouts are absent; everything else needs
# nothing outside this repository. A minimal ELF note reader below reads the
# notes then: this suite runs on Linux.
#
# Negative controls: each check that a note is present is paired with a
# program that must not have one (a classic build, a build where another
# library owns the note), read by the same reader; each compile that must
# stop is paired with one that must not.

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

proc markersRun(r: Run): seq[string] =
  ## The tests whose bodies ran, from their markers on standard output.
  for line in r.outp.splitLines:
    let at = line.find("marker: ")
    if at >= 0:
      result.add line.substr(at + "marker: ".len)

proc initMarkers(r: Run): seq[string] =
  ## The module code that ran (its `init: ` markers), in order.
  for line in r.outp.splitLines:
    if line.startsWith("init: "):
      result.add line.substr("init: ".len)

proc firstLine(r: Run; prefix: string): int =
  ## The index of the first line of standard output that starts with
  ## `prefix`, or -1.
  result = -1
  var i = 0
  for line in r.outp.splitLines:
    if line.startsWith(prefix):
      return i
    inc i

proc checkInitOnceFirst(r: Run; inits: openArray[string]) =
  ## The module's code ran once, all of it before the first test, whichever
  ## tests the process ran (`test-1.md`, "Naming a test": code between the
  ## tests runs once, at initialisation, before any test).
  doAssert initMarkers(r) == @inits, describe(r)
  let firstTest = r.firstLine("marker: ")
  if firstTest >= 0:
    doAssert r.firstLine("init: " & inits[^1]) < firstTest, describe(r)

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
  fixtureInits = ["top", "end"]
    ## The fixture's module code, in the order it is written. The suite
    ## `math`'s own code (`suite: math`) is the suite's, not the module's:
    ## it runs once for the listing and once for each of its tests that
    ## runs (see the re-run fixture).
  mulMessage = "Check failed: factors[0] * factors[1] == 7"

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
  checkInitOnceFirst(listed.ran, fixtureInits)
  # Nothing is redirected: the suite body's output stays on standard output.
  expectContains listed.ran.outp, "suite body noise"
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
  # `mul` read its suite's variable, assigned in its own pass.
  expectContains docTests[2]["message"].getStr, mulMessage
  expectContains docTests[2]["message"].getStr,
    "factors[0] * factors[1] was 6"
  doAssert docTests[3]["message"].getStr == "not here", all.answer
  doAssert not docTests[1].hasKey("message"), all.answer
  for t in docTests:
    doAssert t["durationMs"].kind == JInt and t["durationMs"].getInt >= 0
  # Each test ran once, after all of the module's code had run once.
  doAssert markersRun(all.ran) == @["outside", "math::add", "math::mul",
    "math::skipped", "math::star*", "other::add", "other::twin 1",
    "other::twin 2", "other::run values id= slot=-1 env=/",
    "other::outer", "other::inner"], describe(all.ran)
  checkInitOnceFirst(all.ran, fixtureInits)
  # The console formatter reports as in an ordinary run, on standard output.
  expectContains all.ran.outp, "[FAILED] mul"

proc checkBatches(binary: string) =
  # A batch runs in the order given, each test once however often it is
  # named, and the results are in the order the tests ran. The selection
  # here uses all three spellings.
  let batch = protocol(binary, ["--run-exact=" & pkg & "::other::add",
    "--run-exact=#2", "--run-exact=star*", "--run-exact=#6"])
  doAssert batch.ran.exitCode == 0, describe(batch.ran)
  doAssert markersRun(batch.ran) == @["other::add", "math::add",
    "math::star*"], describe(batch.ran)
  doAssert statuses(batch.answer) == @[pkg & "::other::add #6 pass",
    pkg & "::math::add #2 pass", pkg & "::math::star* #5 pass"], batch.answer
  checkInitOnceFirst(batch.ran, fixtureInits)

  # The exit code is the document's: 1 with a failure in the batch.
  let failing = protocol(binary, ["--run-exact=mul", "--run-exact=outside"])
  doAssert failing.ran.exitCode == 1, describe(failing.ran)
  doAssert statuses(failing.answer) == @[pkg & "::math::mul #3 fail",
    pkg & "::outside #1 pass"], failing.answer
  doAssert markersRun(failing.ran) == @["math::mul", "outside"],
    describe(failing.ran)

  # A skip alone is exit 0, and the document tells it from a pass. The
  # module's code ran once before this one test too.
  let skipped = protocol(binary, ["--run-exact=skipped"])
  doAssert skipped.ran.exitCode == 0, describe(skipped.ran)
  doAssert statuses(skipped.answer) == @[pkg & "::math::skipped #4 skip"]
  checkInitOnceFirst(skipped.ran, fixtureInits)

  # Two tests with one qualified name: each is selected by its id.
  let twin = protocol(binary, ["--run-exact=#8"])
  doAssert twin.ran.exitCode == 0, describe(twin.ran)
  doAssert markersRun(twin.ran) == @["other::twin 2"], describe(twin.ran)

  # A short name that holds `*` is a name, not a pattern.
  let star = protocol(binary, ["--run-exact=star*"])
  doAssert markersRun(star.ran) == @["math::star*"], describe(star.ran)

proc checkRefusedNames(binary: string) =
  # An ambiguous short name: 64, each candidate's qualified name and id on
  # standard error, no answer, no test run.
  let ambiguous = protocol(binary, ["--run-exact=add"])
  doAssert ambiguous.ran.exitCode == 64, describe(ambiguous.ran)
  doAssert not ambiguous.wrote
  doAssert markersRun(ambiguous.ran).len == 0, describe(ambiguous.ran)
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
    doAssert markersRun(unknown.ran).len == 0, describe(unknown.ran)
    expectContains unknown.ran.errp, "--run-exact=" & test & ": no test"
  # Every name is checked before any test runs: a known test named before
  # an unknown or an ambiguous one does not run.
  for bad in ["nope", "add"]:
    let late = protocol(binary, ["--run-exact=outside", "--run-exact=star*",
      "--run-exact=" & bad])
    doAssert late.ran.exitCode == 64, describe(late.ran)
    doAssert not late.wrote, late.answer
    doAssert markersRun(late.ran).len == 0, describe(late.ran)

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
  # Each refusal: 64, no test run, no answer. It comes after the program's
  # main code (the module's code ran once), never in the middle of a run.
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
    @["--exec-protocol=test/2", "--out=" & paths[4], "--list"]]
  for args in cases:
    let r = run(binary, args)
    doAssert r.exitCode == 64, $args & ": " & describe(r)
    doAssert markersRun(r).len == 0, $args & ": " & describe(r)
    doAssert initMarkers(r) == @fixtureInits, $args & ": " & describe(r)
    expectContains r.errp, "unittest: "
  for path in paths:
    doAssert not fileExists(path), "a refused run wrote " & path

proc checkUnwritable(binary: string) =
  let path = buildDir / "no-such-dir" / "answer.json"
  let r = run(binary, ["--exec-protocol=test/1", "--out=" & path, "--list"])
  doAssert r.exitCode == 70, describe(r)
  expectContains r.errp, path

proc checkClassicInTestOnly(binary: string) =
  # Without the protocol argument a test-only program reads the classic
  # command line, after its main code, over its registered tests.
  let plain = run(binary, [])
  doAssert plain.exitCode == 1, describe(plain)
  doAssert markersRun(plain).len == 11, describe(plain)
  checkInitOnceFirst(plain, fixtureInits)
  let listed = run(binary, ["--list"])
  doAssert listed.exitCode == 0, describe(listed)
  # Nothing is redirected in a test-only build: the module's output comes
  # first, then the suites' code, which lists their tests, then the names.
  expectContains listed.outp, "init: end\n"
  expectContains listed.outp, "suite: math\n::outside\nmath::add\nmath::mul\n"
  doAssert markersRun(listed).len == 0, describe(listed)
  let filtered = run(binary, ["math::add"])
  doAssert filtered.exitCode == 0, describe(filtered)
  doAssert markersRun(filtered) == @["math::add"], describe(filtered)
  # `--run` and `NIMTEST_RESULT_FILE`, as in a classic build.
  let resultFile = buildDir / "test-only-result.json"
  let one = run(binary, ["--run", "math::skipped"],
    [("NIMTEST_RESULT_FILE", resultFile)])
  doAssert one.exitCode == 2, describe(one)
  doAssert markersRun(one) == @["math::skipped"], describe(one)
  expectContains readFile(resultFile), "\"status\":\"SKIP\""

proc checkMainReturned(binary: string) =
  # The tests run after the program's main code returned, and before its
  # global variables were destroyed: the test sees `mainCodeReturned` set by
  # the module's last statement, and `greeting` intact.
  let r = protocol(binary, ["--run-exact=main returned"])
  doAssert r.ran.exitCode == 0, describe(r.ran)
  doAssert markersRun(r.ran) == @["main returned true hello"], describe(r.ran)
  doAssert statuses(r.answer) == @[pkg & "::main returned #11 pass"], r.answer

proc checkEndsTheProcess(quitting, hardExit, aborting: string) =
  # A test that calls `quit(0)`: the exit procedures still run, so the
  # document names it as failed, and the exit code is 1.
  let q = protocol(quitting, ["--run-exact=outside", "--run-exact=quits"])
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
  # with its check's message, and the test named after it did not run.
  let a = protocol(aborting, ["--run-exact=mul", "--run-exact=outside"])
  doAssert a.ran.exitCode == 1, describe(a.ran)
  doAssert statuses(a.answer) == @[pkg & "::math::mul #3 fail"], a.answer
  doAssert markersRun(a.ran) == @["math::mul"], describe(a.ran)
  expectContains a.answer, mulMessage

proc checkLineBreak(binary: string) =
  for args in [@["--list"], @[]]:
    let r = protocol(binary, args)
    doAssert r.ran.exitCode == 70, describe(r.ran)
    doAssert not r.wrote, r.answer
    doAssert markersRun(r.ran).len == 0, describe(r.ran)
    expectContains r.ran.errp, "cannot be named"

proc checkClassicBuild(nim, libDir, binary: string) =
  checkNote(nim, libDir, binary, @[])
  # The tests run where they are declared: the module's last code runs after
  # them.
  let plain = run(binary, [])
  doAssert plain.exitCode == 1, describe(plain)
  doAssert markersRun(plain).len == 11, describe(plain)
  doAssert plain.firstLine("init: end") > plain.firstLine("marker: other::"),
    describe(plain)
  doAssert plain.firstLine("suite: math") < plain.firstLine("marker: math::"),
    describe(plain)
  # No protocol: the arguments are test filters that match nothing, and no
  # answer is written.
  let p = protocol(binary, [])
  doAssert not p.wrote, p.answer
  doAssert markersRun(p.ran).len == 0, describe(p.ran)
  # The run-time selector of the round before is gone: a filter too.
  let entry = run(binary, ["--entrypoint=tests", "--run-exact=math::add"])
  doAssert markersRun(entry).len == 0, describe(entry)
  let listed = run(binary, ["--list"])
  doAssert listed.exitCode == 0, describe(listed)
  doAssert listed.outp.startsWith("::outside\nmath::add\n"), describe(listed)
  let one = run(binary, ["--run", "math::skipped"],
    [("NIMTEST_RESULT_FILE", buildDir / "classic-result.json")])
  doAssert one.exitCode == 2, describe(one)
  expectContains readFile(buildDir / "classic-result.json"),
    "\"status\":\"SKIP\""

proc checkRegistryDeclared(nim, libDir: string) =
  ## Only a test-only build registers: the interface an owner uses exists in
  ## it alone.
  let source = buildDir / "registry_probe.nim"
  writeFile(source, "import std/unittest\n" &
    "echo declared(unittestTakeTests), \" \", declared(unittestRunTest), " &
    "\" \", declared(unittestRegisteredTests), \" \", " &
    "declared(unittestAnswer), \" \", declared(unittestEndTests)\n")
  for (define, want) in [("", "false false false false false"),
      ("-d:entrypoint=main,tests", "false false false false false"),
      ("-d:entrypoint=tests", "true true true true true")]:
    let extra = if define.len > 0: @[define] else: @[]
    let exe = compileSource(nim, libDir, source,
      "registry_probe" & define.replace(",", "_").replace("=", "_"),
      extra).exe
    let r = run(exe, [])
    doAssert r.outp.strip == want, define & ": " & describe(r)

const linkedQualifier =
  "munittest_exec_protocol_linked_fixture::munittest_exec_protocol_linked_fixture"
  ## The linked fixture is in no package: the program's name (its main
  ## module's) and its module's file.

proc linkedAnswer(): string =
  ## The stand-in's answer after running the linked fixture's two
  ## registered tests.
  "standin: " & linkedQualifier & "::linked::first=OK, " & linkedQualifier &
    "::linked::second=OK"

proc checkLinkedTestOnly(nim, libDir, binary: string;
                         wantNote: seq[string]; ownerFirst: bool) =
  # The stand-in owns the arguments: it took the registered tests and runs
  # them, and std/unittest answers nothing after it. Its answer is the only
  # one in the file, and every test ran once.
  checkNote(nim, libDir, binary, wantNote)
  let p = protocol(binary, [])
  doAssert p.ran.exitCode == 0, describe(p.ran)
  doAssert p.answer == linkedAnswer(), p.answer
  doAssert markersRun(p.ran) == @["linked::first", "linked::second",
    "blk::in block"], describe(p.ran)
  expectContains p.ran.outp, "standin answered 2"
  checkInitOnceFirst(p.ran, ["linked top", "linked end"])
  # The person's form: the same, once each.
  let person = run(binary, ["linked::first"])
  doAssert person.exitCode == 0, describe(person)
  doAssert markersRun(person) == @["linked::first", "linked::second",
    "blk::in block"], describe(person)
  if not ownerFirst:
    # The block is declared before the owner is imported, so its test does
    # not know the owner's filters; it runs, as part of the block.
    return
  # The block's test runs where it is declared, under the owner's filters:
  # selected with a filter that names another test, it does not run; the
  # registered tests are the owner's to select.
  let filtered = run(binary, [], [("STANDIN_TESTS_SELECTED", "1"),
    ("STANDIN_FILTER", "linked::first")])
  doAssert markersRun(filtered) == @["linked::first", "linked::second"],
    describe(filtered)
  let blockOnly = run(binary, [], [("STANDIN_TESTS_SELECTED", "1"),
    ("STANDIN_FILTER", "blk::in block")])
  doAssert markersRun(blockOnly) == @["linked::first", "linked::second",
    "blk::in block"], describe(blockOnly)

proc checkLinkedClassic(nim, libDir, binary: string) =
  # A classic build: nothing registers, so the stand-in finds no tests to
  # take; the tests ran where they are declared, with the stand-in's
  # filters, and std/unittest wrote no note and read no argument.
  checkNote(nim, libDir, binary, @[])
  let p = protocol(binary, ["--list"])
  doAssert not p.wrote, p.answer
  expectContains p.ran.outp, "linked suite body"
  expectContains p.ran.outp, "standin: no registered tests"
  let all = run(binary, ["not-a-filter-of-ours"],
    [("STANDIN_TESTS_SELECTED", "1")])
  doAssert all.exitCode == 0, describe(all)
  doAssert markersRun(all) == @["linked::first", "linked::second",
    "blk::in block"], describe(all)
  doAssert all.firstLine("init: linked end") > all.firstLine("marker: "),
    describe(all)
  let filtered = run(binary, ["linked::first"], [
    ("STANDIN_TESTS_SELECTED", "1"), ("STANDIN_FILTER", "linked::second")])
  doAssert markersRun(filtered) == @["linked::second"], describe(filtered)
  # Not selected: the stand-in hands no filter.
  let unselected = run(binary, [], [("STANDIN_FILTER", "linked::second")])
  doAssert markersRun(unselected) == @["linked::first", "linked::second",
    "blk::in block"], describe(unselected)

proc checkLoopInOwnerBlock(nim, libDir, linked: string) =
  ## A loop of tests outside a suite in a block of tests the owner runs
  ## where they are declared: the block declares `unittestRunsWhereDeclared`,
  ## so a test-only build accepts it and each test runs with its own value.
  ## Without the declaration the same loop is refused (control).
  let exe = compileSource(nim, libDir, linked, "loop_in_owner_block",
    ["-d:entrypoint=tests", "-d:fixtureLoopInOwnerBlock"]).exe
  let r = run(exe, [])
  doAssert r.exitCode == 0, describe(r)
  doAssert markersRun(r) == @["linked::first", "linked::second",
    "blk::in block", "loop 0", "loop 1"], describe(r)
  let refused = compileSource(nim, libDir, linked, "loop_unmarked",
    ["-d:entrypoint=tests", "-d:fixtureLoopUnmarked"], expectFailure = true)
  expectContains refused.output, "std/unittest: this test is declared in a " &
    "loop outside a suite"

proc checkSuiteAfterOwner(output: string; owner: string) =
  ## A `suite` that expands after the owner took the registered tests stops
  ## the compile, naming the owner's statement.
  expectContains output, "std/unittest: this suite is declared after " &
    owner
  expectContains output, "which takes the program's registered tests, so " &
    "it would never run"

# ---------------------------------------------------------------------------
# A suite's code runs again for each test (the re-run fixture)
# ---------------------------------------------------------------------------

const
  rerunPkg = "xpkg::sub/munittest_exec_protocol_rerun_fixture"
  rerunNames = ["t0", "t1", "t2", "in block", "deep", "loose"]
  rerunQualified = [rerunPkg & "::cases::t0", rerunPkg & "::cases::t1",
    rerunPkg & "::cases::t2", rerunPkg & "::cases::in block",
    rerunPkg & "::cases::inner::deep", rerunPkg & "::loose"]
  rerunMarkers = ["t0 seen=0", "t1 seen=1", "t2 seen=2", "in block 2",
    "inner::deep", "loose"]
    ## What each test's body prints, in listing order.

proc linesStarting(r: Run; prefix: string): seq[string] =
  for line in r.outp.splitLines:
    if line.startsWith(prefix):
      result.add line.substr(prefix.len)

proc suiteRuns(r: Run): int =
  ## How often the suite's code ran in the process.
  r.linesStarting("suite: cases ").len

proc lifecycle(r: Run): seq[string] =
  ## The runs of the suite's code and the destruction of its variable's
  ## values, in the order they happened.
  for line in r.outp.splitLines:
    if line.startsWith("suite: cases ") or line.startsWith("destroy: "):
      result.add line

proc checkRerunListing(binary: string) =
  # Listing runs the suite's code once, in list mode: no test body runs,
  # nor the suite's `setup` and `teardown`; names computed in a loop are
  # listed as the loop computed them.
  let listed = protocol(binary, ["--list"])
  doAssert listed.ran.exitCode == 0, describe(listed.ran)
  doAssert markersRun(listed.ran).len == 0, describe(listed.ran)
  doAssert listed.ran.linesStarting("setup: ").len == 0, describe(listed.ran)
  doAssert listed.ran.linesStarting("teardown: ").len == 0,
    describe(listed.ran)
  doAssert listed.ran.suiteRuns == 1, describe(listed.ran)
  checkInitOnceFirst(listed.ran, ["top", "end"])
  let list = tests(listed.answer, "test-list/1")
  doAssert list.len == rerunNames.len, listed.answer
  for i, t in list.getElems:
    doAssert t["name"].getStr == rerunNames[i], listed.answer
    doAssert t["qualified"].getStr == rerunQualified[i], listed.answer
  # The classic command line lists without running a body too.
  let classic = run(binary, ["--list"])
  doAssert classic.exitCode == 0, describe(classic)
  doAssert markersRun(classic).len == 0, describe(classic)
  expectContains classic.outp, "cases::t0\ncases::t1\ncases::t2\n"

proc checkRerunSingly(binary: string) =
  # Each test on its own: the suite's code ran for the listing and once
  # more for the test; the test saw its own loop value and the block's
  # variable; the module's code ran once, before both.
  for i, name in rerunNames:
    let r = protocol(binary, ["--run-exact=" & rerunQualified[i]])
    doAssert r.ran.exitCode == 0, name & ": " & describe(r.ran)
    doAssert markersRun(r.ran) == @[rerunMarkers[i]], describe(r.ran)
    doAssert statuses(r.answer) == @[rerunQualified[i] & " #" & $(i + 1) &
      " pass"], r.answer
    checkInitOnceFirst(r.ran, ["top", "end"])
    if name == "loose":
      doAssert r.ran.suiteRuns == 1, describe(r.ran)
    else:
      doAssert r.ran.suiteRuns == 2, describe(r.ran)
      # Its `setup` and `teardown` ran once, in the test's own pass.
      doAssert r.ran.linesStarting("setup: ") == @["2"], describe(r.ran)
      doAssert r.ran.linesStarting("teardown: ") == @["2"], describe(r.ran)

proc checkRerunBatch(binary: string) =
  # A batch of two tests of one suite: the suite's code runs once for the
  # listing and once per test, and each pass runs only its own test.
  let batch = protocol(binary, ["--run-exact=t2", "--run-exact=#1"])
  doAssert batch.ran.exitCode == 0, describe(batch.ran)
  doAssert batch.ran.suiteRuns == 3, describe(batch.ran)
  doAssert markersRun(batch.ran) == @["t2 seen=2", "t0 seen=0"],
    describe(batch.ran)
  doAssert statuses(batch.answer) == @[rerunPkg & "::cases::t2 #3 pass",
    rerunPkg & "::cases::t0 #1 pass"], batch.answer
  doAssert batch.ran.linesStarting("setup: ") == @["2", "3"],
    describe(batch.ran)
  # Each run's value of the suite's variable is destroyed when that run
  # ends, before the next run starts, as a classic build destroys it when
  # the suite ends.
  doAssert batch.ran.lifecycle == @["suite: cases 1", "destroy: 1",
    "suite: cases 2", "destroy: 2", "suite: cases 3", "destroy: 3"],
    describe(batch.ran)
  checkInitOnceFirst(batch.ran, ["top", "end"])

proc checkRerunAll(binary: string) =
  # Every test: one pass for the listing and one per test of the suite.
  let all = protocol(binary, [])
  doAssert all.ran.exitCode == 0, describe(all.ran)
  doAssert markersRun(all.ran) == @rerunMarkers, describe(all.ran)
  doAssert all.ran.suiteRuns == 6, describe(all.ran)
  var want: seq[string] = @[]
  for i, q in rerunQualified:
    want.add q & " #" & $(i + 1) & " pass"
  doAssert statuses(all.answer) == want, all.answer
  checkInitOnceFirst(all.ran, ["top", "end"])
  # The classic command line, run-all: the same tests, the same passes.
  let classic = run(binary, [])
  doAssert classic.exitCode == 0, describe(classic)
  doAssert markersRun(classic) == @rerunMarkers, describe(classic)
  doAssert classic.suiteRuns == 6, describe(classic)

proc checkRerunClassicBuild(binary: string) =
  # The control: a classic build runs the same suite where it is declared,
  # once, and every test sees what it sees in a test-only build.
  let plain = run(binary, [])
  doAssert plain.exitCode == 0, describe(plain)
  doAssert markersRun(plain) == @rerunMarkers, describe(plain)
  doAssert plain.suiteRuns == 1, describe(plain)
  doAssert plain.lifecycle == @["suite: cases 1", "destroy: 1"],
    describe(plain)

proc checkLooseRefusals(nim, libDir, fixture: string) =
  ## A test outside a suite in a loop, or in a module-level `block`, stops
  ## a test-only compile with the remedy; the same program compiles as a
  ## classic build (control), and the fixture without them compiles
  ## test-only (built by the caller).
  let loop = compileSource(nim, libDir, fixture, "loose_loop",
    ["-d:entrypoint=tests", "-d:fixtureLooseLoop"], expectFailure = true)
  expectContains loop.output, "std/unittest: this test is declared in a " &
    "loop outside a suite"
  expectContains loop.output, "Put the loop inside a suite"
  expectContains loop.output, "munittest_exec_protocol_rerun_fixture.nim(80,"
  let blk = compileSource(nim, libDir, fixture, "loose_block",
    ["-d:entrypoint=tests", "-d:fixtureLooseBlock"], expectFailure = true)
  expectContains blk.output, "std/unittest: this test is declared in a " &
    "block at module level, outside a suite"
  for (name, define) in [("loose_loop_classic", "-d:fixtureLooseLoop"),
                         ("loose_block_classic", "-d:fixtureLooseBlock")]:
    let exe = compileSource(nim, libDir, fixture, name, [define]).exe
    let r = run(exe, [])
    doAssert r.exitCode == 0, describe(r)

proc checkNimcallSuiteVar(nim, libDir, fixture: string) =
  ## A `{.nimcall.}` procedure in a suite that uses the suite's variable:
  ## the variable belongs to the procedure a test-only build makes of the
  ## suite's body, so that build stops with an illegal capture; a classic
  ## build compiles it and the test passes (control).
  let refused = compileSource(nim, libDir, fixture, "nimcall_suite_var",
    ["-d:entrypoint=tests", "-d:fixtureNimcallSuiteVar"],
    expectFailure = true)
  expectContains refused.output, "illegal capture 'hits'"
  let exe = compileSource(nim, libDir, fixture, "nimcall_suite_var_classic",
    ["-d:fixtureNimcallSuiteVar"]).exe
  let r = run(exe, ["nimcall::bumps"])
  doAssert r.exitCode == 0, describe(r)
  expectContains r.outp, "[OK] bumps"

proc checkSuiteFaults(binary: string) =
  ## Suite code that misbehaves in a later run of the suite's body.
  let pkg = rerunPkg
  # A test its suite's code no longer declares fails, saying why; the
  # other tests are unaffected.
  let vanished = protocol(binary, ["--run-exact=listed only"])
  doAssert vanished.ran.exitCode == 1, describe(vanished.ran)
  doAssert statuses(vanished.answer) == @[pkg &
    "::vanishing::listed only #7 fail"], vanished.answer
  expectContains tests(vanished.answer, "test-result/1")[0]["message"].getStr,
    "the test was not declared when its suite's code ran again"
  # Suite code that raises after the test ran fails the test, with the
  # exception, though its body passed.
  let raised = protocol(binary, ["--run-exact=before the raise"])
  doAssert raised.ran.exitCode == 1, describe(raised.ran)
  doAssert markersRun(raised.ran) == @["before the raise"],
    describe(raised.ran)
  doAssert statuses(raised.answer) == @[pkg &
    "::raising::before the raise #8 fail"], raised.answer
  expectContains tests(raised.answer, "test-result/1")[0]["message"].getStr,
    "Unhandled exception in the suite's code: raised after the test"
  # A test of another suite is not affected.
  let other = protocol(binary, ["--run-exact=t1"])
  doAssert other.ran.exitCode == 0, describe(other.ran)
  # Suite code that raises while the tests are listed ends the process as
  # it ends a classic run: no answer, no test run, a failing exit code.
  let listing = protocol(binary, ["--run-exact=t1"],
    [("FIXTURE_RAISE_IN_LIST", "1")])
  doAssert listing.ran.exitCode != 0, describe(listing.ran)
  doAssert not listing.wrote, listing.answer
  doAssert markersRun(listing.ran).len == 0, describe(listing.ran)
  expectContains listing.ran.outp & listing.ran.errp, "raised while listing"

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
  writeFile(dir / "both_program.nim", """
import exec_protocols/[ids, registry, writer]
static: addProgramProtocol(completeRequestProtocol, "the package's copy")
import std/unittest

test "t":
  check true
""")
  # The same id added after std/unittest wrote the note: the package's copy
  # sees the note the vendored copy wrote, and stops the compile.
  writeFile(dir / "both_late_program.nim", """
import exec_protocols/[ids, registry, writer]
import std/unittest
static: addProgramProtocol(completeRequestProtocol, "the package's copy")
""")
  let bothLate = compileSource(nim, libDir, dir / "both_late_program.nim",
    label & "_both_late", @paths & @["-d:entrypoint=tests"],
    expectFailure = true)
  expectContains bothLate.output, "std/unittest already wrote the note"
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
    # The package's copy added its id before std/unittest wrote the note.
    checkNote(nim, libDir, both, @["complete-request/1", "test/1"])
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

proc checkOneAnswerer(exe, qualified, marker: string) =
  ## nim-entrypoints answers, alone: the answer file holds its document (it
  ## ends its document with a line break, which `std/unittest`'s own answer
  ## does not), its summary is on standard output, and the test ran once.
  ## In the person's form too, the test runs once: `std/unittest` does not
  ## run the tests again after the program's main code.
  let r = protocol(exe, [])
  doAssert r.ran.exitCode == 0, describe(r.ran)
  doAssert r.answer.endsWith("}\n"), r.answer.escape
  doAssert statuses(r.answer) == @[qualified & " #1 pass"], r.answer
  doAssert markersRun(r.ran) == @[marker], describe(r.ran)
  expectContains r.ran.outp, "1 of 1 tests passed"
  let person = run(exe, [])
  doAssert person.exitCode == 0, describe(person)
  doAssert markersRun(person) == @[marker], describe(person)

proc checkWithPackages(nim, libDir: string) =
  if execProtocolsSrc.len == 0 or entrypointsSrc.len == 0:
    echo "SKIPPED: nim-entrypoints / nim-exec-protocols checkouts are absent"
    return
  let dir = buildDir / "packages"
  createDir(dir)
  let paths = ["--path:" & execProtocolsSrc, "--path:" & entrypointsSrc]

  # nim-entrypoints first, as a program imports it: one note, nim-entrypoints'
  # own, listing test/1 once, and its tests entry answers through the fork's
  # tests in its `tests:` block, which run where they are declared, as part
  # of the block, in a test-only build too.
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
  for define in ["tests", "main,tests"]:
    let exe = compileSource(nim, libDir, dir / "ep_program.nim",
      "ep_program_" & define.replace(",", "_"),
      @paths & @["-d:entrypoint=" & define]).exe
    checkNote(nim, libDir, exe, @["test/1"])
    let listed = protocol(exe, ["--list"])
    doAssert listed.ran.exitCode == 0, describe(listed.ran)
    let names = tests(listed.answer, "test-list/1").getElems.mapIt(
      it["name"].getStr)
    doAssert names == @["one", "two"], listed.answer
    # Under nim-entrypoints `std/unittest` reads no argument: the protocol's
    # own are not test filters, so the selected test runs.
    let one = protocol(exe, ["--run-exact=two"])
    doAssert one.ran.exitCode == 0, describe(one.ran)
    doAssert markersRun(one.ran) == @["blk::two"], describe(one.ran)
    expectContains one.answer, "\"status\":\"pass\""

  # Tests std/unittest registers, at module level: nim-entrypoints takes
  # them and is the program's one answerer, whether it is imported before
  # std/unittest or after the last `suite`. When std/unittest is compiled
  # first it writes the note, and nim-entrypoints, answering the same id,
  # writes nothing more: one note, listing test/1 alone.
  let topLevelTests = """
suite "blk":
  test "one":
    echo "marker: blk::one"
    check true
"""
  writeFile(dir / "first_program.nim",
    "import entrypoints\nimport entrypoints/tests\nimport std/unittest\n\n" &
    topLevelTests & "\nmain:\n  echo \"main\"\n")
  writeFile(dir / "after_last_program.nim", "import std/unittest\n\n" &
    topLevelTests & "\nimport entrypoints\nimport entrypoints/tests\n\n" &
    "main:\n  echo \"main\"\n")
  for name in ["first_program", "after_last_program"]:
    let exe = compileSource(nim, libDir, dir / (name & ".nim"), name,
      @paths & @["-d:entrypoint=tests"]).exe
    checkNote(nim, libDir, exe, @["test/1"])
    checkOneAnswerer(exe, name & "::" & name & "::blk::one", "blk::one")
  # The same programs outside a test-only build: classic, one note.
  checkNote(nim, libDir, compileSource(nim, libDir,
    dir / "after_last_program.nim", "after_last_program_classic",
    @paths & @["-d:entrypoint=main,tests"]).exe, @["test/1"])

  # A `suite` after nim-entrypoints' `main:`, which took the registered
  # tests there, would never run: the compile stops and names `main:`. The
  # control: the same program, classic, compiles.
  writeFile(dir / "after_main_program.nim",
    "import entrypoints\nimport entrypoints/tests\nimport std/unittest\n\n" &
    "main:\n  echo \"main\"\n\n" & topLevelTests)
  let afterMain = compileSource(nim, libDir, dir / "after_main_program.nim",
    "after_main_program", @paths & @["-d:entrypoint=tests"],
    expectFailure = true)
  checkSuiteAfterOwner(afterMain.output, "nim-entrypoints' main:")
  discard compileSource(nim, libDir, dir / "after_main_program.nim",
    "after_main_program_classic", @paths & @["-d:entrypoint=main,tests"])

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
    checkMainReturned(compileSource(nim, libDir, fixture, "main_returned",
      ["-d:entrypoint=tests", "-d:fixtureMainReturned"]).exe)

    # The nested test passes here, so its enclosing test does too.
    let innerPasses = compileSource(nim, libDir, fixture, "inner_passes",
      ["-d:entrypoint=tests", "-d:fixtureInnerPasses"]).exe
    let outer = protocol(innerPasses, ["--run-exact=outer"])
    doAssert outer.ran.exitCode == 0, describe(outer.ran)
    doAssert statuses(outer.answer) == @[pkg & "::other::outer #10 pass"]
    doAssert markersRun(outer.ran) == @["other::outer", "other::inner"],
      describe(outer.ran)

    checkEndsTheProcess(
      compileSource(nim, libDir, fixture, "quitting",
        ["-d:entrypoint=tests", "-d:fixtureQuit"]).exe,
      compileSource(nim, libDir, fixture, "hard_exit",
        ["-d:entrypoint=tests", "-d:fixtureHardExit"]).exe,
      compileSource(nim, libDir, fixture, "aborting",
        ["-d:entrypoint=tests", "-d:fixtureAbort"]).exe)
    checkLineBreak(compileSource(nim, libDir, fixture, "line_break",
      ["-d:entrypoint=tests", "-d:fixtureLineBreak"]).exe)

    # A suite's code runs again for each test that runs.
    let rerunFixture = place("munittest_exec_protocol_rerun_fixture.nim",
      pkgDir / "src" / "sub")
    let rerun = compileSource(nim, libDir, rerunFixture, "rerun",
      ["-d:entrypoint=tests"]).exe
    checkRerunListing(rerun)
    checkRerunSingly(rerun)
    checkRerunBatch(rerun)
    checkRerunAll(rerun)
    checkRerunClassicBuild(compileSource(nim, libDir, rerunFixture,
      "rerun_classic").exe)
    checkLooseRefusals(nim, libDir, rerunFixture)
    checkNimcallSuiteVar(nim, libDir, rerunFixture)
    checkSuiteFaults(compileSource(nim, libDir, rerunFixture, "rerun_faults",
      ["-d:entrypoint=tests", "-d:fixtureSuiteFaults"]).exe)

    # Classic builds: no define, and an entry list that is not `tests` alone.
    checkClassicBuild(nim, libDir,
      compileSource(nim, libDir, fixture, "classic").exe)
    checkClassicBuild(nim, libDir, compileSource(nim, libDir, fixture,
      "classic_main_tests", ["-d:entrypoint=main,tests"]).exe)
    checkRegistryDeclared(nim, libDir)

    # Another owner of the program's arguments: imported first (it claimed
    # the note, so std/unittest writes none), and after the last test
    # (std/unittest wrote the note, listing test/1): either way it takes the
    # registered tests and is the one answerer.
    let linkedDir = buildDir / "linked"
    discard place("munittest_exec_protocol_standin.nim", linkedDir)
    let linked = place("munittest_exec_protocol_linked_fixture.nim", linkedDir)
    checkLinkedTestOnly(nim, libDir, compileSource(nim, libDir, linked,
      "linked_program", ["-d:entrypoint=tests"]).exe, @[], ownerFirst = true)
    checkLinkedTestOnly(nim, libDir, compileSource(nim, libDir, linked,
      "owner_after_last_test", ["-d:entrypoint=tests",
      "-d:fixtureOwnerAfterLastTest"]).exe, @["test/1"], ownerFirst = false)
    checkLinkedClassic(nim, libDir, compileSource(nim, libDir, linked,
      "linked_classic", []).exe)
    # A `suite` after the owner's point stops a test-only compile; the
    # control, a classic build of it, compiles.
    let late = compileSource(nim, libDir, linked, "suite_after_owner",
      ["-d:entrypoint=tests", "-d:fixtureSuiteAfterOwner"],
      expectFailure = true)
    checkSuiteAfterOwner(late.output, "the stand-in's owner point")
    discard compileSource(nim, libDir, linked, "suite_after_owner_classic",
      ["-d:fixtureSuiteAfterOwner"])
    checkLoopInOwnerBlock(nim, libDir, linked)

    checkVendoredCopy()
    checkSecondCopy(nim, libDir)
    checkWithPackages(nim, libDir)
  finally:
    removeDir(buildDir)

main()
