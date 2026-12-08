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
## (`test/1`), or is nim-entrypoints' to print. Nothing is claimed in a
## test-only build either (see "Deferred tests"): its module code runs
## first, its suites' code runs again to list their tests, and its standard
## output carries no promise.
##
## Deferred tests
## --------------
##
## A program built with `-d:entrypoint=tests` is a *test-only* build: it
## holds the program's tests and nothing else (the define comes from
## nim-entrypoints, https://github.com/metacraft-labs/nim-entrypoints, and
## no other define is needed). The mode is decided when the program is
## compiled, never from its arguments, and only on a backend with an
## argument vector (not the JavaScript backend or NimScript). Every other
## build, `-d:entrypoint=main,tests` included, is *classic*: tests run where
## they are declared and nothing below applies.
##
## In a test-only build no test runs where it is declared. Tests run later,
## on request, each on its own:
##
## * **Module code runs once.** The module's top-level code, between the
##   suites and tests, runs once, when the module is initialised, before any
##   test, in every process of the program and whichever tests it then runs.
## * **A suite's body is a procedure that runs again for each test.** A
##   `suite` registers its body when the module is initialised, and does not
##   run it then. The body runs once in *list mode* when the tests are
##   listed, and once more for each of its tests that runs, with that test
##   selected: the suite's own code runs, and of its `test`s only the
##   selected one runs its body, with the suite's `setup` and `teardown`.
##   Inside a suite everything behaves as in a classic build: a test a loop
##   declares sees the loop's values, a test in a `block` reads the block's
##   variables, and a name computed at run time is listed and selected as
##   computed. The suite's code must declare the same tests, under the same
##   names, every time it runs; a test it no longer declares when it runs
##   again fails, saying so.
## * **Suite-level code runs once per requested test**, plus once for the
##   listing, which every process does first (it needs the names to check
##   its arguments). Code that must run once belongs at module level.
## * **A suite's variables belong to its body's procedure.** Each run of
##   the body declares them afresh and destroys them when it ends, as a
##   classic build destroys them when the suite ends, so nothing one run
##   assigns is seen by the next. A procedure in the suite that cannot
##   capture (`{.nimcall.}`, `{.cdecl.}`, a thread's procedure) cannot use
##   them: a test-only build of one that does stops with an illegal
##   capture. Declare what it uses at module level, or pass it as a
##   parameter.
## * **A test is identified** by its qualified name (see "Names") and, when
##   one run of its suite's body declares several tests with that name, by
##   their order. A suite inside a suite is part of the outer suite's body:
##   it runs with it, and its name adds a part to its tests' qualified names.
## * **List mode** runs the suites' own code, nested suites included, and no
##   test body, `setup` or `teardown`.
## * **A test outside any suite** registers its body when the module is
##   initialised, and that body runs on request, after the module's code has
##   finished; it sees the program's variables as they are then. A loop
##   around such a test, and a `block` around it at module level, stop the
##   compile with the remedy (declare it in a suite): every test the loop
##   declares would see the loop's last values, and a block's variables are
##   destroyed when the block ends. The same holds for a `suite` and a
##   `testGroup` outside any suite, which register too. Declaring the test
##   in a procedure is allowed (a call keeps its parameters for the test),
##   also when the procedure is called in a loop; a loop inside that
##   procedure is refused. The compile cannot see an `if`, `case` or `try`
##   at module level: a test outside a suite there must not read variables
##   declared inside it. None of this applies in a block of tests an owner
##   runs where they are declared (a nim-entrypoints `tests:` block): a loop
##   there runs its tests as it goes.
## * **A `test` inside another test's body** is part of that test: it is not
##   listed, it runs where it is declared when that test runs, and its
##   failure fails that test.
## * Code after a test at module level (a JUnit formatter's `close`, say)
##   has already run when the test runs. A test must not depend on another
##   test having run before it in the process.
##
## Whichever component owns the program's arguments runs the registered
## tests on demand:
##
## * nim-entrypoints, when the program imports it: its tests entry lists
##   them with its own tests and runs each selected one on its own.
## * Otherwise `std/unittest` itself, after the program's main code has
##   returned (the compiler calls it then, before the program's global
##   variables are destroyed): it answers `test/1` when the first argument is
##   `--exec-protocol=test/1`, and reads the classic command line above
##   otherwise, running the selected tests in listing order.
##
## `std/unittest` never answers from its own start-up code. An owner takes
## the tests before it reads the program's arguments, and `std/unittest`
## then answers nothing, so a program has one answerer wherever the owner is
## imported, also after the last `suite` and `test`.
##
## **The interface an owner uses.** In a test-only build this module
## exports `unittestRegisteredTests` (the tests, in listing order, each with
## its name, its innermost suite's name and its qualified name; the first
## call lists them, running each suite's body in list mode),
## `unittestTakeTests` (the call by which an owner takes them, which returns
## them), `unittestRunTest` (runs one, in a pass over its suite's body when
## it is in a suite, and returns its status, its duration and its message),
## `unittestEndTests` (after the last one an owner runs), and
## `unittestAnswer` (`std/unittest`'s own answer over the program's
## arguments). It also records, at compile time, under the `std/macrocache`
## key `std.unittest.deferred-tests/1`, that the program declares such tests
## (the entry `declared`, set where the first `suite` or `test` expands). An
## owner reads that key at the point where it answers and only then imports
## `std/unittest` and calls the interface, so a program without these tests
## compiles none of it. The owner sets the entry `taken` (`[owner, place]`)
## there: a `suite` or `test` that expands after it would never run, and
## stops the compile, naming the owner's statement. A `suite` or `test` that
## runs outside a suite after an owner took the tests (in a block of tests
## the owner runs, such as a nim-entrypoints `tests:` block) runs where it
## is declared, under the owner's control. The owner declares
## `unittestRunsWhereDeclared` (any symbol of that name) in the code of
## such a block, so a loop or a `block` there is not refused.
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
## `std/unittest` answers it as below when no other component owns the
## program's arguments (see "Deferred tests"); nim-entrypoints answers it in
## a program that imports it. In a classic build `--exec-protocol=test/1` is
## a test filter that matches no test, and no answer file is written, which
## a runner reads as no answer.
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
## Every argument is checked before any test runs, each `TEST` included:
## anything else (no `--out`, another argument, `--list` with
## `--run-exact`, a run id or slot that is not one, a `TEST` that names no
## test or several) exits with 64, runs no test and writes no answer, and so
## does another `--exec-protocol=<id>` that the note does not list. The
## argument wins over the environment variable, which is then not read; both
## variables are removed from the environment before any test runs, so a
## program a test starts does not inherit them, and a test reads the values
## with `unittestRunId` and `unittestSlot`. Standard output and standard
## error belong to the tests: nothing is redirected, and
## `NIMTEST_RESULT_FILE` is not read.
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
## `suite` and `test`, with one suite part for each enclosing suite,
## outermost first. Two tests may have the same short name, or even the
## same qualified name. `--run-exact=TEST` reads `TEST` as an id when it is
## `#` and digits, else as a qualified name when it holds `::`, else as a
## short name, and it must name exactly one test (exit 64 otherwise, naming
## each candidate's qualified name and id on standard error). A test inside
## another test's body is not listed and has no id.
##
## **Running.** The listing is the order the suites and the tests outside
## a suite registered, a suite's tests in the order its body declares them.
## A batch of `--run-exact` runs its tests in the order given, each once
## however often it is named, each in a pass of its own over its suite's
## body, and the results are listed in the order the tests ran.
##
## **Answers.** `--list` writes
## `{"schema":"test-list/1","tests":[{"name":..,"qualified":..,"id":"#1"},...]}`
## and exits with 0. A run writes, for the tests that ran,
## `{"schema":"test-result/1","tests":[{"name":..,"qualified":..,"id":..,
## "status":"pass","durationMs":3},...]}`, `status` being `pass`, `fail` or
## `skip` and `message` the failure (the checkpoints and the exception) or the
## reason for a skip, after its last test, and then ends the process itself,
## with exit code 1 when a test failed, else 0, so the code and the document
## agree; exit procedures do not run then, and none can change the code. A
## test that ends the process (`quit`, `abortOnError`) is written as `fail`,
## from an exit procedure registered when the run starts, and the exit code
## is 1. A test name with an empty part, a line break or a NUL cannot be
## listed or reported: the program exits with 70 and writes nothing. An
## answer file that cannot be written is named on standard error, with exit
## code 70.
##
## **The note.** The note is written into the program when `std/unittest` is
## compiled in a test-only build, through the copy of nim-exec-protocols
## under the distribution's `dist/nim-exec-protocols`, whose registry a
## program shares with every other library that answers protocols on its
## first argument: it is written, listing `test/1`, only when no library has
## claimed the note (nim-entrypoints claims it when it is imported). When
## nim-entrypoints is imported later, it finds the note written and, since
## it answers the same id, writes nothing more. A classic build writes no
## note.
##
## Programs built with nim-entrypoints
## -----------------------------------
##
## In a test-only build nim-entrypoints takes the registered tests (see
## "Deferred tests"). In every build, a test that runs where it is declared
## in a program with nim-entrypoints (its `entryArgs` and `parseSelector` are
## visible where `suite` and `test` expand, or it claimed the program's note)
## reads no argument and takes as filters what nim-entrypoints hands a test
## framework (`frameworkArgs()`, when the tests entry was selected), and
## nothing otherwise; `std/unittest` then writes no note, answers nothing
## and leaves standard output alone. The same holds for reprobuild's
## `ct_test_unittest_parallel` (`queueProtocolExitHook` and `entryRunWanted`
## visible), which wraps this module and reads the command line itself.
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

  TestProtocolOutcome = object
    ## A test's line in a `test-result/1` document. Kept apart from the
    ## protocol state of the classic flag protocol (`ProtocolMode`):
    ## `parseProtocolArgs` is reached from every test body through `fail`, so
    ## anything it reads is part of every `bodyHash`, and `test/1` is
    ## answered without changing those hashes.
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
# See "Deferred tests" in the module documentation. Only a test-only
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

