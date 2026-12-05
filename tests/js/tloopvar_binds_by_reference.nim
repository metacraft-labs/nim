discard """
  matrix: "; -d:nimNoLentIterators; -d:release"
"""

# A `for` loop over a by-value iterator (`pairs`, or `items` under
# `-d:nimNoLentIterators`) used to deep-copy every yielded object into the loop
# variable on the JS backend (`nimCopy`), so a read-only walk over a seq of large
# objects cost a copy of each element. The loop variable now binds to the
# element itself when the element cannot change while the variable is alive,
# and is still copied when it can.
#
# Each case is a proc: at module level the seqs are globals, whose loop
# variables keep copying (a global can change behind the analysis' back).

import std/[jsffi, times, monotimes]

type
  Big = object
    id: int
    payload: seq[int]
    name: string
  Holder = ref object
    items: seq[Big]

proc sameObject[T](a, b: T): bool =
  # identity of the two JS objects: no copy was made
  toJs(a) == toJs(b)

proc mkSeq(n, size: int): seq[Big] =
  for i in 0 ..< n:
    result.add Big(id: i, payload: newSeq[int](size), name: "n" & $i)

proc read_only_pairs_binds_by_reference() =
  let s = mkSeq(4, 3)
  var same = 0
  for i, x in s:
    if sameObject(x, s[i]): inc same
  doAssert same == s.len

proc read_only_items_binds_by_reference() =
  let s = mkSeq(4, 3)
  var same = 0
  var i = 0
  for x in s:
    if sameObject(x, s[i]): inc same
    inc i
  doAssert same == s.len

proc read_only_through_a_ref_binds_by_reference() =
  let h = Holder(items: mkSeq(3, 2))
  var same = 0
  for i, x in h.items:
    if sameObject(x, h.items[i]): inc same
  doAssert same == 3

proc a_mutated_element_is_still_copied() =
  var s = mkSeq(3, 2)
  for i, x in s:
    s[i].id = 100 + i
    doAssert x.id == i, "the loop variable must keep the value it was given"
    doAssert not sameObject(x, s[i])

proc bump(b: var Big) = inc b.id

proc mutation_through_a_var_parameter_is_still_copied() =
  var s = mkSeq(3, 2)
  for i, x in s:
    bump(s[i])
    doAssert x.id == i

proc mutation_through_an_aliasing_ref_is_still_copied() =
  let h = Holder(items: mkSeq(3, 2))
  let h2 = h
  for i, x in h.items:
    h2.items[i].id = -1
    doAssert x.id == i

proc a_captured_loop_variable_keeps_its_value() =
  var s = mkSeq(3, 2)
  var getters: seq[proc (): int]
  for i, x in s:
    getters.add(proc (): int = x.id)
  for i in 0 ..< s.len: s[i].id = 50
  # Closures share the one captured loop variable (as on every backend), which
  # holds a copy of the last element: the later update must not show through.
  for g in getters: doAssert g() == s.len - 1

proc a_stored_loop_variable_is_a_copy() =
  let s = mkSeq(3, 2)
  var kept: seq[Big]
  for i, x in s:
    kept.add x
  kept[0].id = 77
  doAssert s[0].id == 0

proc tuples_and_arrays() =
  let ts = @[(1, @[1, 2]), (2, @[3])]
  var same = 0
  for i, t in ts:
    if sameObject(t, ts[i]): inc same
  doAssert same == 2
  let arrs = @[[1, 2, 3], [4, 5, 6]]
  same = 0
  for i, a in arrs:
    if sameObject(a, arrs[i]): inc same
  doAssert same == 2

# The cost of a read-only walk no longer depends on the size of the elements.
# Printed for information only: the identity checks above are the assertions,
# and a wall-clock bound would flake on a loaded host.
proc walkTime(s: seq[Big]): float =
  result = 1e18
  for round in 0 ..< 5:
    let t0 = getMonoTime()
    var acc = 0
    for w in 0 ..< 20:
      for i, x in s: acc += x.id
      for x in s: acc += x.id
    doAssert acc > 0
    let d = float((getMonoTime() - t0).inNanoseconds)
    if d < result: result = d

proc report_walk_times() =
  let small = walkTime(mkSeq(1000, 1))
  let large = walkTime(mkSeq(1000, 10_000))
  echo "walk time: small elements ", small, " ns, large elements ", large, " ns"

read_only_pairs_binds_by_reference()
read_only_items_binds_by_reference()
read_only_through_a_ref_binds_by_reference()
a_mutated_element_is_still_copied()
mutation_through_a_var_parameter_is_still_copied()
mutation_through_an_aliasing_ref_is_still_copied()
a_captured_loop_variable_keeps_its_value()
a_stored_loop_variable_is_a_copy()
tuples_and_arrays()
report_walk_times()
echo "ok"
