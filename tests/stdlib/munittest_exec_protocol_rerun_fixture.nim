## Fixture for `tunittest_exec_protocol`: what a test-only build
## (`-d:entrypoint=tests`) does with a suite's own code. The suite's body
## runs once to list its tests and once more for each test that runs, and
## only the selected test's body (with its `setup` and `teardown`) runs in
## that pass; so tests declared in a loop see the loop's values, and a test
## in a `block` reads the block's variables while they exist. The module's
## own code still runs once.
##
## Markers on standard output: `init: ` for the module's code, `suite: ` for
## the suite's code (with a count of its runs), `setup: ` and `teardown: `
## for the suite's fixture, `destroy: ` when a suite variable's value is
## destroyed (with the run that made it), and `marker: ` for each test body.
## Under `-d:fixtureLooseLoop` a test outside a suite is declared in a loop,
## and under `-d:fixtureLooseBlock` in a module-level `block`: a test-only
## build refuses both. Under `-d:fixtureNimcallSuiteVar` a `{.nimcall.}`
## procedure in a suite uses the suite's variable, which a test-only build
## refuses (the variable belongs to the suite body's procedure). Under
## `-d:fixtureSuiteFaults` two more suites misbehave: one declares a test
## only when its code first runs, and one raises after its test, or, with
## `FIXTURE_RAISE_IN_LIST=1` in the environment, while its tests are listed.

import std/[envvars, syncio, unittest]

echo "init: top"

var suiteRuns = 0
  ## Module-level: counts how often the suite's code ran in the process.

type Resource = object
  ## A suite variable's value whose destruction shows on standard output.
  run: int

proc `=destroy`(r: var Resource) =
  if r.run != 0:
    echo "destroy: ", r.run

proc `=copy`(a: var Resource; b: Resource) {.error.}

suite "cases":
  inc suiteRuns
  echo "suite: cases ", suiteRuns

  setup:
    echo "setup: ", suiteRuns

  teardown:
    echo "teardown: ", suiteRuns

  # A suite variable whose value is destroyed when the run of the suite's
  # body that made it ends, before the next run starts.
  let resource = Resource(run: suiteRuns)

  # Each test of the loop sees its own `i`, and `seen` as the loop left it
  # when the test was declared; the names are computed at run time.
  var seen = -1
  for i in 0 .. 2:
    inc seen
    test "t" & $i:
      echo "marker: t", i, " seen=", seen
      check seen == i

  block:
    # A block-local variable, read by the test declared in the block.
    let local = @["block", "local"]
    test "in block":
      echo "marker: in block ", local.len
      check local == @["block", "local"]

  suite "inner":
    test "deep":
      echo "marker: inner::deep"
      check resource.run == suiteRuns

test "loose":
  echo "marker: loose"
  check true

when defined(fixtureLooseLoop):
  for i in 0 .. 1:
    test "loop " & $i:
      check i >= 0

when defined(fixtureLooseBlock):
  block:
    let value = @[1]
    test "in a module block":
      check value == @[1]

when defined(fixtureNimcallSuiteVar):
  suite "nimcall":
    var hits = 0
    proc bump() {.nimcall.} =
      inc hits
    test "bumps":
      bump()
      check hits == 1

when defined(fixtureSuiteFaults):
  var vanishingRuns = 0
  suite "vanishing":
    inc vanishingRuns
    if vanishingRuns == 1:
      # Declared when the tests are listed, and never again.
      test "listed only":
        check true

  var raisingRuns = 0
  suite "raising":
    inc raisingRuns
    if raisingRuns == 1 and getEnv("FIXTURE_RAISE_IN_LIST") == "1":
      raise newException(ValueError, "raised while listing")
    test "before the raise":
      echo "marker: before the raise"
      check true
    if raisingRuns > 1:
      raise newException(ValueError, "raised after the test")

echo "init: end"
