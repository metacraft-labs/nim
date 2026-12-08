## Fixture for `tunittest_exec_protocol`: a test program whose arguments
## belong to an owner, represented by `munittest_exec_protocol_standin` (see
## there for why a stand-in). In a test-only build `std/unittest` must write
## no note, the owner takes its registered tests and runs them, and
## `std/unittest` answers nothing after it; a test in a block of tests the
## owner runs runs where it is declared, under the owner's filters.
##
## The stand-in is imported from a separate module, before `std/unittest`, as
## a real program imports nim-entrypoints. Under `-d:fixtureOwnerAfterLastTest`
## it is imported after the last `suite` and `test` instead, so `std/unittest`
## writes the note and the owner still takes the tests. Under
## `-d:fixtureSuiteAfterOwner` a `suite` follows the owner's point, which
## stops the compile of a test-only build. Under `-d:fixtureLoopInOwnerBlock`
## the block of tests the owner runs declares tests in a loop, and declares
## `unittestRunsWhereDeclared` as an owner's block does, so a test-only build
## accepts the loop; `-d:fixtureLoopUnmarked` declares the loop without it,
## which a test-only build refuses.

when defined(fixtureOwnerAfterLastTest):
  import std/unittest
else:
  import munittest_exec_protocol_standin
  import std/unittest

echo "init: linked top"

suite "linked":
  echo "linked suite body"

  test "first":
    echo "marker: linked::first"
    check true

  test "second":
    echo "marker: linked::second"
    check true

proc blockOfTests() =
  # A block of tests the owner runs (as a nim-entrypoints `tests:` block):
  # declared here, it runs only when the owner calls it.
  when defined(fixtureLoopInOwnerBlock):
    const unittestRunsWhereDeclared {.used.} = true
  suite "blk":
    test "in block":
      echo "marker: blk::in block"
      check true
  when defined(fixtureLoopInOwnerBlock) or defined(fixtureLoopUnmarked):
    # Outside a suite: the tests run as the loop declares them.
    for i in 0 .. 1:
      test "loop " & $i:
        echo "marker: loop ", i
        check true

when defined(fixtureOwnerAfterLastTest):
  import munittest_exec_protocol_standin

standinAddBlock(blockOfTests)
echo "init: linked end"
standinOwnerPoint(here)

when defined(fixtureSuiteAfterOwner):
  suite "late":
    test "never":
      discard