when unittestTestOnlyBuild and not defined(nimHasMainModuleCodeReturned):
  # Without the call after the main module's code, registered tests would
  # never run when no owner takes them, and the program would end as if it
  # had none.
  {.error: "std/unittest: a test-only build (-d:entrypoint=tests) needs a " &
    "compiler that calls nimMainModuleCodeReturned after the main module's " &
    "code (the compiler of this standard library's distribution)".}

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
    ## imported), and defines `unittestNoteIds`, the ids the note lists
    ## (none when another library writes the note). `at` places the
    ## registry's messages in this module.
    var listed: seq[string] = @[]
    result = newStmtList()
    if programNoteOwner() == "":
      addProgramProtocol(testProtocol, unittestNoteWriter, at)
      listed = programProtocols()
      # An owner imported after this (nim-entrypoints) finds the note
      # written and writes nothing more, since it answers the same ids; it
      # also takes the registered tests, so `std/unittest` then answers
      # nothing (see "Deferred tests").
      result.add programNote(unittestNoteWriter, listed, at)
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
  const unittestNoteIds: seq[string] = @[]

macro protocolEntryOwner(entrypointsVisible, wrapperVisible: static bool):
    untyped =
  ## Who owns the program's arguments for the `suite` or `test` expanding
  ## here: nim-entrypoints when its `entryArgs` and `parseSelector` are
  ## visible there, reprobuild's `ct_test_unittest_parallel` when its
  ## `queueProtocolExitHook` and `entryRunWanted` are; in a test-only build
  ## also whoever claimed the program's note. The two flags are `declared`
  ## checks the dirty `suite` and `test` templates make in the user's module.
  ##
  ## In a test-only build this decides only for a test that runs where it
  ## is declared (inside another test, or after an owner took the
  ## registered tests, as in a nim-entrypoints `tests:` block); a test
  ## declared before that is registered whoever owns the arguments.
  var owner = if entrypointsVisible: "nim-entrypoints"
              elif wrapperVisible: "ct_test_unittest_parallel"
              else: ""
  when unittestTestOnlyBuild:
    let claimed = programNoteOwner()
    if owner.len == 0 and claimed.len > 0:
      owner = claimed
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
    when unittestTestOnlyBuild:
      # A test-only build reads no argument at start-up: its tests run
      # after the program's main code, through whichever component owns the
      # arguments then, so a `--list` may well be another's (nim-entrypoints'
      # tests entry prints its own listing), and nothing claims the output.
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
# Deferred tests, and the program's arguments under another owner
# ---------------------------------------------------------------------------
#
# See "Deferred tests" and "The `test/1` protocol" in the module
# documentation. None of it is reached from a test body: it runs from the
# `suite` and `test` expansions, from the procedures an owner calls and
# after the program's main code, so it leaves every `bodyHash` as it was.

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

# Thread-local, as the rest of this module's state: a `test/1` answer is
# also written from an exit procedure (a test that ends the process), and
# by then the program's ordinary globals may have been destroyed, while the
# main thread's thread-local variables are still there.
var
  testProtocolRunId {.threadvar.}: string
  testProtocolSlotGiven {.threadvar.}: bool
  testProtocolSlot {.threadvar.}: int
  entryArgumentsTaken {.threadvar.}: bool
    ## Another owner's arguments were taken (`enterEntry`).

