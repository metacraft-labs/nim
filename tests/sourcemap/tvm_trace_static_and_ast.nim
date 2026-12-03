discard """
  action: "run"
  targets: "c"
"""

## Regression tests for:
## 1. Local variables declared inside `static:` blocks (both module-level
##    `for`-loop / register-allocated locals and `proc`-scoped `static:` blocks),
##    plus slot-tenure isolation across separate `evalConstExprAux` evaluations.
## 2. Structured `NimNode` AST serialization in macro VM traces: `NimNode`
##    parameters, `result`, and loop variables must serialize as recursive
##    `Variant` trees (`StmtList`, `ConstSection`, `ConstDef`, `Postfix`,
##    `Ident`, `UInt8Lit`, `Empty`, `ArgList`) typed as `"NimNode"` rather
##    than opaque `Reference` pointers with raw memory addresses.

import std/[os, osproc, assertions, strutils, json, tables]
import results

{.passL: "-lzstd".}

import codetracer_trace_writer/new_trace_reader
import codetracer_trace_writer/full_document_json

const
  testsDir = currentSourcePath().parentDir
  buildDir = testsDir / "build_tvm_trace_static_and_ast"

const staticMatrixSource = """
const
  FrameBytes = 2

const Computed = block:
  let a = 5
  let b = a * 2
  a + b

static:
  var wireVersion = 1
  let headerBits = FrameBytes * 8
  var total = 0
  for idx in 1 .. 3:
    let scaled = idx * 10
    total += scaled
  echo wireVersion, ":", headerBits, ":", total

proc useProcStatic(): int =
  static:
    var pVar = 100
    let pLet = pVar * 2
    echo pVar, ":", pLet
  result = Computed

discard useProcStatic()
"""

