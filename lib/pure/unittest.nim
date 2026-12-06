#
#
#            Nim's Runtime Library
#        (c) Copyright 2015 Nim Contributors
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## :Author: Zahary Karadjov
##
## This module implements boilerplate to make unit testing easy.
##
## The test status and name is printed after any output or traceback.
##
## Tests can be nested, however failure of a nested test will not mark the
## parent test as failed. Setup and teardown are inherited. Setup can be
## overridden locally.
##
## Compiled test files as well as `nim c -r <testfile.nim>`
## exit with 0 for success (no failed tests) or 1 for failure.
##
## Testament
## =========
##
## Instead of `unittest`, please consider using
## `the Testament tool <testament.html>`_ which offers process isolation for your tests.
##
## Alternatively using `when isMainModule: doAssert conditionHere` is usually a
## much simpler solution for testing purposes.
##
## Running a single test
## =====================
##
## Specify the test name as a command line argument.
##
##   ```cmd
##   nim c -r test "my test name" "another test"
##   ```
##
## Multiple arguments can be used.
##
## Running a single test suite
## ===========================
##
## Specify the suite name delimited by `"::"`.
##
##   ```cmd
##   nim c -r test "my test name::"
##   ```
##
## Selecting tests by pattern
## ==========================
##
## A single ``"*"`` can be used for globbing.
##
## Delimit the end of a suite name with `"::"`.
##
## Tests matching **any** of the arguments are executed.
##
##   ```cmd
##   nim c -r test fast_suite::mytest1 fast_suite::mytest2
##   nim c -r test "fast_suite::mytest*"
##   nim c -r test "auth*::" "crypto::hashing*"
##   # Run suites starting with 'bug #' and standalone tests starting with '#'
##   nim c -r test 'bug #*::' '::#*'
##   ```
##
## Examples
## ========
##
##   ```nim
##   suite "description for this stuff":
##     echo "suite setup: run once before the tests"
##
##     setup:
##       echo "run before each test"
##
##     teardown:
##       echo "run after each test"
##
##     test "essential truths":
##       # give up and stop if this fails
##       require(true)
##
##     test "slightly less obvious stuff":
##       # print a nasty message and move on, skipping
##       # the remainder of this block
##       check(1 != 1)
##       check("asd"[2] == 'd')
##
##     test "out of bounds error is thrown on bad access":
##       let v = @[1, 2, 3]  # you can do initialization here
##       expect(IndexDefect):
##         discard v[4]
##
##     echo "suite teardown: run once after the tests"
##   ```
##
## Runner protocol
## ===============
##
## A compiled test binary can also be driven from the outside, one test per
## process, by a runner that does the scheduling itself. Four flags make that
## possible:
##
## ===================== =======================================================
## flag                  effect
## ===================== =======================================================
## `--list`              print one `suite::test` name per line
## `--list-json`         print the same set as a JSON catalog, with the
##                       per-test metadata described below
## `--run "suite::test"` run exactly that one test; exit code 0 for a pass,
##                       1 for a failure, 2 for a skip
## `--catalog FILE`      write a `name` to `bodyHash` map to FILE, or to
##                       stdout when FILE is `-`
## ===================== =======================================================
##
## When the `NIMTEST_RESULT_FILE` environment variable names a file, `--run`
## writes the status, duration, checkpoints and exception of the test to it.
##
## What lands on standard output
## -----------------------------
##
## In the three modes whose document goes to standard output — `--list`,
## `--list-json` and `--catalog -` — the document is the ONLY thing there. The
## program's own output, whether from a `suite` body, from a C library writing
## to `stdout` directly, or from a child process that inherits the descriptor,
## is redirected to standard error for the duration of the run.
##
## This is not tidiness. A `suite` body executes when the suite is declared,
## which is long before the document is written, so without the redirection an
## `echo` in one would be interleaved with the document on the same descriptor.
## For `--list` that is unrecoverable rather than merely untidy: a write with no
## trailing newline does not add a spurious line, it prefixes itself to a real
## test name, and no consumer can tell the result from a genuine name.
##
## Nothing is discarded — the author's output still appears on standard error —
## and nothing is added to standard output. A consumer that merges the two
## streams itself (`prog --list >file 2>&1`) opts back into the ambiguity.
##
## `--catalog FILE` and `--run` are untouched, since neither writes a document
## to standard output; under `--run`, standard output belongs to the test.
## Nothing is claimed when the first argument is `--exec-protocol=<id>` or
## nim-entrypoints' `--entrypoint=<name>`: the answer then goes to a file
## (`test/1`), or is nim-entrypoints' to print.
##
## The `test/1` protocol
## ---------------------
##
## A test-only program answers the `test/1` protocol of the Executable
## Protocol Note (https://github.com/metacraft-labs/nim-exec-protocols): a
## runner learns from the program's file, without running it, that the
## program lists and runs its tests on request, and then calls it as
##
##   ```cmd
##   prog --exec-protocol=test/1 --out=PATH [--run-id=ID] [--slot=N] [--list | --run-exact=TEST...]
##   ```
##
## A program is test-only when it is compiled with `-d:entrypoint=tests`, the
## build that holds a program's tests and nothing else (the name comes from
## nim-entrypoints, https://github.com/metacraft-labs/nim-entrypoints). The
## mode is decided when the program is compiled, never from its arguments:
##
## * **Test-only** (`-d:entrypoint=tests`, on a backend with an argument
##   vector, that is not the JavaScript backend). `std/unittest` writes the
##   program's Executable Protocol Note, listing `test/1`, and answers the
##   protocol. Without `--exec-protocol=` as the first argument the arguments
##   are the classic command line below, for a person.
## * **Classic** (every other build). No note and no protocol: the arguments
##   are the classic command line. `--exec-protocol=test/1` given to such a
##   program is a test filter that matches no test, and no answer file is
##   written, which a runner reads as no answer.
## * **With nim-entrypoints** in the program, nim-entrypoints owns the
##   program's arguments and its note: it answers `test/1` itself and runs
##   the tests of its `tests:` blocks. `std/unittest` then reads no argument
##   (see "Programs built with nim-entrypoints" below).
##
## The arguments after `--exec-protocol=test/1` come in any order:
##
## ==================== =========================================================
## argument             effect
## ==================== =========================================================
## `--out=PATH`         required: the answer file. It is written once, whole (a
##                      temporary file next to it, renamed onto it), or not at
##                      all.
## `--list`             write the tests (`test-list/1`) and run none
## `--run-exact=TEST`   run the test `TEST` names; repeatable. Without `--list`
##                      or `--run-exact` every test runs.
## `--run-id=ID`        the runner's id for the run (or `EXEC_PROTOCOL_RUN_ID`)
## `--slot=N`           the slot the process runs in, a decimal integer from 0
##                      (or `EXEC_PROTOCOL_SLOT`)
## ==================== =========================================================
##
## Anything else (no `--out`, another argument, `--list` with `--run-exact`, a
## run id or slot that is not one) exits with 64 before any test runs, and so
## does another `--exec-protocol=<id>` that the note does not list. The
## argument wins over the environment variable, which is then not read; both
## variables are removed from the environment, so a program a test starts
## does not inherit them, and a test reads the values with `unittestRunId`
## and `unittestSlot`. Standard output and standard error belong to the
## tests: nothing is redirected, and `NIMTEST_RESULT_FILE` is not read.
##
## **Names.** Every test has three spellings, all of them in the listing: its
## qualified name `<package>::<module>::<suite>::<name>` (no suite part outside
## a suite), its short name `<name>`, and its id `#<n>`, its place in the
## listing (`#1` first). The package is the Nimble package that holds the
## module that declares the test: the nearest directory above the module's
## file that holds a `.nimble` file, else one that holds a reprobuild
## `repro.nim` (`package <name>:`), else the program's own name. The module is
## the file's path below that directory, without `.nim` and without the
## package's `srcDir`, `/` between directories. Both are taken when the module
## is compiled; the suite and the name are the strings the program passes to
## `suite` and `test`. Two tests may have the same short name, or even the
## same qualified name. `--run-exact=TEST` reads `TEST` as an id when it is
## `#` and digits, else as a qualified name when it holds `::`, else as a
## short name, and it must name exactly one test.
##
## **Running.** `std/unittest` runs a test where the program declares it, so a
## batch of `--run-exact` runs its tests in the order the program declares
## them, each once however often it is named, and the results are listed in
## the order the tests ran. A test is selected when it registers, so a name
## that turns out to name no test, or several, is refused (exit 64, naming each
## candidate's qualified name and id on standard error) when the program ends:
## a test it named may have run by then. A test declared inside another test's
## body is part of that test: it is not listed, has no id, and its failure
## fails the enclosing test.
##
## **Answers.** `--list` writes
## `{"schema":"test-list/1","tests":[{"name":..,"qualified":..,"id":"#1"},...]}`
## and exits with 0. A run writes, for the tests that ran,
## `{"schema":"test-result/1","tests":[{"name":..,"qualified":..,"id":..,
## "status":"pass","durationMs":3},...]}`, `status` being `pass`, `fail` or
## `skip` and `message` the failure (the checkpoints and the exception) or the
## reason for a skip, and then ends the process itself, with exit code 1 when
## a test failed, else 0, so the code and the document agree. The document is
## written when the program ends, from an exit procedure that `std/unittest`
## registers when it is initialised, and the process then ends at once. Exit
## procedures run in the reverse order of their registration, so those
## registered later (by the test module's own code, say) run before the
## document is written, and those registered earlier (by modules initialised
## before `std/unittest`) do not run; none of them can change the exit code.
## A test that ends the process (`quit`, `abortOnError`) is
## written as `fail` and the exit code is 1. A test name with an empty part, a
## line break or a NUL cannot be listed or reported: the program exits with 70
## and writes nothing. An answer file that cannot be written is named on
## standard error, with exit code 70.
##
## **The note.** The note is written into the program when `std/unittest` is
## compiled, through the copy of nim-exec-protocols under the distribution's
## `dist/nim-exec-protocols`, whose registry a program shares with every
## other library that answers protocols on its first argument: it is written
## only when no library has claimed the note (nim-entrypoints claims it when
## it is imported). Import such a library before `std/unittest`.
## `std/unittest` writes the note as one that answers at start-up (its tests
## run, and the protocol is answered, from the code it runs when it is
## initialised), so the registry refuses a library that claims the note
## after it: the compile stops at that library's claim, naming both modules,
## wherever that import sits, after the last `suite` and `test` too. The
## refusal runs in the copy of nim-exec-protocols that the claiming library
## imports, so that copy must be one whose `programNote` takes
## `answersAtStartup`. For a library with an older copy, or one that does
## not claim the note (reprobuild's `ct_test_unittest_parallel`), the next
## `suite` or `test` that expands
## where its names are visible, or after its claim, stops the compile with
## this module's own message; imported after the last of them, it is not
## caught, and the program would answer `test/1` twice.
##
## Programs built with nim-entrypoints
## -----------------------------------
##
## When nim-entrypoints is in the program (its `entryArgs` and `parseSelector`
## are visible where `suite` and `test` expand, or it claimed the program's
## note), it owns the arguments and answers `test/1`; `std/unittest` writes no
## note, answers nothing, reads no argument and leaves standard output alone.
## Its tests take as filters what nim-entrypoints hands a test framework
## (`frameworkArgs()`, when the tests entry was selected), and nothing
## otherwise. The same holds for reprobuild's `ct_test_unittest_parallel`
## (`queueProtocolExitHook` and `entryRunWanted` visible), which wraps this
## module and reads the command line itself.
##
## Backends
## --------
##
## The protocol needs the argument vector, so it exists only on backends that
## have one. On the JavaScript backend `unittest` cannot read command line
## arguments at all: every flag above is ignored there and a test binary always
## behaves as if it had been run with none. A runner must not drive a
## JavaScript-compiled test binary through these flags.
##
## Catalog fields
## --------------
##
## Every row of `--list-json` carries:
##
## ================= ==========================================================
## field             value
## ================= ==========================================================
## `name`            `suite::test`, or `::test` outside a suite
## `suite`           the suite name; empty outside a suite
## `test`            the test name
## `file`            the declaring file, relative to the project directory
## `line`            1-based line of the `test` call
## `column`          0-based column of the `test` call
## `kind`            always `"in-process"`; see below
## `bodyHash`        `macros.symBodyHash` of the test body, taken transitively
##                   over everything the body calls
## `group`           the `group` option, else the enclosing `testGroup`, else
##                   `"@global"`
## `threadsRequired` the `threadsRequired` option, else `1`
## `xfail`           the `xfail` reason, or `null` when it is empty
## `tags`            the `tags` option, else `[]`
## `deterministic`   the `deterministic` option, else `true`
## ================= ==========================================================
##
## The last five are declared by the test author — see `test` — and mean
## nothing to `unittest` itself, which runs every test sequentially in one
## process and so has neither a scheduler to inform nor a previous run to
## compare against. It transports them for the runner that does.
##
## `kind` is the one field with no per-test source. `unittest` registers
## in-process bodies and nothing else, so `"in-process"` is not a placeholder
## standing in for something this module declines to compute: it is the whole
## truth about every row it can emit. It is in the payload because a catalog
## merged from several producers needs the discriminator.
##
## Conforming producers
## --------------------
##
## `unittest` is not the only program that can answer these flags — a project
## may put its own harness behind them — so what a consumer may assume needs
## stating. A producer conforms if:
##
## * `name`, `suite`, `test`, `file`, `line` and `column` are on every row. A
##   consumer may rely on all six.
## * `bodyHash` is present only when the producer can genuinely compute one,
##   and is OMITTED otherwise. It must never be filled with a placeholder: a
##   consumer compares hashes to decide what to re-run, an absent hash reads as
##   "no information" and re-runs, and any placeholder reads as a real digest
##   and would collide with every other row carrying it.
## * `kind`, `group`, `threadsRequired`, `xfail`, `tags` and `deterministic`
##   are optional. A consumer reads an absent field as the default above, and
##   must not read that default as a declaration: "the producer never mentions
##   this field" and "the author declared the default" are the same state, and
##   nothing may depend on telling them apart.
##
## Limitations/Bugs
## ================
## Since `check` will rewrite some expressions for supporting checkpoints
## (namely assigns expressions to variables), some type conversions are not supported.
## For example `check 4.0 == 2 + 2` won't work. But `doAssert 4.0 == 2 + 2` works.
## Make sure both sides of the operator (such as `==`, `>=` and so on) have the same type.
##

