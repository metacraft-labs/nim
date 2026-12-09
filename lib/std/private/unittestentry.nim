#
#
#            Nim's Runtime Library
#        (c) Copyright 2026 Nim Contributors
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## The tests entry of a test-only `std/unittest` program: an implementation
## module of `std/unittest`, with no public API.
##
## A program compiled with `-d:entrypoint=tests` (and not under
## `-d:testutils_test_build`, the JavaScript backend or NimScript) is a test
## program and nothing else. `std/unittest` imports this module in such a
## build only, and calls it from every `suite` and `test`; a program never
## imports it. What it does is described under "The `test/1` protocol" in
## `std/unittest`'s documentation. In short:
##
## * At compile time, where the program's first `suite` or `test` expands
##   (`unittestEntryDeclare`), it declares the program's entry point `tests`,
##   stating that it cannot be combined with any other entry point, and
##   writes the program's Executable Protocol Note, listing `test/1`. Both go
##   through the registry of nim-exec-protocols
##   (https://github.com/metacraft-labs/nim-exec-protocols), in the copy the
##   distribution vendors under `dist/nim-exec-protocols`. The registry, not
##   this module, stops a compile that also puts another entry point in the
##   program, whichever of the two is declared first, and names both. A
##   module that imports `std/unittest` only for `check` or `expect`
##   declares nothing.
## * At run time, when the first `suite` or `test` runs
##   (`unittestEntryBegin`), it reads the program's arguments: with
##   `--exec-protocol=test/1` first it reads that protocol's arguments and
##   registers the exit procedure that writes the answer; with another
##   `--exec-protocol=<id>`, or `--entrypoint[=<name>]` (also
##   `--entrypoint <name>`), it exits with 64; otherwise the arguments are
##   `std/unittest`'s classic command line, and this module does nothing
##   more.
## * Under `test/1`, `std/unittest` registers each test as it is declared
##   (`unittestEntryRegister`), asks whether to run it
##   (`unittestEntrySelects`), and reports how it ended
##   (`unittestEntryStarted`, `unittestEntryEnded`). When the program ends,
##   this module writes the answer file and ends the process with the exit
##   code the answer gives.
##
## The dependency runs one way: `std/unittest` calls this module, and this
## module knows nothing of `std/unittest`'s types or state. What it needs
## from there (a failed test's message, should the process end inside a
## test) it is handed as a procedure.

import std/[macros, macrocache, strutils, monotimes, times, exitprocs,
  compilesettings, os]
from std/staticos import nil

when defined(nimPreviewSlimSystem):
  import std/[assertions, syncio]

# The vendored copy (dist/nim-exec-protocols/VENDORED.md), by its path
# relative to this file, so it is found wherever the distribution is.
import "../../../dist/nim-exec-protocols/src/exec_protocols/ids"
import "../../../dist/nim-exec-protocols/src/exec_protocols/registry"

# ---------------------------------------------------------------------------
# Compile time: the entry point and the note
# ---------------------------------------------------------------------------

const
  unittestEntryBy* = "std/unittest's suite and test (std/unittest, " &
    "built with -d:entrypoint=tests)"
    ## How this module names itself in the registry: the same text at every
    ## declaration, so the registry reads the repeats as one declaration.
  unittestEntryName = "tests"
    ## The entry point this module defines.
  noteWrittenHere = CacheCounter"std.unittestentry.noteWritten"
    ## Non-zero once this module has written the program's note.

proc unittestEntryNote(at: NimNode): NimNode {.compileTime.} =
  ## The work of `unittestEntryDeclare`.
  # At every `suite` and `test`: a repeat changes nothing, and an entry
  # another library declared since the last one is refused here.
  addProgramEntry(unittestEntryName, unittestEntryBy, combinable = false, at)
  result = newEmptyNode()
  if noteWrittenHere.value != 0:
    return
  noteWrittenHere.inc
  addProgramProtocol(testProtocol, unittestEntryBy, at)
  let ids = programProtocols()
  for id in ids:
    if id != testProtocol:
      # A library that answers a protocol declares its entry point, which
      # the registry has refused above; one that does not can still have
      # added an id. This program would list it and refuse it.
      error("std/unittest: this test-only program answers " & testProtocol &
        " and nothing else, but another library of the program added the " &
        "protocol " & id & " to its Executable Protocol Note; keep the " &
        "tests in a test program of their own", at)
  # The registry's statement places the note's record at the C file's
  # scope also when this `suite` or `test` is in a routine; the record is
  # then part of the routine's code, so it is in the program only when the
  # program calls that routine.
  result = programNote(unittestEntryBy, ids, at)

