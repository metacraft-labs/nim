discard """
  action: "run"
  targets: "c"
"""

## A trace of a macro expansion or a `static:` block shows, at every step,
## every variable visible in the step's frame, and shows the evaluation as
## the root of its call tree.
##
## The program below is a macro whose loop binds the result of a
## `{.compileTime.}` helper, and a `static:` block that mutates a string in
## place. nimsuggest's `traceExpand` / `tracestatic` queries record each of
## them, and the decoded traces (the same JSON `ct print --format json`
## prints) are checked for:
##
##   1. Values visible at later steps: a variable shows at every step of
##      its frame after it is given a value, not only where it is assigned
##      (`total` is 60 at the macro's last line; `greeting` is visible at
##      the block's `echo`, with the value `add` gave it in place).
##   2. A binding from a call's result: `let name = counterName(...)` shows
##      `name` = "counter1" at the next step of the macro.
##   3. Call arguments: each `counterName` call carries `prefix` and `i`,
##      and the callee's steps show them as variables of its frame.
##   4. The root call: the macro (or the block, as `static`) is call 0 at
##      depth 0, entered at the first step and exited at the last, and the
##      `counterName` calls are its children.
##   5. One value per variable per step.
##
## No stand-ins: the real nimsuggest built next to the compiler under test
## records the traces and the trace-format library's reader decodes them.

import std/[os, osproc, assertions, strutils, json, tables]
import results

{.passL: "-lzstd".}

import codetracer_trace_writer/new_trace_reader
import codetracer_trace_writer/full_document_json

const
  testsDir = currentSourcePath().parentDir
  buildDir = testsDir / "build_tvm_trace_compile_time_frames"

const demoSource = """
# Nim code that runs while the compiler builds it.
# `defineCounters` is a macro: a loop with its own variables that calls a
# compile-time helper and prints while it expands. The `static:` block prints
# too.
import std/macros

proc counterName(prefix: string; i: int): string {.compileTime.} =
  result = prefix & $i
  echo "naming ", result

macro defineCounters(prefix: static[string]; count: static[int]): untyped =
  result = newStmtList()
  var total = 0
  for i in 1 .. count:
    let name = counterName(prefix, i)
    total += i * 10
    result.add newLetStmt(ident(name), newLit(i * 10))
  echo "defined ", count, " counters, total ", total

static:
  var greeting = "compiling"
  greeting.add " the demo"
  echo greeting

defineCounters("counter", 3)

echo counter1 + counter2 + counter3
"""

proc decode(path: string): JsonNode =
  var r = openNewTrace(path).get()
  buildFullDocument(r, FullOpts(stripPaths: false))

proc steps(doc: JsonNode): seq[JsonNode] =
  for e in doc["events"]:
    if e["kind"].getStr == "step":
      result.add e

proc calls(doc: JsonNode): seq[JsonNode] =
  for e in doc["events"]:
    if e["kind"].getStr == "call_entry":
      result.add e

proc exits(doc: JsonNode): Table[int, JsonNode] =
  for e in doc["events"]:
    if e["kind"].getStr == "call_exit":
      result[e["call_key"].getInt] = e

proc vars(step: JsonNode): Table[string, JsonNode] =
  for v in step["vars"]:
    result[v["varname"].getStr] = v["value"]

proc args(call: JsonNode): Table[string, JsonNode] =
  for a in call["args"]:
    result[a["varname"].getStr] = a["value"]

proc textOf(v: JsonNode): string =
  doAssert v["kind"].getStr == "String", "not a string value: " & $v
  v["text"].getStr

proc intOf(v: JsonNode): int =
  doAssert v["kind"].getStr == "Int", "not an int value: " & $v
  v["i"].getInt

proc where(step: JsonNode): string =
  "step " & $step["step_index"].getInt & " (line " & $step["line"].getInt &
    ":" & $step["column"].getInt & ")"

proc checkOneValuePerVariable(doc: JsonNode) =
  for s in doc.steps:
    var seen: seq[string]
    for v in s["vars"]:
      let name = v["varname"].getStr
      doAssert name notin seen,
        where(s) & " carries two values for '" & name & "': " & $s["vars"]
      seen.add name

proc checkRootCall(doc: JsonNode, name: string): JsonNode =
  let cs = doc.calls
  doAssert cs.len > 0, "the trace has no calls"
  result = cs[0]
  doAssert result["function"].getStr == name and
           result["call_key"].getInt == 0 and
           result["depth"].getInt == 0 and
           result["parent_call_key"].getInt == -1,
    "the root call should be '" & name & "' (call 0, depth 0, no parent): " &
    $result
  let n = doc.steps.len
  doAssert result["entry_step"].getInt == 0 and
           result["exit_step"].getInt == n - 1,
    "the root call should span every step (0.." & $(n - 1) & "): " & $result
  for c in cs[1 .. ^1]:
    doAssert c["depth"].getInt >= 1,
      "call " & $c["call_key"].getInt & " is not under the root: " & $c