import std/private/since
import std/exitprocs

when defined(nimPreviewSlimSystem):
  import std/[assertions, syncio]

import std/[macros, strutils, streams, times, sets, sequtils, monotimes]
import std/compilesettings

when declared(stdout):
  import std/os

const useTerminal = not defined(js)

when useTerminal:
  import std/terminal

type
  TestStatus* = enum ## The status of a test when it is done.
    OK,
    FAILED,
    SKIPPED

  OutputLevel* = enum ## The output verbosity of the tests.
    PRINT_ALL,        ## Print as much as possible.
    PRINT_FAILURES,   ## Print only the failed tests.
    PRINT_NONE        ## Print nothing.

  TestResult* = object
    suiteName*: string
      ## Name of the test suite that contains this test case.
      ## Can be ``nil`` if the test case is not in a suite.
    testName*: string
      ## Name of the test case
    status*: TestStatus

  TestMetadata = object
    suiteName: string
    testName: string
    file: string
    line: int
    column: int
    bodyHash: string
    group: string
    threadsRequired: int
    xfail: string
    tags: seq[string]
    deterministic: bool

  ProtocolMode = enum
    pmDefault,
    pmList,
    pmListJson,
    pmRun,
    pmCatalog,
    pmError

  EntryOwner = enum
    ## Who owns the program's arguments, for the `suite` or `test` being
    ## expanded; see "Programs built with nim-entrypoints" in the module
    ## documentation.
    eoUnittest,    ## this module
    eoEntrypoints, ## nim-entrypoints, which answers `test/1` and hands this
                   ## module the test framework's filters
    eoWrapper      ## a wrapper of this module that reads the command line
                   ## itself (reprobuild's `ct_test_unittest_parallel`)

  TestProtocolMode = enum
    ## What a `--exec-protocol=` first argument asked a test-only program for.
    ## Kept apart from `ProtocolMode`: `parseProtocolArgs` is reached from
    ## every test body through `fail`, so anything it reads is part of every
    ## `bodyHash`, and the protocol is answered without changing those hashes.
    tpNone,    ## no protocol: the classic command line
    tpList,    ## `test/1` `--list`
    tpRun,     ## `test/1`, a run
    tpOther    ## an id another library of the program answers

  TestProtocolTest = object
    ## A test as `test/1` names it.
    name: string        ## the short name
    qualified: string
    valid: bool         ## no part is empty or holds CR, LF or NUL

  TestProtocolOutcome = object
    index: int          ## the test's place in the listing
    status: string      ## `pass`, `fail` or `skip`
    durationMs: int64
    message: string

  OutputFormatter* = ref object of RootObj

  ConsoleOutputFormatter* = ref object of OutputFormatter
    colorOutput: bool
      ## Have test results printed in color.
      ## Default is `auto` depending on `isatty(stdout)`, or override it with
      ## `-d:nimUnittestColor:auto|on|off`.
      ##
      ## Deprecated: Setting the environment variable `NIMTEST_COLOR` to `always`
      ## or `never` changes the default for the non-js target to true or false respectively.
      ## Deprecated: the environment variable `NIMTEST_NO_COLOR`, when set, changes the
      ## default to true, if `NIMTEST_COLOR` is undefined.
    outputLevel: OutputLevel
      ## Set the verbosity of test results.
      ## Default is `PRINT_ALL`, or override with:
      ## `-d:nimUnittestOutputLevel:PRINT_ALL|PRINT_FAILURES|PRINT_NONE`.
      ##
      ## Deprecated: the `NIMTEST_OUTPUT_LVL` environment variable is set for the non-js target.
    isInSuite: bool
    isInTest: bool

  JUnitOutputFormatter* = ref object of OutputFormatter
    stream: Stream
    testErrors: seq[string]
    testStartTime: float
    testStackTrace: string

var
  abortOnError* {.threadvar.}: bool ## Set to true in order to quit
                                    ## immediately on fail. Default is false,
                                    ## or override with `-d:nimUnittestAbortOnError:on|off`.
                                    ##
                                    ## Deprecated: can also override depending on whether
                                    ## `NIMTEST_ABORT_ON_ERROR` environment variable is set.

  checkpoints {.threadvar.}: seq[string]
  formatters {.threadvar.}: seq[OutputFormatter]
  testsFilters {.threadvar.}: HashSet[string]
  disabledParamFiltering {.threadvar.}: bool
  protocolInitialized {.threadvar.}: bool
  protocolExitProcAdded {.threadvar.}: bool
  protocolMode {.threadvar.}: ProtocolMode
  protocolTests {.threadvar.}: seq[TestMetadata]
  protocolRunName {.threadvar.}: string
  protocolCatalogPath {.threadvar.}: string
  protocolParseError {.threadvar.}: string
  protocolRanSelected {.threadvar.}: bool
  protocolTestStartTime {.threadvar.}: float
  protocolFailureCheckpoints {.threadvar.}: seq[string]
  protocolException {.threadvar.}: string
  protocolSkipReason {.threadvar.}: string
  protocolResultFile {.threadvar.}: string
  runningTestStatus {.threadvar.}: ptr TestStatus
    ## The status variable of the test currently executing on this thread, or
    ## `nil` when no test is running here.
    ##
    ## `fail` normally reaches the enclosing test's status through the
    ## `testStatusIMPL` symbol that `test` injects, which only resolves inside
    ## the test body itself. A `check` in a helper `proc` — the ordinary way to
    ## share assertions between cases — compiles outside that scope, so the
    ## lookup fails and the failure had nowhere to go but the process exit
    ## code. That is not a channel the per-case protocol can use: `test`
    ## rewrites the exit code from the test's own status when it finishes, so
    ## the failure was overwritten and the case reported `PASS` on both
    ## channels at once. This pointer is the scope-independent route to the
    ## same variable.
    ##
    ## Thread-local on purpose: it addresses a stack variable owned by the
    ## thread running the test, so a helper on ANOTHER thread must not reach
    ## it. There it stays `nil` and `fail` keeps the exit-code behaviour it has
    ## always had.

const
  outputLevelDefault = PRINT_ALL
  nimUnittestOutputLevel {.strdefine.} = $outputLevelDefault
  nimUnittestColor {.strdefine.} = "auto" ## auto|on|off
  nimUnittestAbortOnError {.booldefine.} = false
  nimTestResultFileEnv = "NIMTEST_RESULT_FILE"

  protocolDefaultGroup = "@global"
    ## `group` reported for a test that joins no group. Named rather than
    ## spelled inline so the emitter, the `test` macro and the documentation
    ## cannot drift apart.
  protocolDefaultThreadsRequired = 1
    ## `threadsRequired` reported for a test that declares no weight.
  protocolDefaultDeterministic = true
    ## `deterministic` reported for a test that declares nothing: a test is
    ## assumed to depend only on the code it exercises until its author says
    ## otherwise. The default has to be the safe direction for a consumer that
    ## skips unchanged tests, and `true` is that direction only because the
    ## consumer re-runs on a changed `bodyHash`; a test that reads the clock or
    ## the network has to say `deterministic = false` to be re-run regardless.
  protocolNoTags: array[0, string] = []
    ## The empty `tags` list, as an `array` so passing it costs no allocation
    ## on the path every test takes whether or not the protocol is in use.

template deprecateEnvVarHere() =
  # xxx issue a runtime warning to deprecate this envvar.
  discard

abortOnError = nimUnittestAbortOnError
when declared(stdout):
  if existsEnv("NIMTEST_ABORT_ON_ERROR"):
    deprecateEnvVarHere()
    abortOnError = true

# ---------------------------------------------------------------------------
# Keeping the protocol document off the same channel as the program's own output
# ---------------------------------------------------------------------------
#
# `--list`, `--list-json` and `--catalog -` put a machine-readable document on
# standard output, but they also RUN the module: a `suite` body executes when
# the suite is declared, long before the document is written, and anything it
# prints lands on the very same descriptor. A single `echo` in a suite body is
# therefore enough to make the document unparseable, and a `write(stdout, ...)`
# with no newline is worse than unparseable — it splices itself onto the front
# of a real payload line:
#
#     $ prog --list
#     debugging... suite::first case          # a case name, silently mangled
#
# No consumer can undo that, because nothing in the byte stream distinguishes
# the noise from the name. The only component that knows a document-bearing
# mode is active BEFORE user code runs, and that owns the descriptor, is this
# module. So it takes the descriptor: at module initialization — which precedes
# the body of every module that imports this one — the real standard output is
# saved aside and the process's own file descriptor 1 is pointed at standard
# error for the rest of the run. See `protocolClaimsStdout`.
#
# Consequences, all deliberate:
#
# * The document is written to the saved descriptor and is the ONLY thing on it,
#   byte for byte identical to what a noise-free run produced before.
# * The author's `echo` is not discarded — it is still printed, on standard
#   error, where a human debugging a test can still read it.
# * The redirection is done at the descriptor level rather than by reassigning
#   `stdout`, so it also covers C code writing to `stdout` directly and child
#   processes that inherit descriptor 1. That is the same hazard in its general
#   form: a helper process's chatter can no longer reach a consumer's parser.
# * `--catalog FILE` and `--run` are left alone; neither puts a document on
#   standard output, and `--run` is expected to show the test's own output.
#
# A stream a consumer merges by hand (`prog --list >f 2>&1`) is outside what
# this can fix, and always was.