macro unittestEntryDeclare*(at: untyped): untyped =
  ## Declares the program's entry point `tests`, not combinable, and, the
  ## first time, adds `test/1` to the program's Executable Protocol Note and
  ## returns the statement that writes it. `std/unittest` calls it where
  ## each `suite` and `test` expands; `at` is the node of the user's code
  ## whose position the registry's messages name.
  ##
  ## The note's record is a definition of the C file of the module where
  ## that first `suite` or `test` is, also when it is in a routine; in a
  ## routine the program never calls it is not generated, and the program
  ## then carries no note.
  unittestEntryNote(at)

proc unittestFirstQuoted(line: string): string {.compileTime.} =
  ## The text of the first `"..."` in `line`, or "".
  let start = line.find('"')
  if start >= 0:
    let stop = line.find('"', start + 1)
    if stop > start:
      return line[start + 1 ..< stop]

type UnittestPackage = object
  name, root, srcDir: string

proc unittestPackageAt(dir: string): UnittestPackage {.compileTime.} =
  ## The package whose root is `dir`, or an empty name: a `.nimble` file
  ## there (the first by name; its `srcDir`), else a reprobuild `repro.nim`
  ## with a `package <name>:` line. The same rule as nim-entrypoints'
  ## `testQualifier`, so a test has one qualified name whichever of the two
  ## lists it.
  var nimbles: seq[string] = @[]
  for entry in staticos.staticWalkDir(dir):
    if entry.kind in {staticos.pcFile, staticos.pcLinkToFile} and
        entry.path.endsWith(".nimble"):
      nimbles.add entry.path
  if nimbles.len > 0:
    var first = nimbles[0]
    for n in nimbles:
      if n < first:
        first = n
    let base = first.extractFilename
    result = UnittestPackage(name: base[0 ..< base.len - ".nimble".len],
      root: dir)
    for line in staticRead(first).splitLines():
      let code = line.strip()
      if code.startsWith("srcDir") and '=' in code:
        result.srcDir = unittestFirstQuoted(code).strip(chars = {'/', '.'})
    return
  let repro = dir / "repro.nim"
  if staticos.staticFileExists(repro):
    for line in staticRead(repro).splitLines():
      let code = line.strip()
      if code.startsWith("package ") and code.endsWith(":"):
        let name = code["package ".len ..< code.len - 1].strip()
        if name.len > 0:
          return UnittestPackage(name: name, root: dir)

var unittestQualifierCache {.compileTime.}: seq[
  tuple[file, qualifier: string]]

proc unittestQualifier*(file: string): string {.compileTime.} =
  ## `<package>::<module>` for a test declared in the source file `file`
  ## (an absolute path): see "Names" under "The `test/1` protocol" in
  ## `std/unittest`'s documentation.
  for cached in unittestQualifierCache:
    if cached.file == file:
      return cached.qualifier
  var pkg: UnittestPackage
  var dir = file.parentDir
  while dir.len > 0:
    pkg = unittestPackageAt(dir)
    if pkg.name.len > 0:
      break
    let parent = dir.parentDir
    if parent == dir or parent.len == 0:
      break
    dir = parent
  var module = file.replace('\\', '/')
  if module.endsWith(".nim"):
    module.setLen(module.len - ".nim".len)
  if pkg.name.len == 0:
    # No package holds the module: the program's own name, and the
    # module's path below the program's directory.
    pkg = UnittestPackage(
      name: querySetting(SingleValueSetting.projectName),
      root: querySetting(SingleValueSetting.projectPath))
  let root = pkg.root.replace('\\', '/') & "/"
  if module.startsWith(root):
    module = module[root.len .. ^1]
    if pkg.srcDir.len > 0 and module.startsWith(pkg.srcDir & "/"):
      module = module[pkg.srcDir.len + 1 .. ^1]
  else:
    module = module.extractFilename
  result = pkg.name & "::" & module
  unittestQualifierCache.add((file, result))