proc unittestRunId*(): string =
  ## The run id a runner gave a `test/1` run that `std/unittest` answered
  ## itself (`--run-id=<id>`, else `EXEC_PROTOCOL_RUN_ID`), or "" when it
  ## gave none or the program was not run through the protocol. See "The
  ## `test/1` protocol".
  testProtocolRunId

proc unittestSlot*(): int =
  ## The slot a runner gave a `test/1` run that `std/unittest` answered
  ## itself (`--slot=<n>`, else `EXEC_PROTOCOL_SLOT`), or -1 when it gave
  ## none or the program was not run through the protocol.
  if testProtocolSlotGiven: testProtocolSlot else: -1

when declared(stderr):
  when defined(windows):
    proc unittestExitNow(code: cint) {.importc: "_exit",
      header: "<stdlib.h>", noreturn.}
  else:
    proc unittestExitNow(code: cint) {.importc: "_exit",
      header: "<unistd.h>", noreturn.}

  proc testProtocolEnd(code: int) {.noreturn.} =
    ## Ends the process with `code` at once, after flushing standard output
    ## and standard error: after a `test/1` answer was written (the exit
    ## code is the document's), from the exit procedure of a test that ended
    ## the process (the C runtime's `atexit` has taken the program result by
    ## then, so neither `setProgramResult` nor `quit` could set it), and for
    ## a refusal. Exit procedures that have not run yet do not run.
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

proc testProtocolFailureMessage(extra: string): string =
  ## A failed test's `message`: its checkpoints, the exception that ended
  ## it, and `extra`, one per line.
  var lines = protocolFailureCheckpoints
  if protocolException.len > 0:
    lines.add protocolException
  if extra.len > 0:
    lines.add extra
  lines.join("\n")

proc enterEntry(owner: EntryOwner; frameworkFilters: openArray[string]) =
  ## Called by every `suite` and `test` expansion that runs its tests where
  ## they are declared, ahead of anything else, with the owner of the
  ## program's arguments (`protocolEntryOwner`). Under nim-entrypoints this
  ## module reads no argument: the first expansion drops what a classic
  ## parse may already have taken (only a `check` at module level, ahead of
  ## the first `suite` or `test`, can have caused one) and takes
  ## `frameworkFilters`, the filters nim-entrypoints hands a test framework,
  ## as its test filters.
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

type
  UnittestAction = enum
    ## What a `suite` or `test` does when its expansion runs (see "Deferred
    ## tests"). Every build has the type; only a test-only build answers
    ## anything but `uaClassic`.
    uaClassic
      ## Runs where it is declared, as in a classic build: inside a running
      ## test's body, in a block of tests an owner runs, and in every build
      ## that is not test-only.
    uaRegister
      ## Registers: a `suite`'s body as a procedure, a `test` outside a
      ## suite as a callable. The module is being initialised.
    uaPass
      ## Part of a pass over a registered suite's body: a `test` is listed,
      ## or runs when it is the one selected; a nested `suite` runs its
      ## body as part of the pass.