when declared(stdout):
  when defined(windows):
    proc protocolDupFd(fd: cint): cint {.importc: "_dup", header: "<io.h>".}
    proc protocolDup2Fd(oldFd, newFd: cint): cint {.
      importc: "_dup2", header: "<io.h>".}
    proc protocolCloseFd(fd: cint): cint {.importc: "_close", header: "<io.h>".}
  else:
    proc protocolDupFd(fd: cint): cint {.importc: "dup", header: "<unistd.h>".}
    proc protocolDup2Fd(oldFd, newFd: cint): cint {.
      importc: "dup2", header: "<unistd.h>".}
    proc protocolCloseFd(fd: cint): cint {.
      importc: "close", header: "<unistd.h>".}

  var protocolStdout: File
    ## The program's real standard output, held aside for the document while
    ## descriptor 1 is pointed at standard error.
  var protocolStdoutRedirected = false
    ## Deliberately NOT a `threadvar`: the redirection is a property of the
    ## process, done once by the thread that initializes this module, and every
    ## other thread has to see it.

  proc protocolRedirectStdout() =
    ## Point descriptor 1 at standard error and keep the original for the
    ## document. A failure at any step leaves the process exactly as it was and
    ## the protocol falls back to writing on the shared descriptor, which is no
    ## worse than the behaviour this replaces.
    if protocolStdoutRedirected:
      return
    let outFd = cint(getFileHandle(stdout))
    let errFd = cint(getFileHandle(stderr))
    flushFile(stdout)
    let saved = protocolDupFd(outFd)
    if saved < 0:
      return
    if saved == errFd:
      # `dup` returns the lowest free descriptor, so getting standard error's
      # number back means standard error was closed. Redirecting into it would
      # then point the program's output at the descriptor now holding the
      # document — the very confusion being fixed, with the two streams
      # separately buffered on top. There is nowhere to move the output to, so
      # nothing moves.
      discard protocolCloseFd(saved)
      return
    var restored: File
    if not open(restored, FileHandle(saved), fmWrite):
      discard protocolCloseFd(saved)
      return
    if protocolDup2Fd(errFd, outFd) < 0:
      close(restored)
      return
    protocolStdout = restored
    protocolStdoutRedirected = true

  proc protocolEcho(line: string) =
    ## `echo`, except that once the redirection is in place it addresses the
    ## saved descriptor. Same bytes, same order, same per-line flush.
    if protocolStdoutRedirected:
      protocolStdout.write(line)
      protocolStdout.write("\n")
      flushFile(protocolStdout)
    else:
      echo line

  proc protocolFlushStdout() =
    if protocolStdoutRedirected:
      flushFile(protocolStdout)

else:
  # A backend without `stdout` has no protocol either: the argument vector is
  # unreachable there, so no mode but `pmDefault` can ever be selected. See the
  # `Backends` section of this module's documentation.
  proc protocolRedirectStdout() = discard
  proc protocolEcho(line: string) = echo line
  proc protocolFlushStdout() = discard

method suiteStarted*(formatter: OutputFormatter, suiteName: string) {.base, gcsafe.} =
  discard
method testStarted*(formatter: OutputFormatter, testName: string) {.base, gcsafe.} =
  discard
method failureOccurred*(formatter: OutputFormatter, checkpoints: seq[string],
    stackTrace: string) {.base, gcsafe.} =
  ## ``stackTrace`` is provided only if the failure occurred due to an exception.
  ## ``checkpoints`` is never ``nil``.
  discard
method testEnded*(formatter: OutputFormatter, testResult: TestResult) {.base, gcsafe.} =
  discard
method suiteEnded*(formatter: OutputFormatter) {.base, gcsafe.} =
  discard

proc addOutputFormatter*(formatter: OutputFormatter) =
  formatters.add(formatter)

proc delOutputFormatter*(formatter: OutputFormatter) =
  keepIf(formatters, proc (x: OutputFormatter): bool =
    x != formatter)

proc resetOutputFormatters* {.since: (1, 1).} =
  formatters = @[]

proc newConsoleOutputFormatter*(outputLevel: OutputLevel = outputLevelDefault,
                                colorOutput = true): ConsoleOutputFormatter =
  ConsoleOutputFormatter(
    outputLevel: outputLevel,
    colorOutput: colorOutput
  )

proc colorOutput(): bool =
  let color = nimUnittestColor
  case color
  of "auto":
    when declared(stdout): result = isatty(stdout)
    else: result = false
  of "on": result = true
  of "off": result = false
  else: raiseAssert $color

  when declared(stdout):
    if existsEnv("NIMTEST_COLOR"):
      deprecateEnvVarHere()
      let colorEnv = getEnv("NIMTEST_COLOR")
      if colorEnv == "never":
        result = false
      elif colorEnv == "always":
        result = true
    elif existsEnv("NIMTEST_NO_COLOR"):
      deprecateEnvVarHere()
      result = false

proc defaultConsoleFormatter*(): ConsoleOutputFormatter =
  var colorOutput = colorOutput()
  var outputLevel = nimUnittestOutputLevel.parseEnum[:OutputLevel]
  when declared(stdout):
    const a = "NIMTEST_OUTPUT_LVL"
    if existsEnv(a):
      # xxx issue a warning to deprecate this envvar.
      outputLevel = getEnv(a).parseEnum[:OutputLevel]
  result = newConsoleOutputFormatter(outputLevel, colorOutput)

method suiteStarted*(formatter: ConsoleOutputFormatter, suiteName: string) =
  template rawPrint() = echo("\n[Suite] ", suiteName)
  when useTerminal:
    if formatter.colorOutput:
      styledEcho styleBright, fgBlue, "\n[Suite] ", resetStyle, suiteName
    else: rawPrint()
  else: rawPrint()
  formatter.isInSuite = true

method testStarted*(formatter: ConsoleOutputFormatter, testName: string) =
  formatter.isInTest = true

method failureOccurred*(formatter: ConsoleOutputFormatter,
                        checkpoints: seq[string], stackTrace: string) =
  if stackTrace.len > 0:
    echo stackTrace
  let prefix = if formatter.isInSuite: "    " else: ""
  for msg in items(checkpoints):
    echo prefix, msg

method testEnded*(formatter: ConsoleOutputFormatter, testResult: TestResult) =
  formatter.isInTest = false

  if formatter.outputLevel != OutputLevel.PRINT_NONE and
      (formatter.outputLevel == OutputLevel.PRINT_ALL or testResult.status == TestStatus.FAILED):
    let prefix = if testResult.suiteName.len > 0: "  " else: ""
    template rawPrint() = echo(prefix, "[", $testResult.status, "] ",
        testResult.testName)
    when useTerminal:
      if formatter.colorOutput:
        var color = case testResult.status
          of TestStatus.OK: fgGreen
          of TestStatus.FAILED: fgRed
          of TestStatus.SKIPPED: fgYellow
        styledEcho styleBright, color, prefix, "[", $testResult.status, "] ",
            resetStyle, testResult.testName
      else:
        rawPrint()
    else:
      rawPrint()

method suiteEnded*(formatter: ConsoleOutputFormatter) =
  formatter.isInSuite = false

proc xmlEscape(s: string): string =
  result = newStringOfCap(s.len)
  for c in items(s):
    case c:
    of '<': result.add("&lt;")
    of '>': result.add("&gt;")
    of '&': result.add("&amp;")
    of '"': result.add("&quot;")
    of '\'': result.add("&apos;")
    else:
      if ord(c) < 32:
        result.add("&#" & $ord(c) & ';')
      else:
        result.add(c)