# ---------------------------------------------------------------------------
# Run time: the program's arguments, the selection and the answer
# ---------------------------------------------------------------------------

type
  UnittestEntryMode* = enum
    ## What the program's arguments asked for (`unittestEntryBegin`).
    uemClassic,  ## no protocol: the arguments are `std/unittest`'s classic
                 ## command line
    uemList,     ## `test/1` `--list`: no test runs
    uemRun       ## `test/1`: the tests selected run

  UnittestEntryTest = object
    ## A test as `test/1` names it.
    name: string        ## the short name
    qualified: string
    valid: bool         ## no part is empty or holds CR, LF or NUL

  UnittestEntryOutcome = object
    index: int          ## the test's place in the listing
    status: string      ## `pass`, `fail` or `skip`
    durationMs: int64
    message: string

const
  execProtocolPrefix = "--exec-protocol="
  entrySelector = "--entrypoint"
  runIdEnv = "EXEC_PROTOCOL_RUN_ID"
  slotEnv = "EXEC_PROTOCOL_SLOT"

# Thread-local: the answer is written from an exit procedure, and by then
# the program's ordinary globals have been destroyed (their destructors run
# when the main module ends), while the main thread's thread-local
# variables are still there.
var
  entryBegun {.threadvar.}: bool
  entryMode {.threadvar.}: UnittestEntryMode
  entryOut {.threadvar.}: string
    ## `--out=<path>`.
  entryExact {.threadvar.}: seq[string]
    ## The `--run-exact=<test>` arguments, as given.
  entryRunId {.threadvar.}: string
  entrySlotGiven {.threadvar.}: bool
  entrySlot {.threadvar.}: int
  entryTests {.threadvar.}: seq[UnittestEntryTest]
    ## Every test, in the order the tests were declared: the listing.
  entryOutcomes {.threadvar.}: seq[UnittestEntryOutcome]
    ## The tests that ran, in the order they ended.
  entryRunning {.threadvar.}: bool
  entryCurrent {.threadvar.}: int
    ## While `entryRunning`, the test running now (its index), so that a
    ## test that ends the process is reported as failed.
  entryCurrentStart {.threadvar.}: MonoTime
  entryFailureMessage {.threadvar.}: proc (): string {.nimcall, gcsafe.}
    ## `std/unittest`'s message for the test running now, should the
    ## process end inside it.

when defined(windows):
  proc unittestEntryExitNow(code: cint) {.importc: "_exit",
    header: "<stdlib.h>", noreturn.}
else:
  proc unittestEntryExitNow(code: cint) {.importc: "_exit",
    header: "<unistd.h>", noreturn.}

proc entryEnd(code: int) {.noreturn.} =
  ## Ends the process with `code` at once. Called from the exit procedure,
  ## which runs from the C runtime's `atexit` once the program result has
  ## been taken, so neither `setProgramResult` nor `quit` can set the code
  ## there; and before any test ran. Standard output and standard error are
  ## flushed; exit procedures that have not run yet do not run.
  flushFile(stdout)
  flushFile(stderr)
  unittestEntryExitNow(cint(code))

proc entryRefuse(code: int; message: string) {.noreturn.} =
  ## Names the problem on standard error and ends the process with `code`;
  ## no answer is written.
  stderr.writeLine("unittest: " & message)
  entryEnd(code)

proc isIdForm(test: string): bool =
  ## Whether `--run-exact=<test>` reads `test` as an id: `#` and digits.
  if test.len < 2 or test[0] != '#':
    return false
  for i in 1 ..< test.len:
    if test[i] notin {'0'..'9'}:
      return false
  true