when unittestTestOnlyBuild:
  import std/macrocache

  type
    RegisteredTest* = object
      ## A test `suite` and `test` registered in a test-only build, as an
      ## owner of the program's arguments lists it (see "Deferred tests").
      name*: string
        ## The test's own (short) name, as the program passed it to `test`.
      suiteName*: string
        ## The innermost enclosing `suite`'s name; "" outside a suite.
      qualified*: string
        ## `<package>::<module>::<suite>::<name>` (one suite part for each
        ## enclosing suite, outermost first; none outside a suite), as
        ## "Names" under "The `test/1` protocol" describes.

    RegisteredTestOutcome* = object
      ## What `unittestRunTest` reports of a test it ran.
      status*: TestStatus
      durationMs*: int64
        ## The time from the test's `setup` to the end of its `teardown`.
      message*: string
        ## For a failure, its checkpoints and the exception that ended the
        ## test, one per line; for a skip, the reason it gave; else "".

    RegisteredTestBody = proc (testStatusIMPL: ptr TestStatus) {.closure.}
      ## A test's `setup`, body and `teardown`, as `test` declares them.

    RegisteredUnit = object
      ## What registered when the program's modules were initialised, in
      ## that order: a suite's body, or a test outside a suite.
      suite: proc () {.closure.}
        ## The suite's body, which a pass runs; nil for a test outside a
        ## suite.
      test: RegisteredTest
      meta: TestMetadata
      body: RegisteredTestBody
        ## A test outside a suite: its name, its metadata and its body.

    RegisteredTestEntry = object
      ## A test of the listing.
      test: RegisteredTest
      meta: TestMetadata
        ## What the classic flag protocol lists of the test.
      unit: int
        ## The registered unit that declares it (`registeredUnits`).
      occurrence: int
        ## How many tests with the same qualified name its unit's pass met
        ## before it: with the qualified name, the test's identity in a pass.

    SuitePass = enum
      ## The pass over a registered suite's body in progress.
      spNone
      spList   ## lists the suite's tests and runs none of them
      spRun    ## runs the one test `suitePassWanted` names

  const deferredTestsKey = CacheTable"std.unittest.deferred-tests/1"
    ## The compile-time record an owner reads (see "Deferred tests"). Its
    ## entries, each set once:
    ##
    ## * `declared`: `[place]`, set where the program's first `suite` or
    ##   `test` expands: the program declares deferred tests, and an owner
    ##   imports `std/unittest` and takes them.
    ## * `taken`: `[owner, place]`, set by an owner at the point where it
    ##   takes the tests (nim-entrypoints' `main:`); a `suite` or `test`
    ##   that expands after it stops the compile.
    ##
    ## The key's name and its entries are an interface: `/1` changes when
    ## they or the procedures below change incompatibly.

  proc unittestNoteDeclaration(at: NimNode; what: string) {.compileTime.} =
    ## Records that the program declares deferred tests, and stops the
    ## compile when `what` (a `suite` or a `test`, at `at`) expands after an
    ## owner took them: the owner would never run it.
    if deferredTestsKey.hasKey("taken"):
      let taken = deferredTestsKey["taken"]
      error("std/unittest: this " & what & " is declared after " &
        taken[0].strVal & " (at " & taken[1].strVal & "), which takes the " &
        "program's registered tests, so it would never run; declare it " &
        "before that statement (import the module that declares it " &
        "before it)", at)
    if not deferredTestsKey.hasKey("declared"):
      let info = at.lineInfoObj
      deferredTestsKey["declared"] = nnkBracket.newTree(newLit(
        info.filename & "(" & $info.line & ", " & $(info.column + 1) & ")"))

  proc setLineInfoTree(n, at: NimNode) {.compileTime.} =
    n.copyLineInfo(at)
    for child in n:
      setLineInfoTree(child, at)

  proc unittestPlaceCheck(at: NimNode; what: string): NimNode {.compileTime.} =
    ## The check, at the place of `what` (a `suite`, a `test` or a
    ## `testGroup`, at `at`), that stops the compile where it would register
    ## code that runs after the scope that declares it has ended: in a loop
    ## (every registration would see the loop's last values), and in a
    ## `block` at module level (its variables are destroyed when it ends).
    ## Inside a suite, inside a test and in a block of tests an owner runs
    ## where they are declared (whose code declares
    ## `unittestRunsWhereDeclared`, as a nim-entrypoints `tests:` block
    ## does) the declaration runs where it is, and is not checked. The scope
    ## is told apart by the statements it allows: `continue` only in a
    ## loop, `break` in a loop or a `block`, `return` only in a routine
    ## (where a `block`'s variables live on in the closure that captures
    ## them).
    let loopMsg = "std/unittest: this " & what & " is declared in a loop " &
      "outside a suite. In a test-only build (-d:entrypoint=tests) it " &
      "registers code that runs after the loop has ended, so every one " &
      "the loop declares would see the loop's last values. Put the loop " &
      "inside a suite (a suite's body runs again for each test it runs, " &
      "loops included), or declare the " & what & " in a procedure that " &
      "takes the case as a parameter and call that procedure in the loop"
    let blockMsg = "std/unittest: this " & what & " is declared in a " &
      "block at module level, outside a suite. In a test-only build " &
      "(-d:entrypoint=tests) it registers code that runs after the block " &
      "has ended and its variables have been destroyed. Declare it in a " &
      "suite, at the module's top level, or in a procedure"
    result = parseStmt(
      "when not declared(testSuiteName) and not declared(testStatusIMPL) " &
      "and not declared(unittestRunsWhereDeclared):\n" &
      "  when compiles((discard; continue)):\n" &
      "    {.error: " & loopMsg.escape & ".}\n" &
      "  elif compiles((discard; break)) and " &
      "not compiles((discard; return)) and " &
      "not declaredInScope(testGroupName):\n" &
      "    {.error: " & blockMsg.escape & ".}\n")
    setLineInfoTree(result, at)

  macro unittestDeclaresSuite(at: untyped): untyped =
    unittestNoteDeclaration(at, "suite")
    result = unittestPlaceCheck(at, "suite")

  macro unittestDeclaresGroup(at: untyped): untyped =
    # Only the place: a group registers nothing of its own.
    result = unittestPlaceCheck(at, "testGroup")

  var
    registeredUnits {.threadvar.}: seq[RegisteredUnit]
      ## Every registered suite and test outside a suite, in the order they
      ## registered: declaration order, module by module, as the modules
      ## are initialised.
    registeredTestEntries {.threadvar.}: seq[RegisteredTestEntry]
      ## The listing, from the last list pass (`unittestListTests`).
    registeredListed {.threadvar.}: bool
    registeredListedUnits {.threadvar.}: int
      ## The units the listing covers.
    registeredTestsTaken {.threadvar.}: bool
      ## An owner took the tests (`unittestTakeTests`); a `suite` or `test`
      ## outside a pass runs where it is declared from then on.
    registeredTestRunning {.threadvar.}: bool
      ## `unittestRunTest` is running a registered test, so a `test` that
      ## expands now is part of it.
    registeredSuiteOpen {.threadvar.}: bool
    registeredSuiteName {.threadvar.}: string
      ## The suite the formatters were last told had started.
    suitePassMode {.threadvar.}: SuitePass
    suitePassUnit {.threadvar.}: int
      ## The unit whose suite the pass runs.
    suitePassPath {.threadvar.}: seq[string]
      ## The names of the suites the pass is in, outermost first.
    suitePassSeen {.threadvar.}: seq[tuple[qualified: string, count: int]]
      ## How many tests of each qualified name the pass has met.
    suitePassWanted {.threadvar.}: tuple[qualified: string, occurrence: int]
      ## The selected test of an `spRun` pass.
    suitePassRan {.threadvar.}: bool
      ## The selected test ran in this pass.
    suitePassOutcome {.threadvar.}: RegisteredTestOutcome

  proc unittestAction(): UnittestAction =
    ## What a `suite` or `test` whose expansion runs now does.
    if runningTestStatus != nil:
      uaClassic # inside a test's body: part of that test
    elif suitePassMode != spNone:
      uaPass
    elif registeredTestsTaken:
      uaClassic # in a block of tests the owner runs
    else:
      uaRegister

  proc unittestNestedInRegistered(): bool =
    ## Whether a `test` that runs where it is declared is inside a
    ## registered test that `unittestRunTest` is running.
    registeredTestRunning and runningTestStatus != nil

  proc unittestRegisterSuite(body: proc () {.closure.}) =
    registeredUnits.add RegisteredUnit(suite: body)

  proc unittestEnterSuite(name: string): bool =
    ## A suite's body starts. In a pass the suite's name joins the
    ## qualification of the tests it declares; returns whether it did.
    if suitePassMode == spNone:
      return false
    suitePassPath.add name
    true

  proc unittestLeaveSuite(entered: bool) =
    if entered and suitePassPath.len > 0:
      suitePassPath.setLen(suitePassPath.len - 1)

  proc unittestQualified(qualifier: string; suites: openArray[string];
                         testName: string): string =
    result = qualifier
    for suite in suites:
      result.add "::" & suite
    result.add "::" & testName

  proc unittestRegisterTest(suiteName, testName, qualifier, file: string;
                            line, column: int; bodyHash, group: string;
                            threadsRequired: int; xfail: string;
                            tags: openArray[string]; deterministic: bool;
                            body: RegisteredTestBody) =
    ## A test outside a suite registers its body.
    registeredUnits.add RegisteredUnit(
      test: RegisteredTest(name: testName, suiteName: suiteName,
        qualified: unittestQualified(qualifier,
          (if suiteName.len > 0: @[suiteName] else: @[]), testName)),
      meta: TestMetadata(suiteName: suiteName, testName: testName, file: file,
        line: line, column: column, bodyHash: bodyHash, group: group,
        threadsRequired: threadsRequired, xfail: xfail, tags: @tags,
        deterministic: deterministic),
      body: body)

  proc unittestStartPass(mode: SuitePass; unit: int) =
    suitePassMode = mode
    suitePassUnit = unit
    suitePassPath.setLen(0)
    suitePassSeen.setLen(0)
    suitePassRan = false

  proc unittestEndPass() =
    suitePassMode = spNone
    suitePassPath.setLen(0)
    suitePassSeen.setLen(0)

  proc unittestListTests() =
    ## The list pass: lists every registered test, in the order the units
    ## registered, running each registered suite's body once in list mode
    ## (its own code runs; its tests, `setup` and `teardown` do not). It
    ## runs again only when units registered after it. An exception that
    ## escapes a suite's code ends the listing and propagates, as it ends a
    ## classic run.
    if registeredListed and registeredListedUnits == registeredUnits.len:
      return
    registeredTestEntries.setLen(0)
    for u in 0 ..< registeredUnits.len:
      let unit = registeredUnits[u]
      if unit.suite.isNil:
        registeredTestEntries.add RegisteredTestEntry(test: unit.test,
          meta: unit.meta, unit: u)
      else:
        unittestStartPass(spList, u)
        try:
          unit.suite()
        finally:
          unittestEndPass()
    registeredListed = true
    registeredListedUnits = registeredUnits.len

  proc unittestRegisteredTests*(): seq[RegisteredTest] =
    ## The registered tests, in listing order (see "Deferred tests"). The
    ## first call lists them: it runs each registered suite's body once in
    ## list mode, which runs the suite's own code and none of its tests.
    ## The place of a test in this list is the index `unittestRunTest`
    ## takes.
    unittestListTests()
    for entry in registeredTestEntries:
      result.add entry.test

  proc unittestTakeTests*(owner: string): seq[RegisteredTest] =
    ## Takes the registered tests for `owner`, the component that owns the
    ## program's arguments, and returns them (`unittestRegisteredTests`,
    ## which lists them). An owner calls it before it reads the program's
    ## arguments. From then on `std/unittest` answers nothing by itself,
    ## reads no argument, and a `suite` or `test` that registers later (in
    ## a block of tests the owner runs) runs where it is declared. Taking
    ## them again returns them again.
    discard owner
    if not registeredTestsTaken:
      registeredTestsTaken = true
      # The owner reads the arguments: nothing a classic parse may already
      # have taken (a `check` at module level can cause one) applies.
      protocolInitialized = true
      protocolMode = pmDefault
      testsFilters.clear()
      protocolResultFile = ""
    unittestRegisteredTests()
