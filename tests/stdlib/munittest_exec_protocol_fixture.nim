## Fixture for `tunittest_exec_protocol`: a test program driven through the
## classic command line and through `test/1`. It is compiled and run by that
## test rather than by testament, because it carries a failing test on
## purpose.
##
## Every test body prints a marker on standard output, so a run shows which
## bodies ran and in what order. The suite body writes to standard output on
## its own account, which under `test/1` must stay there (nothing is
## redirected). Two tests share the short name `add`, and two share a whole
## qualified name (`twin`): both compile, and are listed with their own ids.

import std/[envvars, syncio, unittest]

when defined(fixtureAbort):
  # A failing test ends the process from inside its body.
  abortOnError = true

test "outside":
  echo "marker: outside"
  check true

suite "math":
  echo "suite body noise"

  test "add":
    echo "marker: math::add"
    check 1 + 1 == 2

  test "mul":
    echo "marker: math::mul"
    check 2 * 3 == 7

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