proc isDecimalText(s: string): bool =
  if s.len == 0:
    return false
  for c in s:
    if c notin {'0'..'9'}:
      return false
  true

proc nameIsValid(name: string; parts: openArray[string]): bool =
  ## `test/1`: no part of the qualified name is empty, and none holds a
  ## line break or a NUL.
  if name.len == 0:
    return false
  for part in parts:
    if part.len == 0:
      return false
    for c in part:
      if c in {'\r', '\n', '\0'}:
        return false
  true

proc matches(index: int; test: string): bool =
  ## Whether `test` (an id, a qualified name or a short name, read as
  ## `test/1` reads it) names the test at `index`.
  let t = entryTests[index]
  if not t.valid:
    return false
  if isIdForm(test):
    return test == "#" & $(index + 1)
  if "::" in test:
    return t.qualified == test
  t.name == test

proc jsonString(s: string): string =
  ## `s` as a JSON string (RFC 8259, section 7).
  result = newStringOfCap(s.len + 2)
  result.add '"'
  for c in s:
    case c
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\b': result.add "\\b"
    of '\f': result.add "\\f"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    else:
      if ord(c) < 32:
        result.add "\\u00"
        result.add toHex(ord(c), 2)
      else:
        result.add c
  result.add '"'

proc testJson(index: int): string =
  let t = entryTests[index]
  "{\"name\":" & jsonString(t.name) & ",\"qualified\":" &
    jsonString(t.qualified) & ",\"id\":" & jsonString("#" & $(index + 1))

proc listDocument(): string =
  result = "{\"schema\":\"test-list/1\",\"tests\":["
  for i in 0 ..< entryTests.len:
    if i > 0:
      result.add ","
    result.add testJson(i)
    result.add "}"
  result.add "]}"

proc resultDocument(): string =
  result = "{\"schema\":\"test-result/1\",\"tests\":["
  for i, o in entryOutcomes:
    if i > 0:
      result.add ","
    result.add testJson(o.index)
    result.add ",\"status\":" & jsonString(o.status) & ",\"durationMs\":" &
      $o.durationMs
    if o.message.len > 0:
      result.add ",\"message\":" & jsonString(o.message)
    result.add "}"
  result.add "]}"

proc resultExit(): int =
  ## The exit code the result document gives.
  for o in entryOutcomes:
    if o.status == "fail":
      return 1
  0

proc writeAnswer(document: string) =
  ## Writes the answer file once, whole: a temporary file in the same
  ## directory, renamed onto the path. A failure is named on standard error
  ## with exit code 70.
  let temporary = entryOut & ".tmp-" & $getCurrentProcessId()
  try:
    writeFile(temporary, document)
    moveFile(temporary, entryOut)
  except CatchableError as e:
    try:
      if fileExists(temporary):
        removeFile(temporary)
    except CatchableError:
      discard
    entryRefuse(exitSoftware, "cannot write the answer file " &
      entryOut.escape & ": " & e.msg)

proc checkNames(indices: openArray[int]) =
  ## Exits with 70, before anything is written, when a test among `indices`
  ## cannot be named under `test/1`.
  for i in indices:
    if not entryTests[i].valid:
      entryRefuse(exitSoftware, "the test " & entryTests[i].qualified.escape &
        " cannot be named (a part of its name is empty or holds a line " &
        "break or a NUL); rename the test")

proc candidates(indices: openArray[int]): string =
  for i in indices:
    result.add "\n  " & entryTests[i].qualified & " #" & $(i + 1)

proc outcomeIndices(): seq[int] =
  for o in entryOutcomes:
    result.add o.index

