## Fixture for `tunittest_exec_protocol`: a test program driven through the
## classic command line and through `test/1`. It is compiled and run by that
## test rather than by testament, because it carries a failing test on
## purpose.
##
## Every test body prints a marker on standard output (`marker: `), and so
## does the module's code between the tests (`init: `), so a run shows which
## bodies ran, in what order, and where the module's own code ran: in a
## test-only build all of it once, before any test, and in a classic build
## where it is written. The suite `math`'s own code prints `suite: math`
## (in a test-only build it runs for the listing and for each of its tests
## that runs), and writes to standard output on its own account, which
## under `test/1` must stay there (nothing is redirected). Two tests
## share the short name `add`, and two share a whole qualified name
## (`twin`): both compile, and are listed with their own ids.

import std/[envvars, syncio, unittest]

echo "init: top"

# Read by the test `main returned` (`-d:fixtureMainReturned`): a test-only
# build runs its tests after this module's code has returned, and before its
# global variables are destroyed, so the test sees both as they are at the
# end (an exit procedure would run after `greeting` was destroyed).
var mainCodeReturned = false
let greeting = "hel" & "lo"

when defined(fixtureAbort):
  # A failing test ends the process from inside its body.
  abortOnError = true

test "outside":
  echo "marker: outside"
  check true

suite "math":
  echo "suite body noise"
  echo "suite: math"
  # A suite's variable, read by its tests.
  let factors = @[2, 3]

  test "add":
    echo "marker: math::add"
    check 1 + 1 == 2

  test "mul":
    echo "marker: math::mul"
    check factors[0] * factors[1] == 7

  test "skipped":
    echo "marker: math::skipped"
    skip("not here")

  test "star*":
    echo "marker: math::star*"
    check true

suite "other":
  test "add":
    echo "marker: other::add"
    check true

  test "twin":
    echo "marker: other::twin 1"
    check true

  test "twin":
    echo "marker: other::twin 2"
    check true

  test "run values":
    # What a test sees of the run id and the slot, and that the environment
    # variables are no longer there for a program it would start.
    echo "marker: other::run values id=", unittestRunId(), " slot=",
      unittestSlot(), " env=", getEnv("EXEC_PROTOCOL_RUN_ID"), "/",
      getEnv("EXEC_PROTOCOL_SLOT")
    check true

  test "outer":
    echo "marker: other::outer"
    test "inner":
      echo "marker: other::inner"
      check defined(fixtureInnerPasses)

when defined(fixtureQuit):
  suite "ends":
    test "quits":
      echo "marker: ends::quits"
      quit(0)

when defined(fixtureHardExit):
  proc hardExit(code: cint) {.importc: "_exit", header: "<unistd.h>",
    noreturn.}
  suite "ends":
    test "exits":
      echo "marker: ends::exits"
      flushFile(stdout)
      hardExit(0)

when defined(fixtureLineBreak):
  suite "names":
    test "line\nbreak":
      echo "marker: names::line break"

when defined(fixtureMainReturned):
  test "main returned":
    echo "marker: main returned ", mainCodeReturned, " ", greeting
    check mainCodeReturned and greeting == "hello"

echo "init: end"
mainCodeReturned = true
