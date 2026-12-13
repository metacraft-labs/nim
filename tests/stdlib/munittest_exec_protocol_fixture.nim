## Fixture for `tunittest_exec_protocol`: a test program driven through the
## classic command line, and given command lines that are not its own. It is
## compiled and run by that test rather than by testament, because it
## carries a failing test on purpose.
##
## Every test body prints a marker on standard output, so a run shows which
## bodies ran and in what order. The suite body writes to standard output on
## its own account.

import std/[syncio, unittest]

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

suite "other":
  test "outer":
    echo "marker: other::outer"
    test "inner":
      echo "marker: other::inner"
      check true