proc checkStatic(path: string) =
  let doc = decode(path)
  checkOneValuePerVariable(doc)
  discard checkRootCall(doc, "static")
  var atEcho = 0
  for s in doc.steps:
    let line = s["line"].getInt
    if line in {22, 23}:
      let vs = s.vars
      doAssert "greeting" in vs,
        where(s) & " does not show 'greeting', given a value at line 21: " &
        $s["vars"]
      if line == 23:
        doAssert vs["greeting"].textOf == "compiling the demo",
          where(s) & ": greeting should be \"compiling the demo\", got " &
          $vs["greeting"]
        inc atEcho
  doAssert atEcho > 0, "no step at the block's echo (line 23)"

proc checkMacro(path: string) =
  let doc = decode(path)
  checkOneValuePerVariable(doc)
  let root = checkRootCall(doc, "defineCounters")
  let rootArgs = root.args
  doAssert "prefix" in rootArgs and rootArgs["prefix"].textOf == "counter" and
           "count" in rootArgs and rootArgs["count"].intOf == 3,
    "the macro's call should carry prefix=\"counter\" and count=3: " &
    $root["args"]

  # The helper's calls: children of the macro, with their arguments and
  # results.
  let helperCalls = doc.calls[1 .. ^1]
  doAssert helperCalls.len == 3,
    "expected three counterName calls, got " & $helperCalls.len
  let ex = doc.exits
  var keys: seq[int]
  for n, c in helperCalls:
    doAssert c["function"].getStr == "counterName" and
             c["depth"].getInt == 1 and c["parent_call_key"].getInt == 0,
      "counterName should be called by the macro (depth 1, parent 0): " & $c
    keys.add c["call_key"].getInt
    let a = c.args
    doAssert "prefix" in a and a["prefix"].textOf == "counter" and
             "i" in a and a["i"].intOf == n + 1,
      "counterName call " & $(n + 1) & " should carry prefix=\"counter\", " &
      "i=" & $(n + 1) & ": " & $c["args"]
    let key = c["call_key"].getInt
    doAssert key in ex and ex[key]["return_value"].textOf == "counter" & $(n + 1),
      "counterName call " & $(n + 1) & " should return \"counter" & $(n + 1) &
      "\": " & (if key in ex: $ex[key] else: "no exit")
  var children: seq[int]
  for k in root["children"]:
    children.add k.getInt
  doAssert children == keys,
    "the macro's children should be the counterName calls " & $keys &
    ", got " & $children

  var sawName1, sawTotal60 = false
  for s in doc.steps:
    let line = s["line"].getInt
    let vs = s.vars
    if line in {8, 9}:
      # A step of counterName: its parameters are variables of its frame.
      doAssert "prefix" in vs and vs["prefix"].textOf == "counter" and "i" in vs,
        where(s) & " in counterName should show prefix and i: " & $s["vars"]
    elif line in 13 .. 18:
      doAssert "prefix" in vs and "count" in vs and "result" in vs,
        where(s) & " in the macro should show its parameters and result: " &
        $s["vars"]
      if line > 13:
        doAssert "total" in vs,
          where(s) & " in the macro does not show 'total': " & $s["vars"]
      if line == 16 and not sawName1:
        # The first step after the first call returns.
        doAssert "name" in vs and vs["name"].textOf == "counter1",
          where(s) & ": name should be \"counter1\" after the call: " &
          $s["vars"]
        sawName1 = true
      if line == 18:
        doAssert vs["total"].intOf == 60,
          where(s) & ": total should be 60, got " & $vs["total"]
        sawTotal60 = true
  doAssert sawName1, "no step at line 16"
  doAssert sawTotal60, "no step at line 18"

proc traceFiles(nimsuggest, source, nimcache: string): (string, string) =
  ## Run the two trace queries; return the (static, macro) trace paths.
  let stdinInput = "tracestatic " & source & ":21:3\n" &
                   "traceExpand " & source & ":25:1\nquit\n"
  let (output, exitCode) = execCmdEx(nimsuggest & " --v3 --stdin " &
    "--nimcache:" & quoteShell(nimcache) & " " & quoteShell(source),
    input = stdinInput)
  doAssert exitCode == 0, "nimsuggest failed (" & $exitCode & "): " & output
  for line in output.splitLines:
    for part in line.split('\t'):
      let p = part.strip(chars = {'"', ' '})
      if p.endsWith(".ct"):
        if "static_trace_" in p: result[0] = p
        elif "macro_trace_" in p: result[1] = p
  doAssert result[0].len > 0 and fileExists(result[0]),
    "tracestatic reported no trace: " & output
  doAssert result[1].len > 0 and fileExists(result[1]),
    "traceExpand reported no trace: " & output

proc main() =
  let nimsuggest = getCurrentCompilerExe().parentDir / "nimsuggest"
  doAssert fileExists(nimsuggest), "nimsuggest not found at " & nimsuggest
  removeDir(buildDir)
  createDir(buildDir)
  let source = buildDir / "main.nim"
  writeFile(source, demoSource)
  let (staticTrace, macroTrace) =
    traceFiles(nimsuggest, source, buildDir / "nimcache")
  checkStatic(staticTrace)
  checkMacro(macroTrace)
  echo "PASS: tvm_trace_compile_time_frames"
  removeDir(buildDir)

main()