else:
  # Every other build registers nothing; `suite` and `testImpl` bind these
  # names, and compile none of them.
  proc unittestNestedInRegistered(): bool = false
  template unittestRegisterTest(args: varargs[untyped]) = discard
  template unittestDeclaresGroup(at: untyped) = discard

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

when unittestTestOnlyBuild:
  template suite*(name, body) {.dirty.} =
    ## Declare a test suite identified by `name` with optional ``setup``
    ## and/or ``teardown`` section. In this test-only build the suite's
    ## body is a procedure that registers when the module is initialised,
    ## and runs once to list the suite's tests and once for each of its
    ## tests that runs, with only that test's body running (see "Deferred
    ## tests").
    bind formatters, ensureInitialized, ensureProtocolExitProc, suiteEnded,
      enterEntry, protocolEntryOwner, eoEntrypoints, unittestDeclaresSuite,
      unittestAction, uaRegister, uaPass, unittestRegisterSuite,
      unittestEnterSuite, unittestLeaveSuite

    unittestDeclaresSuite(name)
    block:
      proc testSuiteProcIMPL() =
        template setup(setupBody: untyped) {.dirty, used.} =
          var testSetupIMPLFlag {.used.} = true
          template testSetupIMPL: untyped {.dirty.} = setupBody

        template teardown(teardownBody: untyped) {.dirty, used.} =
          var testTeardownIMPLFlag {.used.} = true
          template testTeardownIMPL: untyped {.dirty.} = teardownBody

        let testSuiteName {.used.} = name
        let testSuiteEnteredIMPL = unittestEnterSuite(testSuiteName)
        try:
          body
        finally:
          unittestLeaveSuite(testSuiteEnteredIMPL)

      let testSuiteActionIMPL = unittestAction()
      if testSuiteActionIMPL == uaRegister:
        # Its tests are listed and run later, each in a pass of its own,
        # and `unittestRunTest` announces the suite then.
        unittestRegisterSuite(testSuiteProcIMPL)
      elif testSuiteActionIMPL == uaPass:
        # A suite inside a registered suite's body: part of the pass.
        testSuiteProcIMPL()
      else:
        # Inside a running test, or in a block of tests an owner runs: the
        # suite runs here and announces itself, as in any other build.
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
          testSuiteProcIMPL()
        finally:
          suiteEnded()

else:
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
  bind unittestDeclaresGroup
  # In a test-only build, the place check of `suite` and `test` (see
  # "Deferred tests"); a group's own `block` is not one it refuses.
  unittestDeclaresGroup(name)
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