proc finishEntry() =
  ## The exit procedure of a `test/1` run or listing: the program's code has
  ## run, every test it declared was met (or the process is ending from
  ## inside a test), so the answer can be complete.
  if entryRunning:
    # The process is ending from inside a test (`quit`, `abortOnError`):
    # the tests after it were never met, so no name can be called unknown,
    # and that test failed.
    entryRunning = false
    var message = ""
    if entryFailureMessage != nil:
      message = entryFailureMessage()
    if message.len > 0:
      message.add "\n"
    message.add "the test ended the process before it finished"
    entryOutcomes.add UnittestEntryOutcome(index: entryCurrent,
      status: "fail",
      durationMs: (getMonoTime() - entryCurrentStart).inMilliseconds,
      message: message)
    checkNames(outcomeIndices())
    writeAnswer(resultDocument())
    entryEnd(1)
  case entryMode
  of uemList:
    var all: seq[int] = @[]
    for i in 0 ..< entryTests.len:
      all.add i
    checkNames(all)
    writeAnswer(listDocument())
    entryEnd(exitAnswered)
  of uemRun:
    # The names are checked here, as the program ends: its tests are known
    # only once its code has run. Tests a name before an unknown one
    # selected have run by now; the answer is not written.
    for test in entryExact:
      var found: seq[int] = @[]
      for i in 0 ..< entryTests.len:
        if matches(i, test):
          found.add i
      if found.len == 0:
        var all: seq[int] = @[]
        for i in 0 ..< entryTests.len:
          all.add i
        entryRefuse(exitUsage, "--run-exact=" & test & ": no test is named " &
          "so (a test is named by its id, #<n>, its qualified name or its " &
          "short name, as --list writes them); the tests are:" &
          candidates(all))
      if found.len > 1:
        entryRefuse(exitUsage, "--run-exact=" & test & ": names " &
          $found.len & " tests; select one by its qualified name or its id:" &
          candidates(found))
    checkNames(outcomeIndices())
    writeAnswer(resultDocument())
    entryEnd(resultExit())
  of uemClassic:
    discard

proc readProtocolArguments() =
  ## Reads `test/1`'s arguments (`paramStr(2)` on), refusing with 64 what
  ## the protocol does not define, and sets up the listing or the run.
  var list = false
  var runId, slot = ""
  var problem = ""
  for i in 2 .. paramCount():
    let arg = paramStr(i)
    if arg == "--list":
      list = true
    elif arg.startsWith("--run-exact="):
      let test = arg.substr("--run-exact=".len)
      if test.len == 0:
        problem = "--run-exact= needs a test: --run-exact=<test>"
      entryExact.add test
    elif arg.startsWith("--out="):
      if entryOut.len > 0:
        problem = "--out is given twice"
      entryOut = arg.substr("--out=".len)
      if entryOut.len == 0:
        problem = "--out= needs a path: --out=<path>"
    elif arg.startsWith("--run-id="):
      runId = arg.substr("--run-id=".len)
      if runId.len == 0:
        problem = "--run-id= needs a value: --run-id=<id>"
    elif arg.startsWith("--slot="):
      slot = arg.substr("--slot=".len)
      if not slot.isDecimalText:
        problem = arg & ": a slot is a decimal integer from 0"
    else:
      problem = arg.escape & " is not an argument of " & testProtocol &
        " (it takes --out=<path>, --list, --run-exact=<test>, " &
        "--run-id=<id> and --slot=<n>)"
    if problem.len > 0:
      break
  if problem.len == 0 and entryOut.len == 0:
    problem = testProtocol & " needs --out=<path>, the answer file"
  if problem.len == 0 and list and entryExact.len > 0:
    problem = "--list cannot be combined with --run-exact"
  if problem.len == 0:
    # The argument wins; the environment is read only without it.
    if runId.len == 0:
      runId = getEnv(runIdEnv)
    if slot.len == 0:
      slot = getEnv(slotEnv)
      if slot.len > 0 and not slot.isDecimalText:
        problem = slotEnv & "=" & slot & ": a slot is a decimal integer " &
          "from 0"
  if problem.len == 0 and slot.len > 0:
    try:
      entrySlot = parseInt(slot)
      entrySlotGiven = true
    except ValueError:
      problem = "the slot " & slot & " is out of range"
  if problem.len > 0:
    entryRefuse(exitUsage, problem)
  entryRunId = runId
  # A program a test starts does not inherit them.
  delEnv(runIdEnv)
  delEnv(slotEnv)
  entryMode = if list: uemList else: uemRun
  addExitProc(finishEntry)

