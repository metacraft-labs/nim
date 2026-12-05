## A generic that declares its own cases. It imports std/unittest; the module
## that instantiates it (tunittest_in_generic.nim) does not.
import std/unittest

proc conformance*[T](x: T) =
  suite "conformance":
    test "holds":
      check x == x