when unittestTestOnlyBuild:
  proc unittestRunBody(testName, suiteName: string;
                       body: RegisteredTestBody): RegisteredTestOutcome =
    ## Runs a registered test's `setup`, body and `teardown` (`body`), with
    ## the output formatters told of it as in any other build, and returns
    ## its status, its duration and its message. A failure also sets the
    ## program's exit code to 1, as a failing test does in every build.
    checkpoints = @[]
    resetProtocolTestState()
    var testStatusIMPL = TestStatus.OK
    # As `testImpl` does: `fail` in a helper procedure reaches the status
    # through `runningTestStatus`.
    var enclosing: ptr TestStatus
    enclosing = runningTestStatus
    runningTestStatus = addr testStatusIMPL
    let wasRunning = registeredTestRunning
    registeredTestRunning = true
    for formatter in formatters:
      formatter.testStarted(testName)
    let start = getMonoTime()
    try:
      body(addr testStatusIMPL)
    except Exception:
      let e = getCurrentException()
      checkpoint("Unhandled exception: " & getCurrentExceptionMsg() & " [" &
        exceptionTypeName(e) & "]")
      var stackTrace = e.getStackTrace()
      fail()
    except:
      checkpoint("Unhandled exception: " & getCurrentExceptionMsg() &
        " [<foreign exception>]")
      fail()
    finally:
      runningTestStatus = enclosing
      registeredTestRunning = wasRunning
      result.durationMs = (getMonoTime() - start).inMilliseconds
      result.status = testStatusIMPL
      case testStatusIMPL
      of TestStatus.OK: discard
      of TestStatus.SKIPPED: result.message = protocolSkipReason
      of TestStatus.FAILED: result.message = testProtocolFailureMessage("")
      # The classic flag protocol's exit codes, as `testImpl` sets them.
      if testStatusIMPL == TestStatus.FAILED:
        setProgramResult 1
      elif protocolMode == pmRun and testStatusIMPL == TestStatus.SKIPPED:
        setProgramResult 2
      elif protocolMode == pmRun:
        setProgramResult 0
      testEnded(TestResult(suiteName: suiteName, testName: testName,
        status: testStatusIMPL))
      checkpoints = @[]

  proc unittestPassTest(testName, qualifier, file: string; line, column: int;
                        bodyHash, group: string; threadsRequired: int;
                        xfail: string; tags: openArray[string];
                        deterministic: bool; body: RegisteredTestBody) =
    ## A `test` met by a pass over a registered suite's body. Its identity
    ## is its qualified name and how many tests of that name the pass met
    ## before it. The list pass lists it; a run pass runs its body only
    ## when it is the selected test, and passes over it otherwise.
    let suiteName = if suitePassPath.len > 0: suitePassPath[^1] else: ""
    let qualified = unittestQualified(qualifier, suitePassPath, testName)
    var occurrence = 0
    var counted = false
    for seen in suitePassSeen.mitems:
      if seen.qualified == qualified:
        occurrence = seen.count
        inc seen.count
        counted = true
        break
    if not counted:
      suitePassSeen.add (qualified, 1)
    case suitePassMode
    of spList:
      registeredTestEntries.add RegisteredTestEntry(
        test: RegisteredTest(name: testName, suiteName: suiteName,
          qualified: qualified),
        meta: TestMetadata(suiteName: suiteName, testName: testName,
          file: file, line: line, column: column, bodyHash: bodyHash,
          group: group, threadsRequired: threadsRequired, xfail: xfail,
          tags: @tags, deterministic: deterministic),
        unit: suitePassUnit, occurrence: occurrence)
    of spRun:
      if not suitePassRan and qualified == suitePassWanted.qualified and
          occurrence == suitePassWanted.occurrence:
        suitePassRan = true
        suitePassOutcome = unittestRunBody(testName, suiteName, body)
    of spNone:
      discard
else:
  template unittestPassTest(args: varargs[untyped]) = discard
  proc unittestAction(): UnittestAction = uaClassic

template testImpl(name: untyped; xfail: string; tags: openArray[string];
                  group: string; threadsRequired: int; deterministic: bool;
                  qualifier: string; deferred: bool; body: untyped) {.dirty.} =
  ## The body of `test`, with the declared metadata already separated out by
  ## that macro. Kept a `{.dirty.}` template rather than folded into the macro
  ## so the expansion stays readable and, more importantly, so
  ## `instantiationInfo(-1, true)` below still names the user's `test` call
  ## site: `getAst` on a template preserves the instantiation stack, and the
  ## emitted `line`/`column` are byte-identical to what the plain template
  ## reported before this macro existed.
  ##
  ## `deferred` is true in a test-only build: the test then registers
  ## outside a suite, is listed or runs when selected in a pass over a
  ## registered suite's body (see "Deferred tests"), and runs where it is
  ## declared inside a running test or after an owner took the registered
  ## tests, as in every other build.
  bind shouldRun, checkpoints, formatters, ensureInitialized, testEnded,
    exceptionTypeName, setProgramResult, protocolBodyHash, registerProtocolTest,
    resetProtocolTestState, ensureProtocolExitProc, shouldRunProtocolTest,
    protocolMode, pmRun, protocolDefaultGroup, runningTestStatus, enterEntry,
    protocolEntryOwner, eoEntrypoints, TestStatus, TestResult,
    checkpoint, fail, protocolProjectDir, protocolRelativeFile, testStarted,
    unittestAction, uaClassic, uaRegister, uaPass, unittestNestedInRegistered,
    unittestRegisterTest, unittestPassTest

  block:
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
    let testActionIMPL {.used.} =
      when deferred: unittestAction() else: uaClassic
    if testActionIMPL == uaRegister:
      when deferred:
        unittestRegisterTest(currentSuiteNameIMPL, name, qualifier,
          protocolRelativeFile(testLocationIMPL.filename, protocolProjectDir),
          testLocationIMPL.line, testLocationIMPL.column,
          testBodyHashIMPLValue, currentGroupIMPL, threadsRequired, xfail,
          tags, deterministic, testBodyIMPL)
    elif testActionIMPL == uaPass:
      when deferred:
        unittestPassTest(name, qualifier,
          protocolRelativeFile(testLocationIMPL.filename, protocolProjectDir),
          testLocationIMPL.line, testLocationIMPL.column,
          testBodyHashIMPLValue, currentGroupIMPL, threadsRequired, xfail,
          tags, deterministic, testBodyIMPL)
    else:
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
      # Inside a registered test that is running (a test-only build), a
      # test is part of the enclosing one: it runs whatever the filters say,
      # and its failure fails the enclosing test.
      let testNestedIMPL {.used.} =
        when deferred: unittestNestedInRegistered() else: false

      if testNestedIMPL or shouldRunProtocolTest(currentSuiteNameIMPL, name):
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
            if testNestedIMPL and enclosingTestStatusIMPL != nil:
              enclosingTestStatusIMPL[] = TestStatus.FAILED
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
  result = newStmtList()
  when unittestTestOnlyBuild:
    # The program declares deferred tests, for an owner to take; and none
    # may be declared after an owner took them, nor in a loop or a
    # module-level block outside a suite.
    unittestNoteDeclaration(name, "test")
    result.add unittestPlaceCheck(name, "test")
  result.add getAst(testImpl(name, xfail, tags, group, threadsRequired,
                             deterministic, qualifier,
                             newLit(unittestTestOnlyBuild), body))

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

# ---------------------------------------------------------------------------
# Running the registered tests of a test-only build
# ---------------------------------------------------------------------------
#
# See "Deferred tests" in the module documentation: the procedures an owner
# of the program's arguments calls, `std/unittest`'s own answer, and the
# point after the program's main code where `std/unittest` answers when no
# owner took the tests.

