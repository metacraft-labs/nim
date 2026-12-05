discard """
  targets: "c js"
  matrix: "; -d:release"
"""

# An inline iterator called on a field of a case object (`node.fields` of a
# `JsonNode`) used to bind its parameter to a temporary copy of the field,
# which the JS backend deep-copies: every `for k, v in node` over a JObject
# cost a copy of the whole table, keys included. The field now maps into the
# iterator like any other field access, on both backends.

import std/[json, tables, strutils, times, monotimes]
when defined(js): import std/jsffi

type
  Kind = enum kA, kB
  Big = object
    id: int
    name: string
  Node = ref object
    case kind: Kind
    of kA:
      t: OrderedTable[string, int]
      u: OrderedTable[string, Big]
    of kB: s: seq[int]

block the_iterator_sees_the_field_itself:
  let n = Node(kind: kA)
  n.t["a"] = 1
  n.t["b"] = 2
  var seen: seq[int]
  for k, v in n.t.pairs:
    if k == "a": n.t["b"] = 20 # update in place, no growth
    seen.add v
  doAssert seen == @[1, 20], $seen

block checked_field_of_seq:
  let n = Node(kind: kB, s: @[1, 2, 3])
  var total = 0
  for x in n.s: total += x
  doAssert total == 6

block wrong_branch_still_raises:
  let n = Node(kind: kB)
  var raised = false
  try:
    for k, v in n.t.pairs: discard
  except FieldDefect:
    raised = true
  when compileOption("fieldChecks"):
    doAssert raised

when defined(js):
  proc identity_of_yielded_values() =
    # `values` yields the table's own entries (`lent`). Through a copy of the
    # table they were different JS objects; through the field they are not.
    let n = Node(kind: kA)
    n.u["a"] = Big(id: 1, name: "a")
    n.u["b"] = Big(id: 2, name: "b")
    var same = 0
    var keys: seq[string]
    for k in n.u.keys: keys.add k
    var i = 0
    for v in n.u.values:
      if toJs(v) == toJs(n.u[keys[i]]): inc same
      inc i
    doAssert same == 2, "the table was copied: " & $same & " of 2 entries are the originals"
  identity_of_yielded_values()

proc mkObj(keyLen: int): JsonNode =
  result = newJObject()
  for i in 0 ..< 1000:
    result[$i & repeat('k', keyLen)] = newJInt(i)

# Printed for information only: the checks above are the assertions, and a
# wall-clock bound would flake on a loaded host.
proc walkTime(o: JsonNode): float =
  result = 1e18
  for round in 0 ..< 5:
    let t0 = getMonoTime()
    var acc = 0
    for w in 0 ..< 20:
      for _, c in o.pairs: acc += c.num.int
      for c in o.fields.values: acc += c.num.int
      for k in o.keys: acc += 1
    doAssert acc > 0
    let d = float((getMonoTime() - t0).inNanoseconds)
    if d < result: result = d

proc report_walk_times() =
  let short = walkTime(mkObj(1))
  let long = walkTime(mkObj(4000))
  echo "JObject walk time: 1-byte keys ", short, " ns, 4000-byte keys ", long, " ns"

report_walk_times()
echo "ok"