proc unittestEntryBegin*(failureMessage: proc (): string {.nimcall, gcsafe.}):
    UnittestEntryMode =
  ## Called when each `suite` and `test` runs, before anything else; the
  ## first call reads the program's arguments and the others return what
  ## it found. `failureMessage` gives the message of the test running now,
  ## for a test that ends the process.
  ##
  ## * `--exec-protocol=test/1` first: reads the protocol's arguments and
  ##   registers the exit procedure that writes the answer. Arguments the
  ##   protocol does not define exit with 64.
  ## * `--exec-protocol=<another id>` first: exits with 64; this program
  ##   answers `test/1` alone.
  ## * `--entrypoint[=<name>]` (also `--entrypoint <name>`) first: exits
  ##   with 64; a test-only program has no entry selector.
  ## * Otherwise `uemClassic`: the arguments are `std/unittest`'s.
  if entryBegun:
    return entryMode
  entryBegun = true
  entryMode = uemClassic
  entryFailureMessage = failureMessage
  when nimvm:
    discard
  else:
    if paramCount() < 1:
      return entryMode
    let first = paramStr(1)
    if first.startsWith(execProtocolPrefix):
      let id = first.substr(execProtocolPrefix.len)
      if id != testProtocol:
        entryRefuse(exitUsage, first & ": this program answers " &
          testProtocol & " only (its Executable Protocol Note)")
      readProtocolArguments()
    elif first == entrySelector or first.startsWith(entrySelector & "="):
      entryRefuse(exitUsage, first & ": this is a test program " &
        "(built with -d:entrypoint=tests), which has no entry selector; " &
        "give it its test filters, or run it as --exec-protocol=" &
        testProtocol & " --out=<path>")
  entryMode

proc unittestEntryRegister*(qualifier: string; suites: openArray[string];
                            name: string): int =
  ## Adds a test to the listing, under `test/1`, and returns its index; -1
  ## otherwise. `qualifier` is `<package>::<module>` (`unittestQualifier`),
  ## `suites` the enclosing suites' names, outermost first. A test declared
  ## inside another test's body is part of that test and is not registered;
  ## `std/unittest` does not call this for it.
  if entryMode notin {uemList, uemRun}:
    return -1
  var parts = qualifier.split("::")
  var qualified = qualifier
  for suite in suites:
    qualified.add "::" & suite
    parts.add suite
  qualified.add "::" & name
  parts.add name
  entryTests.add UnittestEntryTest(name: name, qualified: qualified,
    valid: nameIsValid(name, parts))
  entryTests.high

proc unittestEntrySelects*(index: int): bool =
  ## Whether the test at `index` (from `unittestEntryRegister`) runs: none
  ## under `--list`; under a run, every test without `--run-exact`, else
  ## the ones a `--run-exact` names. A test declared inside another test
  ## (index -1) is part of that test and runs with it.
  case entryMode
  of uemList:
    false
  of uemRun:
    if index < 0 or entryExact.len == 0:
      return true
    for test in entryExact:
      if matches(index, test):
        return true
    false
  of uemClassic:
    true

proc unittestEntryStarted*(index: int) =
  ## The test at `index` starts running.
  if entryMode == uemRun and index >= 0:
    entryRunning = true
    entryCurrent = index
    entryCurrentStart = getMonoTime()

proc unittestEntryEnded*(index: int; status, message: string) =
  ## The test at `index` ended, as `pass`, `fail` or `skip`; `message` is
  ## the failure, or the reason for a skip ("" for none).
  if entryMode != uemRun or index < 0:
    return
  entryRunning = false
  entryOutcomes.add UnittestEntryOutcome(index: index, status: status,
    durationMs: (getMonoTime() - entryCurrentStart).inMilliseconds,
    message: message)

proc unittestEntryRunId*(): string =
  ## The run id a runner gave a `test/1` run, or "".
  entryRunId

proc unittestEntrySlot*(): int =
  ## The slot a runner gave a `test/1` run, or -1.
  if entrySlotGiven: entrySlot else: -1