when unittestTestOnlyBuild:
  proc unittestRunTest*(index: int): RegisteredTestOutcome =
    ## Runs the registered test at `index` (its place in
    ## `unittestRegisteredTests`), with the output formatters told of it as
    ## in any other build, and returns its status, its duration and its
    ## message. A test in a suite runs in a pass of its own over the
    ## suite's body: the suite's code runs, and of its tests only this one
    ## runs, with its `setup` and `teardown`. A test outside a suite runs
    ## its `setup`, body and `teardown`. A failure also sets the program's
    ## exit code to 1, as a failing test does in every build. A test
    ## declared inside the test's body runs as part of it, and its failure
    ## fails the test. A test that ends the process (`quit`,
    ## `abortOnError`) does not return here: its owner's exit procedure
    ## reports it. The suite of the test is announced to the formatters when
    ## it differs from the previous test's; `unittestEndTests` ends the last.
    unittestListTests()
    let entry = registeredTestEntries[index]
    ensureInitialized()
    if registeredSuiteOpen and registeredSuiteName != entry.test.suiteName:
      registeredSuiteOpen = false
      suiteEnded()
    if not registeredSuiteOpen and entry.test.suiteName.len > 0:
      registeredSuiteOpen = true
      registeredSuiteName = entry.test.suiteName
      for formatter in formatters:
        formatter.suiteStarted(entry.test.suiteName)
    let unit = registeredUnits[entry.unit]
    if unit.suite.isNil:
      return unittestRunBody(entry.test.name, entry.test.suiteName, unit.body)
    unittestStartPass(spRun, entry.unit)
    suitePassWanted = (entry.test.qualified, entry.occurrence)
    var raised = ""
    try:
      unit.suite()
    except Exception:
      raised = "Unhandled exception in the suite's code: " &
        getCurrentExceptionMsg() & " [" &
        exceptionTypeName(getCurrentException()) & "]"
    except:
      raised = "Unhandled exception in the suite's code: " &
        getCurrentExceptionMsg() & " [<foreign exception>]"
    finally:
      unittestEndPass()
    if suitePassRan:
      result = suitePassOutcome
      if raised.len > 0:
        # The test ran, and the suite's code after it failed: so did the
        # test's run.
        result.status = TestStatus.FAILED
        result.message.add (if result.message.len > 0: "\n" else: "") &
          raised
        setProgramResult 1
        for formatter in formatters:
          formatter.failureOccurred(@[raised], "")
    else:
      # The suite's code ended before it declared the test, or declared it
      # under another name: the test failed, and says why.
      let why =
        if raised.len > 0: raised
        else: "the test was not declared when its suite's code ran again " &
          "(its name, or the code that declares it, changed since the " &
          "tests were listed)"
      result = unittestRunBody(entry.test.name, entry.test.suiteName,
        proc (testStatusIMPL: ptr TestStatus) =
          checkpoint(why)
          fail())

  proc unittestEndTests*() =
    ## Tells the output formatters that the suite of the last test
    ## `unittestRunTest` ran has ended. An owner calls it after the last
    ## test it runs; `std/unittest`'s own answer does.
    if registeredSuiteOpen:
      registeredSuiteOpen = false
      suiteEnded()

  # `test/1`, answered by `std/unittest` itself.

  var
    testProtocolOut {.threadvar.}: string
      ## `--out=<path>`.
    testProtocolOutcomes {.threadvar.}: seq[TestProtocolOutcome]
      ## The tests that ran, in the order they ran.
    testProtocolRunning {.threadvar.}: bool
    testProtocolCurrent {.threadvar.}: int
      ## While `testProtocolRunning`, the test running now (its index), so
      ## that a test that ends the process is reported as failed.
    testProtocolCurrentStart {.threadvar.}: MonoTime

  proc testProtocolTestJson(index: int): string =
    let t = registeredTestEntries[index].test
    "{\"name\":" & jsonString(t.name) & ",\"qualified\":" &
      jsonString(t.qualified) & ",\"id\":" & jsonString("#" & $(index + 1))

  proc testProtocolListDocument(): string =
    result = "{\"schema\":\"test-list/1\",\"tests\":["
    for i in 0 ..< registeredTestEntries.len:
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

  proc testProtocolMatches(index: int; test: string): bool =
    ## Whether `test` (an id, a qualified name or a short name, read as
    ## `test/1` reads it) names the registered test at `index`.
    let t = registeredTestEntries[index].test
    if not testProtocolNameIsValid(t.name, t.qualified):
      return false
    if isTestProtocolIdForm(test):
      return test == "#" & $(index + 1)
    if "::" in test:
      return t.qualified == test
    t.name == test

  proc testProtocolCandidates(indices: openArray[int]): string =
    for i in indices:
      result.add "\n  " & registeredTestEntries[i].test.qualified & " #" &
        $(i + 1)

  proc testProtocolCheckNames(indices: openArray[int]) =
    ## Exits with 70, before anything is written or run, when a test among
    ## `indices` cannot be named under `test/1`.
    for i in indices:
      let t = registeredTestEntries[i].test
      if not testProtocolNameIsValid(t.name, t.qualified):
        testProtocolRefuse(testProtocolSoftwareExit, "the test " &
          t.qualified.escape & " cannot be named (a part of its name is " &
          "empty or holds a line break or a NUL); rename the test")

  proc testProtocolEndedEarly() =
    ## The exit procedure of a `test/1` run: when a test ends the process
    ## (`quit`, `abortOnError`) and exit procedures run, that test failed,
    ## and the answer names it so, with exit code 1.
    if not testProtocolRunning:
      return
    testProtocolRunning = false
    testProtocolOutcomes.add TestProtocolOutcome(index: testProtocolCurrent,
      status: "fail",
      durationMs: (getMonoTime() - testProtocolCurrentStart).inMilliseconds,
      message: testProtocolFailureMessage(
        "the test ended the process before it finished"))
    testProtocolWriteAnswer(testProtocolResultDocument())
    testProtocolEnd(1)

  proc testProtocolAnswer(args: openArray[string]) {.noreturn.} =
    ## Answers `test/1` with `args`, the protocol's arguments (those after
    ## `--exec-protocol=test/1`). Every argument, each `--run-exact` name
    ## included, and the run id and slot are checked before any test runs,
    ## so a refusal runs no test and writes no answer.
    var list = false
    var exact: seq[string] = @[]
    var runId, slot = ""
    var problem = ""
    for arg in args:
      if arg == "--list":
        list = true
      elif arg.startsWith("--run-exact="):
        let test = arg.substr("--run-exact=".len)
        if test.len == 0:
          problem = "--run-exact= needs a test: --run-exact=<test>"
        exact.add test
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
    if problem.len == 0 and list and exact.len > 0:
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

    # Every test has registered: the program's main code has returned, or
    # the owner that calls this took the tests. List them (the suites'
    # code runs, none of their tests), then resolve the selection, in the
    # order given, each test once, before any test runs.
    unittestListTests()
    var all: seq[int] = @[]
    for i in 0 ..< registeredTestEntries.len:
      all.add i
    var selection: seq[int] = @[]
    for test in exact:
      var found: seq[int] = @[]
      for i in all:
        if testProtocolMatches(i, test):
          found.add i
      if found.len == 0:
        testProtocolRefuse(testProtocolUsageExit, "--run-exact=" & test &
          ": no test is named so (a test is named by its id, #<n>, its " &
          "qualified name or its short name, as --list writes them); " &
          "the tests are:" & testProtocolCandidates(all))
      if found.len > 1:
        testProtocolRefuse(testProtocolUsageExit, "--run-exact=" & test &
          ": names " & $found.len & " tests; select one by its " &
          "qualified name or its id:" & testProtocolCandidates(found))
      if found[0] notin selection:
        selection.add found[0]
    if exact.len == 0 and not list:
      selection = all
    testProtocolCheckNames(if list: all else: selection)

    testProtocolRunId = runId
    # A program a test starts does not inherit them.
    delEnv(testProtocolRunIdEnv)
    delEnv(testProtocolSlotEnv)
    if list:
      testProtocolWriteAnswer(testProtocolListDocument())
      testProtocolEnd(0)
    addExitProc(testProtocolEndedEarly)
    for index in selection:
      testProtocolCurrent = index
      testProtocolCurrentStart = getMonoTime()
      testProtocolRunning = true
      let outcome = unittestRunTest(index)
      testProtocolRunning = false
      testProtocolOutcomes.add TestProtocolOutcome(index: index,
        status: (case outcome.status
                 of TestStatus.OK: "pass"
                 of TestStatus.SKIPPED: "skip"
                 of TestStatus.FAILED: "fail"),
        durationMs: outcome.durationMs, message: outcome.message)
    unittestEndTests()
    testProtocolWriteAnswer(testProtocolResultDocument())
    testProtocolEnd(testProtocolResultExit())

  # The classic command line, answered by `std/unittest` itself.

  proc classicParseArgs(args: openArray[string]) =
    ## `parseProtocolArgs` over `args` rather than over the process's
    ## arguments, for the classic command line a test-only build reads
    ## after its main code. It mirrors `parseProtocolArgs`'s flag spellings
    ## and precedence and is kept apart from it, which every test body
    ## reaches through `fail` (see `TestProtocolOutcome`): a flag added
    ## there has to be added here too.
    protocolInitialized = true
    protocolMode = pmDefault
    var positionalFilters: seq[string] = @[]
    var i = 0
    while i < args.len:
      let arg = args[i]
      if arg == "--list":
        protocolMode = pmList
      elif arg == "--list-json":
        protocolMode = pmListJson
      elif arg == "--run":
        if i == args.high:
          protocolMode = pmError
          protocolParseError = "unittest: --run requires a test name"
        else:
          inc i
          protocolMode = pmRun
          protocolRunName = args[i]
      elif arg.startsWith("--run="):
        protocolMode = pmRun
        protocolRunName = arg.substr("--run=".len)
      elif arg == "--catalog":
        if i == args.high:
          protocolMode = pmError
          protocolParseError = "unittest: --catalog requires a file path"
        else:
          inc i
          protocolMode = pmCatalog
          protocolCatalogPath = args[i]
      elif arg.startsWith("--catalog="):
        protocolMode = pmCatalog
        protocolCatalogPath = arg.substr("--catalog=".len)
      elif not disabledParamFiltering:
        positionalFilters.add(arg)
      inc i
    testsFilters.clear()
    if protocolMode == pmRun:
      testsFilters.incl(protocolRunName)
      setProgramResult 1
    elif protocolMode in {pmDefault, pmError}:
      for filter in positionalFilters:
        testsFilters.incl(filter)
    if protocolMode == pmError:
      setProgramResult 1
    protocolResultFile = getEnv(nimTestResultFileEnv)

  proc classicAnswer(args: openArray[string]): int =
    ## The classic command line over the registered tests: they are listed
    ## (`--list`, `--list-json`, `--catalog`) or run (filters, `--run`) in
    ## the order they registered. Returns the program's exit code, which it
    ## also sets.
    classicParseArgs(args)
    # Answered here, at its end, rather than from an exit procedure; a
    # test run here that declares a nested test must not register one.
    protocolExitProcAdded = true
    ensureInitialized()
    unittestListTests()
    for i, entry in registeredTestEntries:
      let m = entry.meta
      registerProtocolTest(m.suiteName, m.testName, m.file, m.line, m.column,
        m.bodyHash, m.group, m.threadsRequired, m.xfail, m.tags,
        m.deterministic)
      if shouldRunProtocolTest(m.suiteName, m.testName):
        discard unittestRunTest(i)
    unittestEndTests()
    finishProtocol()
    result = getProgramResult()

  proc unittestAnswer*(args: openArray[string]): int =
    ## `std/unittest`'s own answer over `args`, the program's arguments:
    ##
    ## * `--exec-protocol=test/1` first: answers `test/1` over the arguments
    ##   after it, and ends the process itself with the exit code the answer
    ##   gives (see "The `test/1` protocol"); it does not return.
    ## * another `--exec-protocol=<id>` first: when the program's
    ##   Executable Protocol Note, written by `std/unittest`, lists the id,
    ##   another library of the program answers it, and this returns 0
    ##   having run nothing; otherwise it exits with 64.
    ## * anything else: the classic command line (filters, `--list`,
    ##   `--list-json`, `--run`, `--catalog`) over the registered tests;
    ##   returns the program's exit code.
    ##
    ## An owner that hands `std/unittest` the program's arguments takes the
    ## tests first (`unittestTakeTests`) and then calls this.
    if args.len > 0 and args[0].startsWith("--exec-protocol="):
      let id = args[0].substr("--exec-protocol=".len)
      if id == testProtocolId:
        testProtocolAnswer(args.toOpenArray(1, args.high))
      if id in unittestNoteIds:
        return 0
      testProtocolRefuse(testProtocolUsageExit, args[0] & ": this " &
        "program answers " & (if unittestNoteIds.len > 0:
          unittestNoteIds.join(", ") else: testProtocolId) &
        " (its Executable Protocol Note)")
    classicAnswer(args)

  proc nimMainModuleCodeReturned() {.compilerproc.} =
    ## Called by the compiled program when its main module's own code has
    ## returned, before the program's global variables are destroyed (the
    ## compiler calls a procedure of this name when the program defines
    ## one). When no owner of the program's arguments took the registered
    ## tests, `std/unittest` takes them and answers the program's arguments
    ## itself (`unittestAnswer`). Not an exit procedure: those run after the
    ## global variables are destroyed, and the tests read them.
    if registeredTestsTaken:
      return
    discard unittestTakeTests("std/unittest")
    discard unittestAnswer(commandLineParams())
