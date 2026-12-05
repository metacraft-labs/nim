discard """
  output: '''
true
true
true
'''
"""

# `A(nil)` for a closure type `A` is a closure with no routine. The JS backend
# bound it like a real closure and emitted `null.bind(null)`, which threw a
# TypeError at run time (tests/stdlib/ttables.nim's #23587 block on JS).

import std/tables

type A = proc ()

proc take(a: A): bool = a.isNil

proc main =
  echo take(A(nil))
  let a = A(nil)
  echo a.isNil
  let repo = initTable[uint32, A]()
  echo repo.getOrDefault(uint32(1), A(nil)).isNil

main()
