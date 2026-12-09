## Fixture for `tunittest_exec_protocol`: the shapes a test program takes
## around its tests (nested suites, a loop of tests, a block around a test, a
## procedure in a suite, module code), which a test-only build runs where they
## stand, as a classic build does. Every body prints a marker on standard
## output, and so does the code between the tests, so a run shows what ran
## and how often. Under `-d:fixtureFirstInProc` the program's first `suite`
## is in a procedure.

import std/unittest

echo "marker: module code"

when defined(fixtureFirstInProc):
  proc declareFirst() =
    suite "in proc":
      test "first":
        echo "marker: in proc::first"
        check true
  declareFirst()

suite "outer":
  echo "marker: outer code"
  suite "inner":
    test "deep":
      echo "marker: outer::inner::deep"
      check true
  test "shallow":
    echo "marker: outer::shallow"
    check true

for i in 1 .. 2:
  echo "marker: loop code ", i
  test "loop " & $i:
    echo "marker: loop ", i
    check i in [1, 2]

block:
  let local = 40
  test "in block":
    echo "marker: in block ", local + 2
    check local == 40

suite "procs":
  proc twice(x: int): int {.nimcall.} = x * 2
  test "nimcall":
    echo "marker: procs::nimcall ", twice(2)
    check twice(2) == 4
