## Fixture for `tunittest_exec_protocol`: a test program whose arguments
## belong to nim-entrypoints, represented by `munittest_exec_protocol_standin`
## (see there for why a stand-in). `std/unittest` must then answer nothing,
## claim no output and take the stand-in's filters.
##
## The stand-in is imported from a separate module, before `std/unittest`, as
## a real program imports nim-entrypoints. Under `-d:fixtureLateOwner` it is
## imported after `std/unittest` instead, still ahead of the first `suite`.
##
## The program answers a `--list` of its own after its tests, on standard
## output, as a nim-entrypoints program's `main:` may: `std/unittest` must
## leave that output where it is.

when defined(fixtureLateOwner):
  import std/unittest
  import munittest_exec_protocol_standin
else:
  import munittest_exec_protocol_standin
  import std/unittest

suite "linked":
  echo "linked suite body"

  test "first":
    echo "marker: linked::first"
    check true

  test "second":
    echo "marker: linked::second"
    check true

import std/cmdline

for i in 1 .. paramCount():
  if paramStr(i) == "--list":
    echo "linked main listing"
