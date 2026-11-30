discard """
  action: "run"
  targets: "c"
"""

## Values the VM trace of tests/tuples/ttuples_issues.nim must carry.
##
## That test keeps no trace snapshot (`evaltrace: "skip"`): two empty
## `OrderedTableRef`s it creates stay visible at about 150 steps, which made
## the JSON snapshot 23 MB. This test checks the values that matter at the
## steps that matter instead:
##
##   * bug #14574's `return (k,v)` line: the compiler's `:tmp`s hold
##     "foo" and (12, 13) there. A step shows the value its variables
##     hold when it ends; a trace that shows the value `:tmp` was
##     initialised with earlier in the step ("" or (0, 0)) has regressed.
##   * the tables `p` and `q`: visible at every step of the lines after
##     their declarations in their block (a variable shows at every step
##     after it is given a value, not only where it is written), and at the
##     first, middle and last step each is visible at, a `ref OrderedTable`
##     whose `counter` is 0 and whose `data` has 64 slots, none filled.
##
## Every check runs and every failure is reported, so a control can see
## which one fired. No stand-ins: the real compiler records the trace, and
## the trace-format library decodes it as `ct print --format json` does.

import std/[os, osproc, assertions, strutils, json]
import results

{.passL: "-lzstd".}

import codetracer_trace_writer/new_trace_reader
import codetracer_trace_writer/full_document_json

const
  testsDir = currentSourcePath().parentDir
  program = testsDir.parentDir / "tuples" / "ttuples_issues.nim"
  buildDir = testsDir / "build_tvm_trace_tuples_values"

var failures: seq[string]

template check(cond: bool, msg: string) =
  if not cond:
    failures.add msg

proc lineOf(needle: string): int =
  for i, l in pairs(readFile(program).splitLines):
    if needle in l:
      return i + 1
  doAssert false, "'" & needle & "' not found in " & program

proc field(struct: JsonNode, name: string): JsonNode =
  ## Field `name` of a decoded Struct value, or nil.
  let names = struct{"fields"}
  if names.isNil: return nil
  for i, f in names.getElems:
    if f.kind == JArray and f.len > 0 and f[0].getStr == name or
        f.kind == JString and f.getStr == name:
      return struct["field_values"][i]
  nil

proc checkTable(name: string, value: JsonNode, where: string) =
  check value["kind"].getStr == "Reference",
    name & " at " & where & " is not a reference: " & $value["kind"]
  let table = value{"dereferenced"}
  if table.isNil or table["kind"].getStr != "Struct":
    failures.add name & " at " & where & " is not a dereferenced table"
    return
  let counter = table.field("counter")
  check not counter.isNil and counter["kind"].getStr == "Int" and
        counter["i"].getInt == 0,
    name & ".counter at " & where & " should be 0: " & $counter
  let data = table.field("data")
  if data.isNil or data["kind"].getStr != "Sequence":
    failures.add name & ".data at " & where & " is not a sequence: " & $data
    return
  check data["elements"].len == 64,
    name & ".data at " & where & " should have 64 slots, has " &
    $data["elements"].len
  for i, slot in data["elements"].getElems:
    # An unfilled slot's hash code (its first field) is 0.
    let hcode = if slot{"elements"}.isNil: nil else: slot["elements"][0]
    check not hcode.isNil and hcode{"i"}.getInt == 0,
      name & ".data[" & $i & "] at " & where & " is filled: " & $slot
    if failures.len > 20: return

proc main() =
  let nim = getCurrentCompilerExe()
  createDir(buildDir)
  let trace = buildDir / "ttuples_issues.ct"
  let (output, code) = execCmdEx(nim & " e --hints:off --trace:" &
    quoteShell(trace) & " " & quoteShell(program))
  doAssert code == 0, "nim e --trace failed: " & output
  var r = openNewTrace(trace).get()
  let doc = buildFullDocument(r, FullOpts(stripPaths: false))
  var steps: seq[JsonNode]
  for e in doc["events"]:
    if e["kind"].getStr == "step":
      steps.add e

  # bug #14574's `return (k,v)`: `:tmp` ends its steps holding "foo" or (12, 13).
  let loopLine = lineOf("return (k,v)")
  var sawFoo, sawPair = false
  for s in steps:
    if s["line"].getInt != loopLine: continue
    for v in s["vars"]:
      if v["varname"].getStr != ":tmp": continue
      let val = v["value"]
      let where = "step " & $s["step_index"].getInt & " (line " &
        $loopLine & ":" & $s["column"].getInt & ")"
      case val["kind"].getStr
      of "String":
        check val["text"].getStr == "foo",
          ":tmp at " & where & " should be \"foo\", got " & $val
        if val["text"].getStr == "foo": sawFoo = true
      of "Tuple":
        let e = val["elements"]
        let isPair = e.len == 2 and e[0]{"i"}.getInt == 12 and
          e[1]{"i"}.getInt == 13
        check isPair, ":tmp at " & where & " should be (12, 13), got " & $val
        if isPair: sawPair = true
      else:
        failures.add ":tmp at " & where & " has an unexpected value " & $val
  check sawFoo, ":tmp is never \"foo\" on line " & $loopLine
  check sawPair, ":tmp is never (12, 13) on line " & $loopLine

  # The tables, at the first, middle and last step each is visible at.
  for name in ["p", "q"]:
    var at: seq[(int, JsonNode)]
    for i, s in steps:
      for v in s["vars"]:
        if v["varname"].getStr == name and
            v{"type_name"}.getStr.startsWith("ref OrderedTable"):
          at.add (i, v["value"])
    if at.len == 0:
      failures.add name & " (a ref OrderedTable) is visible at no step"
      continue
    # Every step of the block's lines after the declarations shows it.
    let decl = lineOf("var " & name & " = newOrderedTable")
    let lastLine = lineOf("echo key.x")
    for i, s in steps:
      let line = s["line"].getInt
      if line > lineOf("var q = newOrderedTable") and line <= lastLine:
        var shown = false
        for (k, _) in at:
          if k == i: shown = true
        check shown, name & " (declared on line " & $decl & ") is not " &
          "visible at step " & $s["step_index"].getInt & " (line " & $line &
          ")"
    for k in [0, at.high div 2, at.high]:
      checkTable(name, at[k][1], "step " & $at[k][0])

  doAssert failures.len == 0,
    $failures.len & " check(s) failed:\n  " & failures.join("\n  ")
  echo "PASS: tvm_trace_tuples_values"
  removeDir(buildDir)

main()