proc newJUnitOutputFormatter*(stream: Stream): JUnitOutputFormatter =
  ## Creates a formatter that writes report to the specified stream in
  ## JUnit format.
  ## The ``stream`` is NOT closed automatically when the test are finished,
  ## because the formatter has no way to know when all tests are finished.
  ## You should invoke formatter.close() to finalize the report.
  result = JUnitOutputFormatter(
    stream: stream,
    testErrors: @[],
    testStackTrace: "",
    testStartTime: 0.0
  )
  stream.writeLine("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
  stream.writeLine("<testsuites>")

proc close*(formatter: JUnitOutputFormatter) =
  ## Completes the report and closes the underlying stream.
  formatter.stream.writeLine("</testsuites>")
  formatter.stream.close()

method suiteStarted*(formatter: JUnitOutputFormatter, suiteName: string) =
  formatter.stream.writeLine("\t<testsuite name=\"$1\">" % xmlEscape(suiteName))

method testStarted*(formatter: JUnitOutputFormatter, testName: string) =
  formatter.testErrors.setLen(0)
  formatter.testStackTrace.setLen(0)
  formatter.testStartTime = epochTime()

method failureOccurred*(formatter: JUnitOutputFormatter,
                        checkpoints: seq[string], stackTrace: string) =
  ## ``stackTrace`` is provided only if the failure occurred due to an exception.
  ## ``checkpoints`` is never ``nil``.
  formatter.testErrors.add(checkpoints)
  if stackTrace.len > 0:
    formatter.testStackTrace = stackTrace

method testEnded*(formatter: JUnitOutputFormatter, testResult: TestResult) =
  let time = epochTime() - formatter.testStartTime
  let timeStr = time.formatFloat(ffDecimal, precision = 8)
  formatter.stream.writeLine("\t\t<testcase name=\"$#\" time=\"$#\">" % [
      xmlEscape(testResult.testName), timeStr])
  case testResult.status
  of TestStatus.OK:
    discard
  of TestStatus.SKIPPED:
    formatter.stream.writeLine("<skipped />")
  of TestStatus.FAILED:
    let failureMsg = if formatter.testStackTrace.len > 0 and
                        formatter.testErrors.len > 0:
                       xmlEscape(formatter.testErrors[^1])
                     elif formatter.testErrors.len > 0:
                       xmlEscape(formatter.testErrors[0])
                     else: "The test failed without outputting an error"

    var errs = ""
    if formatter.testErrors.len > 1:
      var startIdx = if formatter.testStackTrace.len > 0: 0 else: 1
      var endIdx = if formatter.testStackTrace.len > 0:
          formatter.testErrors.len - 2
        else: formatter.testErrors.len - 1

      for errIdx in startIdx..endIdx:
        if errs.len > 0:
          errs.add("\n")
        errs.add(xmlEscape(formatter.testErrors[errIdx]))

    if formatter.testStackTrace.len > 0:
      formatter.stream.writeLine("\t\t\t<error message=\"$#\">$#</error>" % [
          failureMsg, xmlEscape(formatter.testStackTrace)])
      if errs.len > 0:
        formatter.stream.writeLine("\t\t\t<system-err>$#</system-err>" % errs)
    else:
      formatter.stream.writeLine("\t\t\t<failure message=\"$#\">$#</failure>" %
          [failureMsg, errs])

  formatter.stream.writeLine("\t\t</testcase>")

method suiteEnded*(formatter: JUnitOutputFormatter) =
  formatter.stream.writeLine("\t</testsuite>")

proc glob(matcher, filter: string): bool =
  ## Globbing using a single `*`. Empty `filter` matches everything.
  if filter.len == 0:
    return true

  if not filter.contains('*'):
    return matcher == filter

  let beforeAndAfter = filter.split('*', maxsplit = 1)
  if beforeAndAfter.len == 1:
    # "foo*"
    return matcher.startsWith(beforeAndAfter[0])

  if matcher.len < filter.len - 1:
    return false # "12345" should not match "123*345"

  return matcher.startsWith(beforeAndAfter[0]) and matcher.endsWith(
      beforeAndAfter[1])

proc matchFilter(suiteName, testName, filter: string): bool =
  if filter == "":
    return true
  if testName == filter:
    # corner case for tests containing "::" in their name
    return true
  let suiteAndTestFilters = filter.split("::", maxsplit = 1)

  if suiteAndTestFilters.len == 1:
    # no suite specified
    let testFilter = suiteAndTestFilters[0]
    return glob(testName, testFilter)

  return glob(suiteName, suiteAndTestFilters[0]) and
         glob(testName, suiteAndTestFilters[1])

macro protocolBodyHash(bodyProc: typed): string =
  result = newStrLitNode(symBodyHash(bodyProc))

proc protocolFullName(suiteName, testName: string): string =
  if suiteName.len == 0:
    result = "::" & testName
  else:
    result = suiteName & "::" & testName

proc protocolStatus(status: TestStatus): string =
  case status
  of TestStatus.OK: "PASS"
  of TestStatus.FAILED: "FAIL"
  of TestStatus.SKIPPED: "SKIP"

proc jsonEscape(s: string): string =
  result = newStringOfCap(s.len + 2)
  for c in s:
    case c
    of '"': result.add("\\\"")
    of '\\': result.add("\\\\")
    of '\b': result.add("\\b")
    of '\f': result.add("\\f")
    of '\n': result.add("\\n")
    of '\r': result.add("\\r")
    of '\t': result.add("\\t")
    else:
      if ord(c) < 32:
        result.add("\\u00")
        result.add(toHex(ord(c), 2))
      else:
        result.add(c)

proc jsonString(s: string): string =
  "\"" & jsonEscape(s) & "\""

proc appendMetadataJson(result: var string, test: TestMetadata) =
  let name = protocolFullName(test.suiteName, test.testName)
  result.add("{\"name\":")
  result.add(jsonString(name))
  result.add(",\"suite\":")
  result.add(jsonString(test.suiteName))
  result.add(",\"test\":")
  result.add(jsonString(test.testName))
  result.add(",\"file\":")
  result.add(jsonString(test.file))
  result.add(",\"line\":")
  result.add($test.line)
  result.add(",\"column\":")
  result.add($test.column)
  # `kind` is the one field here with no per-test source. `unittest` registers
  # in-process bodies and nothing else — it has no `registerExternalTest`, no
  # `.test` file discovery and no fuzz corpus — so "in-process" is not a
  # placeholder standing in for a value this module could compute; it is the
  # complete truth about every test this producer can emit. It stays in the
  # payload because a catalog merged from several producers needs the
  # discriminator, and because `summary.byKind` is keyed on it.
  result.add(",\"kind\":\"in-process\",\"group\":")
  result.add(jsonString(test.group))
  result.add(",\"threadsRequired\":")
  result.add($test.threadsRequired)
  result.add(",\"xfail\":")
  # An empty reason is `null`, not `""`: `xfail = when defined(windows): "..."
  # else: ""` is the documented way to mark a test expected to fail on one
  # platform, and on the other platforms it must be indistinguishable from a
  # test that never mentioned `xfail` at all.
  if test.xfail.len == 0:
    result.add("null")
  else:
    result.add(jsonString(test.xfail))
  result.add(",\"tags\":[")
  for i, tag in test.tags:
    if i > 0:
      result.add(",")
    result.add(jsonString(tag))
  result.add("],\"bodyHash\":")
  result.add(jsonString(test.bodyHash))
  result.add(",\"deterministic\":")
  result.add(if test.deterministic: "true" else: "false")
  result.add("}")

proc buildListJson(): string =
  var suites = initHashSet[string]()
  result = "{\"tests\":["
  for i, test in protocolTests:
    if i > 0:
      result.add(",")
    appendMetadataJson(result, test)
    if test.suiteName.len > 0:
      suites.incl(test.suiteName)
  result.add("],\"summary\":{\"total\":")
  result.add($protocolTests.len)
  result.add(",\"suites\":")
  result.add($suites.len)
  result.add(",\"byKind\":{\"in-process\":")
  result.add($protocolTests.len)
  result.add("}}}")

proc buildCatalogJson(): string =
  result = "{\"version\":1,\"tests\":{"
  for i, test in protocolTests:
    if i > 0:
      result.add(",")
    result.add(jsonString(protocolFullName(test.suiteName, test.testName)))
    result.add(":")
    result.add(jsonString(test.bodyHash))
  result.add("}}")

proc resetProtocolTestState() =
  protocolTestStartTime = epochTime()
  protocolFailureCheckpoints = @[]
  protocolException = ""
  protocolSkipReason = ""

proc recordProtocolFailure(checkpoints: seq[string], stackTrace: string) {.gcsafe.} =
  protocolFailureCheckpoints.add(checkpoints)
  if stackTrace.len > 0:
    protocolException = stackTrace

proc writeProtocolResult(testResult: TestResult) =
  # `--run` runs exactly one test, so the one result has an owner.
  if protocolResultFile.len == 0 or protocolMode != pmRun:
    return

  let durationMs = max(0, int((epochTime() - protocolTestStartTime) * 1000))
  var content = "{\"status\":"
  content.add(jsonString(protocolStatus(testResult.status)))
  if testResult.status == TestStatus.SKIPPED and protocolSkipReason.len > 0:
    content.add(",\"skipReason\":")
    content.add(jsonString(protocolSkipReason))
  content.add(",\"duration_ms\":")
  content.add($durationMs)
  content.add(",\"checkpoints\":[")
  for i, checkpoint in protocolFailureCheckpoints:
    if i > 0:
      content.add(",")
    content.add(jsonString(checkpoint))
  content.add("],\"exception\":")
  if protocolException.len == 0:
    content.add("null")
  else:
    content.add(jsonString(protocolException))
  content.add("}")

  when declared(writeFile):
    writeFile(protocolResultFile, content)

proc writeMissingProtocolResult() =
  if protocolResultFile.len == 0:
    return
  let content = "{\"status\":\"FAIL\",\"duration_ms\":0,\"checkpoints\":[]," &
    "\"exception\":" & jsonString("test not found: " & protocolRunName) & "}"
  when declared(writeFile):
    writeFile(protocolResultFile, content)

proc finishProtocol() =
  case protocolMode
  of pmListJson:
    protocolEcho buildListJson()
  of pmCatalog:
    let catalog = buildCatalogJson()
    if protocolCatalogPath == "-":
      protocolEcho catalog
    elif protocolCatalogPath.len > 0:
      when declared(writeFile):
        writeFile(protocolCatalogPath, catalog)
    else:
      protocolEcho "unittest: --catalog requires a file path"
      when declared(setProgramResult):
        setProgramResult 1
  of pmRun:
    if not protocolRanSelected:
      writeMissingProtocolResult()
      when declared(setProgramResult):
        setProgramResult 1
  of pmError:
    if protocolParseError.len > 0:
      protocolEcho protocolParseError
    when declared(setProgramResult):
      setProgramResult 1
  else:
    discard
  protocolFlushStdout()

proc firstArgumentIsForAnother(): bool =
  ## Whether the first argument hands the command line to a protocol or to an
  ## entry selector: `--exec-protocol=<id>` (the Executable Protocol Note's
  ## invocation form), or nim-entrypoints' `--entrypoint=<name>` /
  ## `--entrypoint <name>`. The classic flags below are then not this
  ## module's to read, and standard output is not claimed for them: a
  ## `--list` after such an argument is the protocol's or the entry's.
  when declared(paramCount):
    if paramCount() >= 1:
      let first = paramStr(1)
      return first.startsWith("--exec-protocol=") or
        first.startsWith("--entrypoint=") or first == "--entrypoint"

proc protocolClaimsStdout(): bool =
  ## Whether the command line selects a mode whose document is written to
  ## standard output, decided WITHOUT touching any protocol state.
  ##
  ## This is the question `protocolRedirectStdout` has to answer at module
  ## initialization, before the importing module's body — and therefore before
  ## any `suite` body — has run. `parseProtocolArgs` cannot answer it there,
  ## for two reasons that both come down to it running too early:
  ##
  ## * `disableParamFiltering` is a runtime call the user makes from their own
  ##   module body, so a parse that ran before that body would decide the
  ##   meaning of the positional arguments before being told.
  ## * `macros.symBodyHash` reaches `parseProtocolArgs` from every test body
  ##   that uses `check`, by way of `fail` -> `ensureInitialized`. Editing it at
  ##   all would change the `bodyHash` this module reports for every such test
  ##   in every program — a full re-run for every consumer that uses the hash to
  ##   skip unchanged tests, in exchange for nothing they asked for.
  ##
  ## So the two stay separate, and this one is deliberately the smaller: it
  ## reads the argument vector and returns a `bool`. It mirrors the flag
  ## spellings and the last-flag-wins precedence of `parseProtocolArgs` below,
  ## and a new document-bearing flag has to be added in both places. Missing it
  ## here costs the new flag the protection and nothing else.
  ##
  ## After a protocol or entry-selector argument nothing is claimed
  ## (`firstArgumentIsForAnother`): the answer then goes to a file, or is
  ## nim-entrypoints' to print.
  when declared(paramCount):
    if firstArgumentIsForAnother():
      return false
    var i = 1
    while i <= paramCount():
      let arg = paramStr(i)
      if arg == "--list" or arg == "--list-json":
        result = true
      elif arg == "--run":
        # A trailing `--run` is a usage error, which prints a diagnostic rather
        # than a document; either way standard output is not claimed.
        result = false
        inc i
      elif arg.startsWith("--run="):
        result = false
      elif arg == "--catalog":
        if i == paramCount():
          result = false
        else:
          inc i
          result = paramStr(i) == "-"
      elif arg.startsWith("--catalog="):
        result = arg.substr("--catalog=".len) == "-"
      inc i

# ---------------------------------------------------------------------------
# The build's mode, decided when the program is compiled
# ---------------------------------------------------------------------------
#
# See "The `test/1` protocol" in the module documentation. Only a test-only
# build imports the vendored nim-exec-protocols modules, so every other
# program compiles exactly what it compiled before, and needs nothing from the
# distribution's `dist/` directory.

const unittestEntrypointDefine {.strdefine: "entrypoint".} = ""
  ## nim-entrypoints' `-d:entrypoint=<name>[,<name>...]`: the entries the
  ## build holds. A build whose only entry is `tests` is test-only.

proc unittestIsTestsOnly(define: string): bool {.compileTime.} =
  ## Whether the comma-separated entry list `define` names `tests` and
  ## nothing else.
  var names: seq[string] = @[]
  for part in define.split(','):
    let name = part.strip()
    if name.len > 0 and name notin names:
      names.add name
  names == @["tests"]

const unittestTestOnlyBuild = unittestIsTestsOnly(unittestEntrypointDefine) and
    not defined(testutils_test_build) and not defined(js) and
    not defined(nimscript)
  ## A test-only build that can answer `test/1`. Not under
  ## `-d:testutils_test_build`: nim-testutils' runner drives such a binary
  ## through the classic command line. Not on the JavaScript backend or in
  ## NimScript, which have no argument vector to answer on (see "Backends").

when unittestTestOnlyBuild:
  # The vendored copy (dist/nim-exec-protocols/VENDORED.md), by its path
  # relative to this file, so it is found wherever the distribution is.
  import "../../dist/nim-exec-protocols/src/exec_protocols/ids"
  import "../../dist/nim-exec-protocols/src/exec_protocols/registry"

  const unittestNoteWriter = "std/unittest"
    ## How this module names itself in the registry's messages.

  macro unittestWriteNote(at: untyped): untyped =
    ## Writes the program's Executable Protocol Note, listing `test/1`, when
    ## no library has claimed it (nim-entrypoints claims it when it is
    ## imported), and defines `unittestOwnsTestProtocol` (this module then
    ## answers the protocol) and `unittestNoteIds` (the ids the note lists).
    ## `at` places the registry's messages in this module.
    var owns = false
    var listed: seq[string] = @[]
    result = newStmtList()
    if programNoteOwner() == "":
      addProgramProtocol(testProtocol, unittestNoteWriter, at)
      listed = programProtocols()
      # `answersAtStartup`: this module answers `test/1` from its own
      # start-up code, before the program's main code runs, so a library
      # that claims the note after this (nim-entrypoints imported later)
      # stops the compile at its claim rather than becoming a second
      # answerer the program cannot see.
      result.add programNote(unittestNoteWriter, listed, at,
                             answersAtStartup = true)
      owns = true
    result.add newConstStmt(ident"unittestOwnsTestProtocol", newLit(owns))
    result.add newConstStmt(ident"unittestNoteIds", newLit(listed))

  unittestWriteNote(here)

  from std/staticos import nil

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
    ## there (the first by name; its `srcDir`), else a reprobuild
    ## `repro.nim` with a `package <name>:` line. The same rule as
    ## nim-entrypoints' `testQualifier`, so a test has one qualified name
    ## whichever of the two lists it.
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

  proc unittestQualifier(file: string): string {.compileTime.} =
    ## `<package>::<module>` for a test declared in the source file `file`
    ## (an absolute path): see "Names" under "The `test/1` protocol".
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
else:
  const
    unittestOwnsTestProtocol = false
    unittestNoteIds: seq[string] = @[]

macro protocolEntryOwner(entrypointsVisible, wrapperVisible: static bool):
    untyped =
  ## Who owns the program's arguments for the `suite` or `test` expanding
  ## here: nim-entrypoints when its `entryArgs` and `parseSelector` are
  ## visible there, reprobuild's `ct_test_unittest_parallel` when its
  ## `queueProtocolExitHook` and `entryRunWanted` are; in a test-only build
  ## also whoever claimed the program's note. The two flags are `declared`
  ## checks the dirty `suite` and `test` templates make in the user's module.
  ##
  ## In a test-only build where this module wrote the note and answers
  ## `test/1` from its start-up, another owner stops the compile: the two
  ## would both answer, and the program could end with two answers or none.
  var owner = if entrypointsVisible: "nim-entrypoints"
              elif wrapperVisible: "ct_test_unittest_parallel"
              else: ""
  when unittestTestOnlyBuild:
    let claimed = programNoteOwner()
    if owner.len == 0 and claimed.len > 0:
      owner = claimed
    if owner.len > 0 and unittestOwnsTestProtocol:
      error("std/unittest: this test-only program's tests are " &
        "answered by " & owner & ", but std/unittest was compiled before " &
        owner & " was imported, so it wrote the program's Executable " &
        "Protocol Note and answers test/1 itself; import " & owner &
        " before std/unittest (or before the first module that imports it)")
  result =
    if owner.len == 0: bindSym"eoUnittest"
    elif owner == "nim-entrypoints": bindSym"eoEntrypoints"
    else: bindSym"eoWrapper"

proc initProtocolStdout() =
  ## Claim standard output for the document before the importing module's body
  ## runs. This is the earliest moment this module gets control, and it precedes
  ## every `suite` declaration in every module that imports it.
  ##
  ## It does not precede the initialization of a module imported BEFORE
  ## `unittest`; such a module's own start-up output still reaches standard
  ## output. That window is far smaller than a suite body and closing it
  ## entirely would need help from the compiler.
  when nimvm:
    # A module used at compile time initializes inside the VM, which has no
    # argument vector and no file descriptors.
    discard
  else:
    when unittestTestOnlyBuild and not unittestOwnsTestProtocol:
      # nim-entrypoints claimed the note before this module was compiled:
      # it owns the arguments, and a `--list` is its own.
      discard
    else:
      if protocolClaimsStdout():
        protocolRedirectStdout()

initProtocolStdout()

proc parseProtocolArgs() {.gcsafe.} =
  # Whether the flags parsed here put their document on standard output is
  # decided a second time, and earlier, by `protocolClaimsStdout` above; see
  # there for why the two are not shared. Adding a document-bearing flag here
  # means adding it there too.
  if protocolInitialized:
    return
  protocolInitialized = true
  protocolMode = pmDefault

  when declared(paramCount):
    var positionalFilters: seq[string] = @[]
    var i = 1
    while i <= paramCount():
      let arg = paramStr(i)
      if arg == "--list":
        protocolMode = pmList
      elif arg == "--list-json":
        protocolMode = pmListJson
      elif arg == "--run":
        if i == paramCount():
          protocolMode = pmError
          protocolParseError = "unittest: --run requires a test name"
        else:
          inc i
          protocolMode = pmRun
          protocolRunName = paramStr(i)
      elif arg.startsWith("--run="):
        protocolMode = pmRun
        protocolRunName = arg.substr("--run=".len)
      elif arg == "--catalog":
        if i == paramCount():
          protocolMode = pmError
          protocolParseError = "unittest: --catalog requires a file path"
        else:
          inc i
          protocolMode = pmCatalog
          protocolCatalogPath = paramStr(i)
      elif arg.startsWith("--catalog="):
        protocolMode = pmCatalog
        protocolCatalogPath = arg.substr("--catalog=".len)
      elif not disabledParamFiltering:
        positionalFilters.add(arg)
      inc i

    if protocolMode == pmRun:
      testsFilters.clear()
      testsFilters.incl(protocolRunName)
      when declared(setProgramResult):
        setProgramResult 1
    elif protocolMode in {pmDefault, pmError}:
      for filter in positionalFilters:
        testsFilters.incl(filter)

    if protocolMode == pmError:
      when declared(setProgramResult):
        setProgramResult 1

  when declared(existsEnv):
    protocolResultFile = getEnv(nimTestResultFileEnv)

proc ensureProtocolExitProc() =
  ## Register the exit hook that emits the `--list-json`/`--catalog` payload
  ## once every test has registered itself.
  ##
  ## A run with NO protocol flag emits nothing at exit, so it must not register
  ## anything either. `addExitProc` is a side effect stock `unittest` never had,
  ## and on the JS backend `std/exitprocs` reaches for `window.onbeforeunload`
  ## unless `-d:nodejs` is set — which throws `ReferenceError: window is not
  ## defined` under a plain `node`, before a single test has run. Gating on the
  ## mode keeps the default path exactly as it was.
  if protocolMode == pmDefault:
    return
  if not protocolExitProcAdded:
    protocolExitProcAdded = true
    addExitProc(finishProtocol)

const protocolProjectDir* = querySetting(SingleValueSetting.projectPath)
  ## Directory of the main module being compiled, resolved once at compile time.
  ## The project is a property of the COMPILATION, so evaluating it here rather
  ## than per test instantiation is both cheaper and more obviously correct —
  ## and it keeps `querySetting` out of the `test` template's expansion site,
  ## where the user's module would have to import `std/compilesettings` itself.

func protocolRelativeFile*(absolute, projectDir: string): string =
  ## Render `absolute` relative to `projectDir` for the protocol's ``file``
  ## field, falling back to `absolute` when it lies outside the project.
  ##
  ## The field has to be BOTH resolvable and reproducible. A bare basename (what
  ## `instantiationInfo(-1, false)` yields) is neither: it discards the
  ## directory, so two same-named test files in different directories are
  ## indistinguishable and neither can be opened. An absolute path (what
  ## `instantiationInfo(-1, true)` yields, with or without `--listFullPaths`)
  ## resolves but embeds the build machine's layout, which defeats diffing two
  ## catalogs produced on different hosts.
  ##
  ## Anchoring on the project directory gives both properties without a new
  ## compiler flag or `-d:` define — deliberately, since this surface is
  ## intended for an upstream proposal and every added knob is a cost there.
  ## The comparison is a plain prefix strip rather than `os.relativePath` so
  ## this stays usable from every backend `unittest` supports; `std/os` is only
  ## imported here `when declared(stdout)`.
  ##
  ## A body OUTSIDE the project — `projectPath` is the main module's directory,
  ## so a test defined in a sibling directory qualifies — falls back to its
  ## basename rather than its absolute path. Emitting the absolute path there
  ## would buy resolvability at the cost of reproducibility, and reproducibility
  ## is the property the catalog workflow cannot do without. The basename is
  ## exactly what such a test reported before, so this is a strict improvement:
  ## paths inside the project gain their directory, and nothing regresses.
  proc basename(path: string): string =
    var start = 0
    for i in countdown(path.high, 0):
      if path[i] == '/' or path[i] == '\\':
        start = i + 1
        break
    if start >= path.len: path else: path[start .. ^1]

  if projectDir.len == 0 or absolute.len <= projectDir.len:
    return basename(absolute)
  if not absolute.startsWith(projectDir):
    return basename(absolute)
  var cut = projectDir.len
  # Tolerate a project dir recorded with or without its trailing separator.
  while cut < absolute.len and (absolute[cut] == '/' or absolute[cut] == '\\'):
    inc cut
  if cut >= absolute.len:
    return basename(absolute)
  absolute[cut .. ^1]

proc registerProtocolTest(suiteName, testName, file: string;
                          line, column: int; bodyHash: string;
                          group: string; threadsRequired: int;
                          xfail: string; tags: openArray[string];
                          deterministic: bool) =
  ## `tags` is an `openArray` rather than a `seq` because this proc is called
  ## once per test in EVERY mode, including a plain `nim c -r`, where the
  ## metadata is discarded. The `seq` is materialized only in the two modes
  ## that go on to serialize it.
  let name = protocolFullName(suiteName, testName)
  case protocolMode
  of pmList:
    protocolEcho name
  of pmListJson, pmCatalog:
    protocolTests.add TestMetadata(
      suiteName: suiteName,
      testName: testName,
      file: file,
      line: line,
      column: column,
      bodyHash: bodyHash,
      group: group,
      threadsRequired: threadsRequired,
      xfail: xfail,
      tags: @tags,
      deterministic: deterministic
    )
  else:
    discard

proc shouldRun(currentSuiteName, testName: string): bool =
  ## Check if a test should be run by matching suiteName and testName against
  ## test filters.
  if testsFilters.len == 0:
    return true

  for f in testsFilters:
    if matchFilter(currentSuiteName, testName, f):
      return true

  return false

proc shouldRunProtocolTest(currentSuiteName, testName: string): bool =
  case protocolMode
  of pmRun:
    result = protocolFullName(currentSuiteName, testName) == protocolRunName
    if result:
      protocolRanSelected = true
  of pmList, pmListJson, pmCatalog, pmError:
    result = false
  of pmDefault:
    result = shouldRun(currentSuiteName, testName)

# ---------------------------------------------------------------------------
# The `test/1` protocol, and the program's arguments under another owner
# ---------------------------------------------------------------------------
#
# See "The `test/1` protocol" in the module documentation. None of it is
# reached from a test body: it runs at start-up, from the `suite` and `test`
# expansions and from an exit procedure, so it leaves every `bodyHash` as it
# was.

const
  testProtocolId = "test/1"
    ## The protocol's id (nim-exec-protocols' `testProtocol`).
  testProtocolUsageExit = 64
    ## `EX_USAGE` (sysexits.h): arguments the protocol does not define.
  testProtocolSoftwareExit = 70
    ## `EX_SOFTWARE`: no answer could be produced.
  testProtocolRunIdEnv = "EXEC_PROTOCOL_RUN_ID"
  testProtocolSlotEnv = "EXEC_PROTOCOL_SLOT"

when unittestTestOnlyBuild:
  # The vendored copy spells them too; they must not drift apart.
  static:
    doAssert testProtocolId == testProtocol
    doAssert testProtocolUsageExit == exitUsage
    doAssert testProtocolSoftwareExit == exitSoftware

# Thread-local, as the rest of this module's state: the answer is written
# from an exit procedure, and by then the program's ordinary globals have
# been destroyed (their destructors run when the main module ends), while
# the main thread's thread-local variables are still there.
var
  testProtocolMode {.threadvar.}: TestProtocolMode
  testProtocolOut {.threadvar.}: string
    ## `--out=<path>`.
  testProtocolExact {.threadvar.}: seq[string]
    ## The `--run-exact=<test>` arguments, as given.
  testProtocolRunId {.threadvar.}: string
  testProtocolSlotGiven {.threadvar.}: bool
  testProtocolSlot {.threadvar.}: int
  testProtocolTests {.threadvar.}: seq[TestProtocolTest]
    ## Every test, in the order the tests registered: the listing.
  testProtocolOutcomes {.threadvar.}: seq[TestProtocolOutcome]
    ## The tests that ran, in the order they ended.
  testProtocolRunning {.threadvar.}: bool
  testProtocolCurrent {.threadvar.}: int
    ## While `testProtocolRunning`, the test running now (its index), so
    ## that a test that ends the process is reported as failed.
  testProtocolCurrentStart {.threadvar.}: MonoTime
  entryArgumentsTaken {.threadvar.}: bool
    ## Another owner's arguments were taken (`enterEntry`).

proc unittestRunId*(): string =
  ## The run id a runner gave a `test/1` run (`--run-id=<id>`, else
  ## `EXEC_PROTOCOL_RUN_ID`), or "" when it gave none or the program was not
  ## run through the protocol. See "The `test/1` protocol".
  testProtocolRunId

proc unittestSlot*(): int =
  ## The slot a runner gave a `test/1` run (`--slot=<n>`, else
  ## `EXEC_PROTOCOL_SLOT`), or -1 when it gave none or the program was not
  ## run through the protocol.
  if testProtocolSlotGiven: testProtocolSlot else: -1

when declared(stderr):
  when defined(windows):
    proc unittestExitNow(code: cint) {.importc: "_exit",
      header: "<stdlib.h>", noreturn.}
  else:
    proc unittestExitNow(code: cint) {.importc: "_exit",
      header: "<unistd.h>", noreturn.}

  proc testProtocolEnd(code: int) {.noreturn.} =
    ## Ends the process with `code` at once. Called from the exit procedure,
    ## which runs from the C runtime's `atexit` once the program result has
    ## been taken, so neither `setProgramResult` nor `quit` can set the code
    ## there; and at start-up, before any test ran. Standard output and
    ## standard error are flushed; exit procedures that have not run yet do
    ## not run.
    flushFile(stdout)
    flushFile(stderr)
    protocolFlushStdout()
    unittestExitNow(cint(code))

  proc testProtocolRefuse(code: int; message: string) {.noreturn.} =
    ## Names the problem on standard error and ends the process with `code`;
    ## no answer is written.
    stderr.writeLine("unittest: " & message)
    testProtocolEnd(code)

proc isTestProtocolIdForm(test: string): bool =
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

proc testProtocolNameIsValid(name, qualified: string): bool =
  ## `test/1`: no part of the qualified name is empty, and none holds a
  ## line break or a NUL.
  if name.len == 0:
    return false
  for c in qualified:
    if c in {'\r', '\n', '\0'}:
      return false
  for part in qualified.split("::"):
    if part.len == 0:
      return false
  true

proc testProtocolMatches(index: int; test: string): bool =
  ## Whether `test` (an id, a qualified name or a short name, read as
  ## `test/1` reads it) names the test at `index`.
  let t = testProtocolTests[index]
  if not t.valid:
    return false
  if isTestProtocolIdForm(test):
    return test == "#" & $(index + 1)
  if "::" in test:
    return t.qualified == test
  t.name == test

proc testProtocolTestJson(index: int): string =
  let t = testProtocolTests[index]
  "{\"name\":" & jsonString(t.name) & ",\"qualified\":" &
    jsonString(t.qualified) & ",\"id\":" & jsonString("#" & $(index + 1))

proc testProtocolListDocument(): string =
  result = "{\"schema\":\"test-list/1\",\"tests\":["
  for i in 0 ..< testProtocolTests.len:
    if i > 0:
      result.add ","
    result.add testProtocolTestJson(i)
    result.add "}"
  result.add "]}"

proc testProtocolResultDocument(): string =
  result = "{\"schema\":\"test-result/1\",\"tests\":["
  for i, o in testProtocolOutcomes:
    if i > 0:
      result.add ","
    result.add testProtocolTestJson(o.index)
    result.add ",\"status\":" & jsonString(o.status) & ",\"durationMs\":" &
      $o.durationMs
    if o.message.len > 0:
      result.add ",\"message\":" & jsonString(o.message)
    result.add "}"
  result.add "]}"

proc testProtocolResultExit(): int =
  ## The exit code the result document gives.
  for o in testProtocolOutcomes:
    if o.status == "fail":
      return 1
  0

proc testProtocolFailureMessage(extra: string): string =
  ## A failed test's `message`: its checkpoints, the exception that ended
  ## it, and `extra`, one per line.
  var lines = protocolFailureCheckpoints
  if protocolException.len > 0:
    lines.add protocolException
  if extra.len > 0:
    lines.add extra
  lines.join("\n")

when unittestOwnsTestProtocol:
  proc testProtocolWriteAnswer(document: string) =
    ## Writes the answer file once, whole: a temporary file in the same
    ## directory, renamed onto the path. A failure is named on standard
    ## error with exit code 70.
    let temporary = testProtocolOut & ".tmp-" & $getCurrentProcessId()
    try:
      writeFile(temporary, document)
      moveFile(temporary, testProtocolOut)
    except CatchableError as e:
      try:
        if fileExists(temporary):
          removeFile(temporary)
      except CatchableError:
        discard
      testProtocolRefuse(testProtocolSoftwareExit, "cannot write the " &
        "answer file " & testProtocolOut.escape & ": " & e.msg)

  proc testProtocolCheckNames(indices: openArray[int]) =
    ## Exits with 70, before anything is written, when a test among
    ## `indices` cannot be named under `test/1`.
    for i in indices:
      if not testProtocolTests[i].valid:
        testProtocolRefuse(testProtocolSoftwareExit, "the test " &
          testProtocolTests[i].qualified.escape & " cannot be named (a " &
          "part of its name is empty or holds a line break or a NUL); " &
          "rename the test")

  proc testProtocolCandidates(indices: openArray[int]): string =
    for i in indices:
      result.add "\n  " & testProtocolTests[i].qualified & " #" & $(i + 1)

  proc finishTestProtocol() =
    ## The exit procedure of a `test/1` run or listing: every test has
    ## registered (or the process is ending from inside a test), so the
    ## answer can be complete.
    if testProtocolRunning:
      # The process is ending from inside a test (`quit`, `abortOnError`):
      # the tests after it never registered, so no name can be called
      # unknown, and that test failed.
      let index = testProtocolCurrent
      testProtocolRunning = false
      testProtocolOutcomes.add TestProtocolOutcome(index: index,
        status: "fail",
        durationMs: (getMonoTime() - testProtocolCurrentStart).inMilliseconds,
        message: testProtocolFailureMessage(
          "the test ended the process before it finished"))
      var ran: seq[int] = @[]
      for o in testProtocolOutcomes:
        ran.add o.index
      testProtocolCheckNames(ran)
      testProtocolWriteAnswer(testProtocolResultDocument())
      testProtocolEnd(1)
    case testProtocolMode
    of tpList:
      var all: seq[int] = @[]
      for i in 0 ..< testProtocolTests.len:
        all.add i
      testProtocolCheckNames(all)
      testProtocolWriteAnswer(testProtocolListDocument())
      testProtocolEnd(0)
    of tpRun:
      for test in testProtocolExact:
        var found: seq[int] = @[]
        for i in 0 ..< testProtocolTests.len:
          if testProtocolMatches(i, test):
            found.add i
        if found.len == 0:
          var all: seq[int] = @[]
          for i in 0 ..< testProtocolTests.len:
            all.add i
          testProtocolRefuse(testProtocolUsageExit, "--run-exact=" & test &
            ": no test is named so (a test is named by its id, #<n>, its " &
            "qualified name or its short name, as --list writes them); " &
            "the tests are:" & testProtocolCandidates(all))
        if found.len > 1:
          testProtocolRefuse(testProtocolUsageExit, "--run-exact=" & test &
            ": names " & $found.len & " tests; select one by its " &
            "qualified name or its id:" & testProtocolCandidates(found))
      var ran: seq[int] = @[]
      for o in testProtocolOutcomes:
        ran.add o.index
      testProtocolCheckNames(ran)
      testProtocolWriteAnswer(testProtocolResultDocument())
      testProtocolEnd(testProtocolResultExit())
    of tpNone, tpOther:
      discard

  proc initTestProtocol() =
    ## Reads a `--exec-protocol=` first argument, at start-up, before any
    ## `suite` body runs: refuses what the protocol does not define, and
    ## otherwise sets up the listing or the run (see "The `test/1`
    ## protocol"). Without that argument it does nothing, and the classic
    ## command line applies.
    when nimvm:
      discard
    else:
      if paramCount() < 1:
        return
      let first = paramStr(1)
      if not first.startsWith("--exec-protocol="):
        return
      let id = first.substr("--exec-protocol=".len)
      # The classic command line is not read under the protocol form.
      protocolInitialized = true
      protocolMode = pmDefault
      protocolResultFile = ""
      if id != testProtocolId:
        if id in unittestNoteIds:
          # Another library of the program answers it.
          testProtocolMode = tpOther
          return
        testProtocolRefuse(testProtocolUsageExit, first & ": this program " &
          "answers " & unittestNoteIds.join(", ") & " (its Executable " &
          "Protocol Note)")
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
          testProtocolExact.add test
        elif arg.startsWith("--out="):
          if testProtocolOut.len > 0:
            problem = "--out is given twice"
          testProtocolOut = arg.substr("--out=".len)
          if testProtocolOut.len == 0:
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
          problem = arg.escape & " is not an argument of " & testProtocolId &
            " (it takes --out=<path>, --list, --run-exact=<test>, " &
            "--run-id=<id> and --slot=<n>)"
        if problem.len > 0:
          break
      if problem.len == 0 and testProtocolOut.len == 0:
        problem = testProtocolId & " needs --out=<path>, the answer file"
      if problem.len == 0 and list and testProtocolExact.len > 0:
        problem = "--list cannot be combined with --run-exact"
      if problem.len == 0:
        # The argument wins; the environment is read only without it.
        if runId.len == 0:
          runId = getEnv(testProtocolRunIdEnv)
        if slot.len == 0:
          slot = getEnv(testProtocolSlotEnv)
          if slot.len > 0 and not slot.isDecimalText:
            problem = testProtocolSlotEnv & "=" & slot & ": a slot is a " &
              "decimal integer from 0"
      if problem.len == 0 and slot.len > 0:
        try:
          testProtocolSlot = parseInt(slot)
          testProtocolSlotGiven = true
        except ValueError:
          problem = "the slot " & slot & " is out of range"
      if problem.len > 0:
        testProtocolRefuse(testProtocolUsageExit, problem)
      testProtocolRunId = runId
      # A program a test starts does not inherit them.
      delEnv(testProtocolRunIdEnv)
      delEnv(testProtocolSlotEnv)
      if list:
        testProtocolMode = tpList
        # No test runs, and a suite does not announce itself either.
        formatters = @[OutputFormatter()]
      else:
        testProtocolMode = tpRun
      addExitProc(finishTestProtocol)

  initTestProtocol()

proc enterEntry(owner: EntryOwner; frameworkFilters: openArray[string]) =
  ## Called by every `suite` and `test` expansion, ahead of anything else,
  ## with the owner of the program's arguments (`protocolEntryOwner`). Under
  ## nim-entrypoints this module reads no argument: the first expansion
  ## drops what a classic parse may already have taken (only a `check` at
  ## module level, ahead of the first `suite` or `test`, can have caused one)
  ## and takes `frameworkFilters`, the filters nim-entrypoints hands a test
  ## framework, as its test filters.
  if owner != eoEntrypoints or entryArgumentsTaken:
    return
  entryArgumentsTaken = true
  protocolInitialized = true
  protocolMode = pmDefault
  testsFilters.clear()
  protocolResultFile = ""
  if not disabledParamFiltering:
    for filter in frameworkFilters:
      testsFilters.incl filter

proc registerTestProtocolTest(suiteName, testName, qualifier: string;
                              owner: EntryOwner): int =
  ## Adds a test to the `test/1` listing and returns its index; -1 when no
  ## listing is being made, and for a test declared inside another test's
  ## body, which is part of that test.
  result = -1
  if testProtocolMode notin {tpList, tpRun} or owner != eoUnittest:
    return
  if runningTestStatus != nil:
    return
  var qualified = qualifier
  if suiteName.len > 0:
    qualified.add "::" & suiteName
  qualified.add "::" & testName
  testProtocolTests.add TestProtocolTest(name: testName, qualified: qualified,
    valid: testProtocolNameIsValid(testName, qualified))
  result = testProtocolTests.high

proc shouldRunTest(suiteName, testName: string; index: int;
                   owner: EntryOwner): bool =
  ## `shouldRunProtocolTest`, or under `test/1` the protocol's selection.
  case testProtocolMode
  of tpList:
    return false
  of tpRun:
    if owner == eoUnittest:
      if index < 0 or testProtocolExact.len == 0:
        return true
      for test in testProtocolExact:
        if testProtocolMatches(index, test):
          return true
      return false
  of tpNone, tpOther:
    discard
  result = shouldRunProtocolTest(suiteName, testName)

proc beginTestProtocolTest(index: int) =
  if testProtocolMode == tpRun and index >= 0:
    testProtocolRunning = true
    testProtocolCurrent = index
    testProtocolCurrentStart = getMonoTime()

proc endTestProtocolTest(index: int; status: TestStatus;
                         enclosing: ptr TestStatus) =
  ## Records a test's result for `test/1`. A test declared inside another
  ## test's body fails the enclosing test when it fails.
  if testProtocolMode != tpRun:
    return
  if index < 0:
    if status == TestStatus.FAILED and enclosing != nil:
      enclosing[] = TestStatus.FAILED
    return
  testProtocolRunning = false
  let durationMs = (getMonoTime() - testProtocolCurrentStart).inMilliseconds
  case status
  of TestStatus.OK:
    testProtocolOutcomes.add TestProtocolOutcome(index: index,
      status: "pass", durationMs: durationMs)
  of TestStatus.SKIPPED:
    testProtocolOutcomes.add TestProtocolOutcome(index: index,
      status: "skip", durationMs: durationMs, message: protocolSkipReason)
  of TestStatus.FAILED:
    testProtocolOutcomes.add TestProtocolOutcome(index: index,
      status: "fail", durationMs: durationMs,
      message: testProtocolFailureMessage(""))

proc ensureInitialized() {.gcsafe.} =
  parseProtocolArgs()

  if formatters.len == 0 and
      protocolMode notin {pmList, pmListJson, pmRun, pmCatalog, pmError}:
    formatters = @[OutputFormatter(defaultConsoleFormatter())]

# These two procs are added as workarounds for
# https://github.com/nim-lang/Nim/issues/5549
proc suiteEnded() =
  for formatter in formatters:
    formatter.suiteEnded()

proc testEnded(testResult: TestResult) =
  for formatter in formatters:
    formatter.testEnded(testResult)
  writeProtocolResult(testResult)

template suite*(name, body) {.dirty.} =
  ## Declare a test suite identified by `name` with optional ``setup``
  ## and/or ``teardown`` section.
  ##
  ## A test suite is a series of one or more related tests sharing a
  ## common fixture (``setup``, ``teardown``). The fixture is executed
  ## for EACH test.
  ##
  ##   ```nim
  ##   suite "test suite for addition":
  ##     setup:
  ##       let result = 4
  ##
  ##     test "2 + 2 = 4":
  ##       check(2+2 == result)
  ##
  ##     test "(2 + -2) != 4":
  ##       check(2 + -2 != result)
  ##
  ##     # No teardown needed
  ##   ```
  ##
  ## The suite will run the individual test cases in the order in which
  ## they were listed. With default global settings the above code prints:
  ##
  ##     [Suite] test suite for addition
  ##       [OK] 2 + 2 = 4
  ##       [OK] (2 + -2) != 4
  bind formatters, ensureInitialized, ensureProtocolExitProc, suiteEnded,
    enterEntry, protocolEntryOwner, eoEntrypoints

  block:
    template setup(setupBody: untyped) {.dirty, used.} =
      var testSetupIMPLFlag {.used.} = true
      template testSetupIMPL: untyped {.dirty.} = setupBody

    template teardown(teardownBody: untyped) {.dirty, used.} =
      var testTeardownIMPLFlag {.used.} = true
      template testTeardownIMPL: untyped {.dirty.} = teardownBody

    let testSuiteName {.used.} = name

    # Who owns the program's arguments is decided here, where the user's
    # module is in scope: this template is dirty, so `declared` sees its
    # imports. Under nim-entrypoints the tests take the filters it hands a
    # test framework, when its tests entry was selected.
    let testSuiteEntryOwnerIMPL {.used.} = protocolEntryOwner(
      declared(entryArgs) and declared(parseSelector),
      declared(queueProtocolExitHook) and declared(entryRunWanted))
    let testSuiteEntryFiltersIMPL {.used.} =
      when declared(frameworkArgs) and declared(testsSelected):
        (if testSuiteEntryOwnerIMPL == eoEntrypoints and testsSelected():
           frameworkArgs()
         else: newSeq[string]())
      else: newSeq[string]()
    enterEntry(testSuiteEntryOwnerIMPL, testSuiteEntryFiltersIMPL)
    ensureInitialized()
    ensureProtocolExitProc()
    try:
      for formatter in formatters:
        formatter.suiteStarted(name)
      body
    finally:
      suiteEnded()

proc exceptionTypeName(e: ref Exception): string {.inline.} =
  if e == nil: "<foreign exception>"
  else: $e.name

when not declared(setProgramResult):
  {.warning: "setProgramResult not available on platform, unittest will not" &
    " give failing exit code on test failure".}
  template setProgramResult(a: int) =
    discard

template testGroup*(name: string; body: untyped) {.dirty.} =
  ## Declare that every test in `body` belongs to the group `name`.
  ##
  ##   ```nim
  ##   suite "database":
  ##     testGroup "db-access":
  ##       test "insert record":
  ##         check db.insert(record)
  ##
  ##       test "delete record":
  ##         check db.delete(id)
  ##   ```
  ##
  ## A group is the unit a scheduler serializes: tests that share a port, a
  ## database or a working directory name the same group, and a runner that
  ## reads `--list-json` can then keep them off each other. `unittest` itself
  ## runs tests sequentially and so has nothing to schedule — it reports the
  ## membership and nothing more. See `test`'s `group` option to name a group
  ## for a single test, which takes precedence over an enclosing `testGroup`.
  ##
  ## The declaration is block-level because group membership is a property of a
  ## SET of tests: the interesting case is a whole suite sharing one resource,
  ## and repeating `group = "db-access"` on each test invites the typo that
  ## silently splits the set in two.
  block:
    let testGroupName {.used.} = name
    body

proc checkpoint*(msg: string) =
  ## Set a checkpoint identified by `msg`. Upon test failure all
  ## checkpoints encountered so far are printed out. Example:
  ##
  ##   ```nim
  ##   checkpoint("Checkpoint A")
  ##   check((42, "the Answer to life and everything") == (1, "a"))
  ##   checkpoint("Checkpoint B")
  ##   ```
  ##
  ## outputs "Checkpoint A" once it fails.
  checkpoints.add(msg)
  # TODO: add support for something like SCOPED_TRACE from Google Test

template fail* =
  ## Print out the checkpoints encountered so far and quit if ``abortOnError``
  ## is true. Otherwise, erase the checkpoints and indicate the test has
  ## failed (change exit code and test status). This template is useful
  ## for debugging, but is otherwise mostly used internally. Example:
  ##
  ##   ```nim
  ##   checkpoint("Checkpoint A")
  ##   complicatedProcInThread()
  ##   fail()
  ##   ```
  ##
  ## outputs "Checkpoint A" before quitting.
  bind ensureInitialized, setProgramResult, recordProtocolFailure
  when declared(testStatusIMPL):
    when typeof(testStatusIMPL) is ptr TestStatus:
      testStatusIMPL[] = TestStatus.FAILED
    else:
      testStatusIMPL = TestStatus.FAILED
  else:
    # No `testStatusIMPL` in scope: this `fail` is compiled outside a test
    # body, which is where every `check` in a helper `proc` ends up. If a test
    # is running on this thread, that is still the test that failed, and
    # `runningTestStatus` reaches its status without needing the symbol.
    #
    # The `setProgramResult` fallback is kept for the case it was actually
    # written for — a `fail` with no test running on this thread at all — and
    # is unchanged there.
    if runningTestStatus != nil:
      runningTestStatus[] = TestStatus.FAILED
    else:
      setProgramResult 1

  ensureInitialized()

    # var stackTrace: string = nil
  when declared(stackTrace):
    recordProtocolFailure(checkpoints, stackTrace)
  else:
    recordProtocolFailure(checkpoints, "")

  for formatter in formatters:
    when declared(stackTrace):
      formatter.failureOccurred(checkpoints, stackTrace)
    else:
      formatter.failureOccurred(checkpoints, "")

  if abortOnError: quit(1)

  checkpoints = @[]


template testImpl(name: untyped; xfail: string; tags: openArray[string];
                  group: string; threadsRequired: int; deterministic: bool;
                  qualifier: string; body: untyped) {.dirty.} =
  ## The body of `test`, with the declared metadata already separated out by
  ## that macro. Kept a `{.dirty.}` template rather than folded into the macro
  ## so the expansion stays readable and, more importantly, so
  ## `instantiationInfo(-1, true)` below still names the user's `test` call
  ## site: `getAst` on a template preserves the instantiation stack, and the
  ## emitted `line`/`column` are byte-identical to what the plain template
  ## reported before this macro existed.
  bind shouldRun, checkpoints, formatters, ensureInitialized, testEnded,
    exceptionTypeName, setProgramResult, protocolBodyHash, registerProtocolTest,
    resetProtocolTestState, ensureProtocolExitProc, shouldRunTest,
    protocolMode, pmRun, protocolDefaultGroup, runningTestStatus, enterEntry,
    protocolEntryOwner, eoEntrypoints, registerTestProtocolTest,
    beginTestProtocolTest, endTestProtocolTest, TestStatus, TestResult,
    checkpoint, fail, protocolProjectDir, protocolRelativeFile, testStarted

  block:
    # `getAst` leaves `entryArgs` and its peers unbound, so like `suite`'s
    # check this one resolves in the module that wrote the `test`.
    let testEntryOwnerIMPL {.used.} = protocolEntryOwner(
      declared(entryArgs) and declared(parseSelector),
      declared(queueProtocolExitHook) and declared(entryRunWanted))
    let testEntryFiltersIMPL {.used.} =
      when declared(frameworkArgs) and declared(testsSelected):
        (if testEntryOwnerIMPL == eoEntrypoints and testsSelected():
           frameworkArgs()
         else: newSeq[string]())
      else: newSeq[string]()
    enterEntry(testEntryOwnerIMPL, testEntryFiltersIMPL)
    ensureInitialized()
    ensureProtocolExitProc()

    let currentSuiteNameIMPL {.used.} =
      when declared(testSuiteName): testSuiteName else: ""
    let currentGroupIMPL {.used.} =
      # A per-test `group` wins over an enclosing `testGroup`; with neither,
      # the test is in the default group. The empty string is the "said
      # nothing" marker rather than a legal group name, so a test cannot land
      # in a nameless group by accident.
      if group.len > 0: group
      else:
        when declared(testGroupName): testGroupName
        else: protocolDefaultGroup
    # `fullPaths = true` so the directory survives; `protocolRelativeFile` then
    # anchors it on the project directory so the emitted path is reproducible
    # across hosts. See `protocolRelativeFile` for why neither the bare
    # basename nor the raw absolute path is usable on its own.
    let testLocationIMPL {.used.} = instantiationInfo(-1, true)
    proc testBodyIMPL(testStatusIMPL: ptr TestStatus) =
      when declared(testSetupIMPLFlag): testSetupIMPL()
      when declared(testTeardownIMPLFlag):
        defer: testTeardownIMPL()
      body

    let testBodyHashIMPLValue {.used.} = protocolBodyHash(testBodyIMPL)
    registerProtocolTest(
      currentSuiteNameIMPL,
      name,
      protocolRelativeFile(testLocationIMPL.filename, protocolProjectDir),
      testLocationIMPL.line,
      testLocationIMPL.column,
      testBodyHashIMPLValue,
      currentGroupIMPL,
      threadsRequired,
      xfail,
      tags,
      deterministic
    )
    let testProtocolIndexIMPL {.used.} = registerTestProtocolTest(
      currentSuiteNameIMPL, name, qualifier, testEntryOwnerIMPL)

    if shouldRunTest(currentSuiteNameIMPL, name, testProtocolIndexIMPL,
                     testEntryOwnerIMPL):
      checkpoints = @[]
      resetProtocolTestState()
      var testStatusIMPL {.inject.} = TestStatus.OK
      # Publish the status variable for the duration of the body so a `fail`
      # compiled outside this scope — every `check` in a helper `proc` — can
      # still reach it. Saved and restored rather than nilled: the value is
      # whatever was published when this test started, so a test reached from
      # inside another test's body cannot strand the outer one.
      # Keep declaration and assignment separate. The hot-code-reloading
      # transform lifts initialized locals behind a guard; on the JS backend
      # that guard can absorb the following try and leave its finally orphaned.
      var enclosingTestStatusIMPL: ptr TestStatus
      enclosingTestStatusIMPL = runningTestStatus
      runningTestStatus = addr testStatusIMPL

      for formatter in formatters:
        formatter.testStarted(name)

      beginTestProtocolTest(testProtocolIndexIMPL)
      try:
        testBodyIMPL(addr testStatusIMPL)

      except Exception:
        let e = getCurrentException()
        let eTypeDesc = "[" & exceptionTypeName(e) & "]"
        checkpoint("Unhandled exception: " & getCurrentExceptionMsg() & " " & eTypeDesc)
        var stackTrace {.inject.} = e.getStackTrace()
        fail()

      except:
        checkpoint("Unhandled exception: " & getCurrentExceptionMsg() & " [<foreign exception>]")
        fail()

      finally:
        # Unpublish before anything else in the teardown path: a `fail` from a
        # formatter or from `testEnded` belongs to no test.
        runningTestStatus = enclosingTestStatusIMPL
        if testStatusIMPL == TestStatus.FAILED:
          setProgramResult 1
        elif protocolMode == pmRun and testStatusIMPL == TestStatus.SKIPPED:
          setProgramResult 2
        elif protocolMode == pmRun:
          setProgramResult 0
        let testResult = TestResult(
          suiteName: currentSuiteNameIMPL,
          testName: name,
          status: testStatusIMPL
        )
        testEnded(testResult)
        endTestProtocolTest(testProtocolIndexIMPL, testStatusIMPL,
          enclosingTestStatusIMPL)
        checkpoints = @[]

macro test*(args: varargs[untyped]): untyped =
  ## Define a single test case identified by `name`, optionally declaring what
  ## a runner needs to know about it.
  ##
  ##   ```nim
  ##   test "roses are red":
  ##     let roses = "red"
  ##     check(roses == "red")
  ##   ```
  ##
  ## The above code outputs:
  ##
  ##     [OK] roses are red
  ##
  ## Declared properties
  ## -------------------
  ##
  ## Between the name and the body, a test may declare any of five properties.
  ## Each is optional and each reaches the outside world through the
  ## `--list-json` catalog described in this module's documentation; `unittest`
  ## itself does not act on any of them, because it runs tests sequentially in
  ## one process and so has neither a scheduler to inform nor a previous run to
  ## compare against.
  ##
  ## ================== ============================== ==========================
  ## option             meaning                        default
  ## ================== ============================== ==========================
  ## `xfail`            reason the test is expected    `""`, reported as `null`
  ##                    to fail
  ## `tags`             free-form labels a runner can  `[]`
  ##                    filter on
  ## `group`            name of a set of tests that    the enclosing
  ##                    must not run concurrently      `testGroup`, else
  ##                                                   `"@global"`
  ## `threadsRequired`  concurrency slots the test     `1`
  ##                    consumes
  ## `deterministic`    whether the outcome depends    `true`
  ##                    only on the code under test
  ## ================== ============================== ==========================
  ##
  ##   ```nim
  ##   test "known overflow", xfail = "bug #1234":
  ##     check largeComputation() == expected
  ##
  ##   test "fetches the index", tags = ["slow", "network"],
  ##       deterministic = false:
  ##     check fetch("http://example.com").code == 200
  ##
  ##   test "saturates the machine", threadsRequired = countProcessors():
  ##     check heavyComputation() == expected
  ##   ```
  ##
  ## An `xfail` reason is a string rather than a `bool` so the annotation
  ## carries WHY, and so a platform-conditional annotation has somewhere to go:
  ##
  ##   ```nim
  ##   test "win32 path handling",
  ##       xfail = (when defined(windows): "not implemented" else: ""):
  ##     check crossPlatformFeature()
  ##   ```
  ##
  ## An empty reason means the same thing as saying nothing at all.
  ##
  ## `test` is a macro rather than a template only because Nim binds a trailing
  ## block to the next unfilled parameter in order: with the options declared as
  ## defaulted parameters, `test "x": body` binds the body to the first option
  ## and `test "x", xfail = "y": body` does not compile at all. Everything the
  ## macro does is separate the options from the name and the body; the code it
  ## produces is the `testImpl` template above, which is what `test` always was.
  if args.len < 2:
    error("'test' takes a name and a body", args)

  let
    name = args[0]
    body = args[^1]
  var
    xfail = newLit("")
    tags = bindSym"protocolNoTags"
    group = newLit("")
    threadsRequired = newLit(protocolDefaultThreadsRequired)
    deterministic = newLit(protocolDefaultDeterministic)
    seen: seq[string] = @[]

  proc claim(seen: var seq[string]; option: NimNode; canonical: string) =
    ## Record that `canonical` has been given, rejecting a second mention.
    ## Keyed on the canonical spelling rather than on what the author typed,
    ## because `eqIdent` is style-insensitive: `xfail` and `xFail` select the
    ## same option and so must collide as one.
    if canonical in seen:
      error("duplicate 'test' option: " & canonical, option[0])
    seen.add canonical

  for i in 1 ..< args.len - 1:
    let option = args[i]
    if option.kind != nnkExprEqExpr:
      error("a 'test' option is written 'name = value'; expected one of " &
        "xfail, tags, group, threadsRequired, deterministic", option)
    if option[0].eqIdent("xfail"):
      claim(seen, option, "xfail"); xfail = option[1]
    elif option[0].eqIdent("tags"):
      claim(seen, option, "tags"); tags = option[1]
    elif option[0].eqIdent("group"):
      claim(seen, option, "group"); group = option[1]
    elif option[0].eqIdent("threadsRequired"):
      claim(seen, option, "threadsRequired"); threadsRequired = option[1]
    elif option[0].eqIdent("deterministic"):
      claim(seen, option, "deterministic"); deterministic = option[1]
    else:
      error("unknown 'test' option: " & repr(option[0]) & "; expected one of " &
        "xfail, tags, group, threadsRequired, deterministic", option[0])

  # The `<package>::<module>` part of the test's `test/1` qualified name,
  # taken from the file that declares it; only a test-only build names
  # tests so, and only it reads the package's files to know it.
  let qualifier =
    when unittestTestOnlyBuild: newLit(unittestQualifier(body.lineInfoObj.filename))
    else: newLit("")
  result = getAst(testImpl(name, xfail, tags, group, threadsRequired,
                           deterministic, qualifier, body))

template skip*(reason = "") =
  ## Mark the test as skipped. Should be used directly
  ## in case when it is not possible to perform test
  ## for reasons depending on outer environment,
  ## or certain application logic conditions or configurations.
  ## The test code is still executed.
  ##   ```nim
  ##   if not isGLContextCreated():
  ##     skip()
  ##   ```
  bind checkpoints, protocolSkipReason

  when typeof(testStatusIMPL) is ptr TestStatus:
    testStatusIMPL[] = TestStatus.SKIPPED
  else:
    testStatusIMPL = TestStatus.SKIPPED
  protocolSkipReason = reason
  checkpoints = @[]

macro check*(conditions: untyped): untyped =
  ## Verify if a statement or a list of statements is true.
  ## A helpful error message and set checkpoints are printed out on
  ## failure (if ``outputLevel`` is not ``PRINT_NONE``).
  runnableExamples:
    import std/strutils

    check("AKB48".toLowerAscii() == "akb48")

    let teams = {'A', 'K', 'B', '4', '8'}

    check:
      "AKB48".toLowerAscii() == "akb48"
      'C' notin teams

  let checked = callsite()[1]

  template print(name: untyped, value: typed) =
    when compiles(string($value)):
      checkpoint(name & " was " & $value)

  proc inspectArgs(exp: NimNode): tuple[assigns, check, printOuts: NimNode] =
    result = (newNimNode(nnkStmtList), copyNimTree(exp), newNimNode(nnkStmtList))

    var counter = 0

    if exp[0].kind in {nnkIdent, nnkOpenSymChoice, nnkClosedSymChoice, nnkSym} and
        $exp[0] in ["not", "in", "notin", "==", "<=",
                    ">=", "<", ">", "!=", "is", "isnot"]:

      for i in 1 ..< exp.len:
        if exp[i].kind notin nnkLiterals:
          inc counter
          let argStr = exp[i].toStrLit
          let paramAst = exp[i]
          if exp[i].kind == nnkIdent:
            result.printOuts.add getAst(print(argStr, paramAst))
          if exp[i].kind in nnkCallKinds + {nnkDotExpr, nnkBracketExpr, nnkPar} and
                  (exp[i].typeKind notin {ntyTypeDesc} or $exp[0] notin ["is", "isnot"]):
            let callVar = newIdentNode(":c" & $counter)
            # Construct AST directly instead of using getAst to preserve line info
            let asgnNode = newNimNode(nnkVarSection, exp[i])
            let identDef = newNimNode(nnkIdentDefs, exp[i])
            identDef.add callVar
            identDef.add newEmptyNode()
            identDef.add paramAst
            asgnNode.add identDef
            result.assigns.add asgnNode
            result.check[i] = callVar
            result.check[^1].setLineInfo exp.lineInfoObj
            result.printOuts.add getAst(print(argStr, callVar))
          if exp[i].kind == nnkExprEqExpr:
            # ExprEqExpr
            #   Ident "v"
            #   IntLit 2
            result.check[i] = exp[i][1]
          if exp[i].typeKind notin {ntyTypeDesc}:
            let arg = newIdentNode(":p" & $counter)
            # Construct AST directly instead of using getAst to preserve line info
            let asgnNode = newNimNode(nnkVarSection, exp[i])
            let identDef = newNimNode(nnkIdentDefs, exp[i])
            identDef.add arg
            identDef.add newEmptyNode()
            identDef.add paramAst
            asgnNode.add identDef
            result.assigns.add asgnNode
            result.printOuts.add getAst(print(argStr, arg))
            result.printOuts[^1].setLineInfo exp.lineInfoObj
            if exp[i].kind != nnkExprEqExpr:
              result.check[i] = arg
            else:
              result.check[i][1] = arg

  case checked.kind
  of nnkCallKinds:

    let (assigns, check, printOuts) = inspectArgs(checked)
    # `ipCanonical`, not the default absolute rendering: this literal is
    # planted in the caller's AST, and `sighashes.hashBodyTree` hashes string
    # literals verbatim, so an absolute path here makes `macros.symBodyHash`
    # (and therefore the runner protocol's `bodyHash`) depend on where the
    # package is checked out. Canonical rather than project-relative because
    # `projectPath` is the main module's directory: a test file compiled as its
    # own main module would render as a bare basename, so two same-named test
    # files in different directories would become indistinguishable.
    let lineinfo = newStrLitNode(checked.lineInfo(ipCanonical))
    let callLit = checked.toStrLit

    # Wrap assigns in a line pragma block to preserve stack trace location.
    # Bare `{.line.}` rather than `{.line: (file, line, col).}`: the argument
    # form plants the filename in the body AST as an ordinary string literal,
    # and `sighashes.hashBodyTree` hashes string literals verbatim, so every
    # test containing a `check` would hash differently in a different checkout.
    # The bare form takes the instantiation site from the compiler's own
    # context instead, so the stack trace this pragma exists to fix is
    # unchanged and nothing is written into the tree.
    let pragmaBlock = newNimNode(nnkPragmaBlock)
    let pragma = newNimNode(nnkPragma)
    pragma.add newIdentNode("line")
    pragmaBlock.add pragma
    pragmaBlock.add assigns

    result = quote do:
      block:
        `pragmaBlock`
        if `check`:
          discard
        else:
          checkpoint(`lineinfo` & ": Check failed: " & `callLit`)
          `printOuts`
          fail()

  of nnkStmtList:
    result = newNimNode(nnkStmtList)
    for node in checked:
      if node.kind != nnkCommentStmt:
        result.add(newCall(newIdentNode("check"), node))

  else:
    let lineinfo = newStrLitNode(checked.lineInfo(ipCanonical))
    let callLit = checked.toStrLit

    result = quote do:
      if `checked`:
        discard
      else:
        checkpoint(`lineinfo` & ": Check failed: " & `callLit`)
        fail()

template require*(conditions: untyped) =
  ## Same as `check` except any failed test causes the program to quit
  ## immediately. Any teardown statements are not executed and the failed
  ## test output is not generated.
  let savedAbortOnError = abortOnError
  block:
    abortOnError = true
    check conditions
  abortOnError = savedAbortOnError

macro expect*(exceptions: varargs[typed], body: untyped): untyped =
  ## Test if `body` raises an exception found in the passed `exceptions`.
  ## The test passes if the raised exception is part of the acceptable
  ## exceptions. Otherwise, it fails.
  runnableExamples:
    import std/[math, random, strutils]
    proc defectiveRobot() =
      randomize()
      case rand(1..4)
      of 1: raise newException(OSError, "CANNOT COMPUTE!")
      of 2: discard parseInt("Hello World!")
      of 3: raise newException(IOError, "I can't do that Dave.")
      else: assert 2 + 2 == 5

    expect IOError, OSError, ValueError, AssertionDefect:
      defectiveRobot()

  template expectException(errorTypes, lineInfoLit, body): NimNode {.dirty.} =
    try:
      body
      checkpoint(lineInfoLit & ": Expect Failed, no exception was thrown.")
      fail()
    except errorTypes:
      discard

  template expectBody(errorTypes, lineInfoLit, body): NimNode {.dirty.} =
    try:
      body
      checkpoint(lineInfoLit & ": Expect Failed, no exception was thrown.")
      fail()
    except errorTypes:
      discard
    except Exception:
      let err = getCurrentException()
      checkpoint(lineInfoLit & ": Expect Failed, " & $err.name & " was thrown.")
      fail()
  var errorTypes = newNimNode(nnkBracket)
  var hasException = false
  for exp in exceptions:
    if exp.strVal == "Exception":
      hasException = true
    errorTypes.add(exp)

  if hasException:
    result = getAst(expectException(errorTypes,
                                    errorTypes.lineInfo(ipCanonical), body))
  else:
    result = getAst(expectBody(errorTypes,
                               errorTypes.lineInfo(ipCanonical), body))

proc disableParamFiltering* =
  ## disables filtering tests with the command line params
  disabledParamFiltering = true