const macroAstSource = """
import std/macros

proc makeTag(slot: int): byte {.compileTime.} =
  result = byte((slot shl 4) or 0x01)

macro defOpcodes(names: varargs[untyped]): untyped =
  result = newStmtList()
  var slot = 1
  for name in names:
    let tag = makeTag(slot)
    result.add newConstStmt(postfix(name, "*"), newLit(tag))
    inc slot
  echo "defined ", names.len

defOpcodes(opReset, opDelta, opPing)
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

proc varsOf(step: JsonNode): Table[string, JsonNode] =
  for v in step["vars"]:
    result[v["varname"].getStr] = v

proc intVal(v: JsonNode): int =
  let val = v["value"]
  doAssert val["kind"].getStr == "Int", "expected Int, got: " & $val
  val["i"].getInt

proc runNimsuggest(nimsuggestExe, cacheDir, file, cmd: string): string =
  createDir(cacheDir)
  let stdinInput = cmd & "\nquit\n"
  let fullCmd = quoteShell(nimsuggestExe) & " --stdin --v3 --nimcache:" &
    quoteShell(cacheDir) & " " & quoteShell(file)
  let (output, exitCode) = execCmdEx(fullCmd, input = stdinInput)
  doAssert exitCode >= 0 and exitCode < 128,
    "nimsuggest failed (exit " & $exitCode & ") for `" & cmd & "`:\n" & output
  for line in output.splitLines():
    if ".ct" in line:
      for part in line.split('\t'):
        if ".ct" in part:
          let p = part.strip().strip(chars = {'"'})
          if fileExists(p):
            return p
  doAssert false, "no .ct trace path returned for `" & cmd & "`:\n" & output

proc checkStaticMatrix(nimsuggestExe: string) =
  let src = buildDir / "static_matrix.nim"
  writeFile(src, staticMatrixSource)

  # 1. Module-level `static:` block with `for`-loop local (`idx`, `scaled`).
  let modTrace = runNimsuggest(
    nimsuggestExe, buildDir / "cache_mod", src,
    "tracestatic " & src & ":10:2")
  let modDoc = decode(modTrace)
  var sawIdx = false
  var sawScaled = false
  var sawEchoWithAll = false
  for s in modDoc.steps:
    let vs = s.varsOf
    if "idx" in vs and vs["idx"].intVal == 2:
      sawIdx = true
    if "scaled" in vs and vs["scaled"].intVal == 30:
      sawScaled = true
    if s["line"].getInt == 16:
      if "wireVersion" in vs and "headerBits" in vs and "total" in vs:
        if vs["wireVersion"].intVal == 1 and
           vs["headerBits"].intVal == 16 and
           vs["total"].intVal == 60:
          sawEchoWithAll = true
  doAssert sawIdx, "module static: for-loop variable `idx` missing"
  doAssert sawScaled, "module static: loop-body local `scaled` missing"
  doAssert sawEchoWithAll, "module static: wireVersion/headerBits/total missing at echo"

  # 2. Proc-scoped `static:` block (previously 100% dropped because
  #    evalConstExprAux stored enclosing proc symbol in tos.prc).
  let procTrace = runNimsuggest(
    nimsuggestExe, buildDir / "cache_proc", src,
    "tracestatic " & src & ":20:4")
  let procDoc = decode(procTrace)
  var sawProcEcho = false
  for s in procDoc.steps:
    let vs = s.varsOf
    if s["line"].getInt == 22 and "pVar" in vs and "pLet" in vs:
      if vs["pVar"].intVal == 100 and vs["pLet"].intVal == 200:
        sawProcEcho = true
  doAssert sawProcEcho,
    "proc-scoped static: locals `pVar` and `pLet` missing at echo; varnames=" &
    $procDoc["varnames"]

  # 3. `const` block must record `a` and `b` without leaking `pVar`/`pLet`.
  let constTrace = runNimsuggest(
    nimsuggestExe, buildDir / "cache_const", src,
    "tracestatic " & src & ":4:0")
  let constDoc = decode(constTrace)
  var constNames: seq[string] = @[]
  for vn in constDoc["varnames"]:
    constNames.add vn.getStr
  doAssert "a" in constNames and "b" in constNames,
    "const block missing `a` or `b`: " & $constNames
  doAssert "pVar" notin constNames and "pLet" notin constNames,
    "proc static locals leaked into const block: " & $constNames

proc checkMacroAst(nimsuggestExe: string) =
  let src = buildDir / "macro_ast.nim"
  writeFile(src, macroAstSource)

  let macroTrace = runNimsuggest(
    nimsuggestExe, buildDir / "cache_macro", src,
    "traceexpand " & src & ":15:0")
  let doc = decode(macroTrace)

  # Verify call argument `names` is a structured NimNode Variant tree, not a Reference.
  let cs = doc.calls
  doAssert cs.len > 0 and cs[0]["function"].getStr == "defOpcodes"
  doAssert cs[0]["args"].len == 1 and cs[0]["args"][0]["varname"].getStr == "names"
  let argVal = cs[0]["args"][0]["value"]
  doAssert argVal["kind"].getStr == "Variant",
    "macro arg `names` should serialize as Variant, got: " & $argVal
  doAssert argVal["discriminator"].getStr == "ArgList",
    "expected ArgList discriminator, got: " & $argVal
  let argElems = argVal["contents"]["elements"]
  doAssert argElems.len == 3
  doAssert argElems[0]["discriminator"].getStr == "Ident"
  doAssert argElems[0]["contents"]["text"].getStr == "opReset"
  doAssert argElems[1]["contents"]["text"].getStr == "opDelta"
  doAssert argElems[2]["contents"]["text"].getStr == "opPing"

  # Verify zero NimNode variables anywhere in `defOpcodes` fall back to Reference.
  var sawFinalResult = false
  var sawIdentName = false
  for s in doc.steps:
    if s["function"].getStr != "defOpcodes":
      continue
    let vs = s.varsOf
    for k in ["names", "result", "name"]:
      if k in vs:
        let entry = vs[k]
        doAssert entry["type_name"].getStr == "NimNode",
          "expected type_name NimNode for `" & k & "`, got: " & $entry
        doAssert entry["value"]["kind"].getStr == "Variant",
          "expected Variant for `" & k & "`, got: " & $entry
    if "name" in vs and vs["name"]["value"]["discriminator"].getStr == "Ident" and
       vs["name"]["value"]["contents"]["text"].getStr == "opDelta":
      sawIdentName = true
    if s["line"].getInt == 13 and "result" in vs:
      let resVal = vs["result"]["value"]
      if resVal["discriminator"].getStr == "StmtList" and
         resVal["contents"]["elements"].len == 3:
        let firstConst = resVal["contents"]["elements"][0]
        doAssert firstConst["discriminator"].getStr == "ConstSection"
        let constDef = firstConst["contents"]["elements"][0]
        doAssert constDef["discriminator"].getStr == "ConstDef"
        doAssert constDef["contents"]["elements"].len == 3
        let postfixNode = constDef["contents"]["elements"][0]
        doAssert postfixNode["discriminator"].getStr == "Postfix"
        doAssert postfixNode["contents"]["elements"][0]["contents"]["text"].getStr == "*"
        doAssert postfixNode["contents"]["elements"][1]["contents"]["text"].getStr == "opReset"
        let litNode = constDef["contents"]["elements"][2]
        doAssert litNode["discriminator"].getStr == "UInt8Lit"
        doAssert litNode["contents"]["i"].getInt == 17
        sawFinalResult = true

  doAssert sawIdentName, "loop variable `name` never observed as Ident \"opDelta\""
  doAssert sawFinalResult, "final `result` StmtList with 3 ConstSection children not observed"

proc main() =
  let nim = getCurrentCompilerExe()
  let nimsuggestExe = nim.parentDir / "nimsuggest"
  doAssert fileExists(nimsuggestExe),
    "nimsuggest binary not found at: " & nimsuggestExe

  removeDir(buildDir)
  createDir(buildDir)
  checkStaticMatrix(nimsuggestExe)
  checkMacroAst(nimsuggestExe)
  removeDir(buildDir)
  echo "PASS: tvm_trace_static_and_ast"

main()
