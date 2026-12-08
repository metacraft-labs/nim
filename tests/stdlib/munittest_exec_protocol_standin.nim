## A stand-in for an owner of the program's arguments, such as
## nim-entrypoints, used by `munittest_exec_protocol_linked_fixture`.
##
## Why a stand-in rather than nim-entrypoints itself: the standard library's
## test suite cannot depend on a package outside this repository (the real
## package is exercised by `tunittest_exec_protocol` when its checkout sits
## next to this repository). What is under test here is `std/unittest`'s side
## of the interface an owner uses, and that side reads only what the stand-in
## provides, by the same means as nim-entrypoints:
##
## * its claim on the program's Executable Protocol Note (through the
##   registry `std/unittest` shares, here the distribution's vendored copy);
## * `standinOwnerPoint`, its `main:`: at compile time it marks the point
##   where it takes the registered tests (`taken`) and reads whether the
##   program declares any (`declared`), under `std/unittest`'s
##   `std/macrocache` key, and only then emits the code that takes them;
## * at run time it takes the tests before it reads the arguments, then runs
##   each registered test through `unittestRunTest`, and the blocks of tests
##   it was handed (`standinAddBlock`, its `tests:` blocks), whose tests run
##   where they are declared;
## * the names `std/unittest` looks for where a test runs where it is
##   declared, and the two procedures through which nim-entrypoints hands a
##   test framework its filters. Their signatures are nim-entrypoints'.
##
## Its answer is its own, so that a second answer would show: given
## `--exec-protocol=test/1 --out=PATH` it writes `standin: <names>` to PATH,
## and it returns from the program's main code without ending the process.

import std/[envvars, macros, macrocache, os, strutils, syncio]
import "../../dist/nim-exec-protocols/src/exec_protocols/registry"

# Claimed before this module imports std/unittest, as nim-entrypoints claims
# it when it is imported (it imports std/unittest only where it takes the
# tests).
static: claimNoteOwner("nim-entrypoints", "entrypoints")

import std/unittest

proc entryArgs*(): seq[string] =
  ## nim-entrypoints' signature; never called by `std/unittest`.
  @[]

proc parseSelector*(argv: openArray[string]): tuple[name: string, taken: int] =
  ## nim-entrypoints' signature; never called by `std/unittest`.
  ("", 0)

proc testsSelected*(): bool =
  ## Whether the tests entry was selected; the fixture's driver says so
  ## through the environment.
  getEnv("STANDIN_TESTS_SELECTED") == "1"

proc frameworkArgs*(): seq[string] =
  ## The filters nim-entrypoints would hand the test framework.
  let filter = getEnv("STANDIN_FILTER")
  if filter.len > 0: @[filter] else: @[]

var standinBlocks: seq[proc () {.nimcall.}]

proc standinAddBlock*(body: proc () {.nimcall.}) =
  ## A block of tests the owner runs after it took the registered tests.
  standinBlocks.add body

proc standinRunBlocks() =
  for body in standinBlocks:
    body()

const deferredTests = CacheTable"std.unittest.deferred-tests/1"

when declared(unittestTakeTests):
  proc standinTakeAndAnswer*() =
    let tests = unittestTakeTests("standin")
    var outPath = ""
    let args = commandLineParams()
    if args.len > 0 and args[0] == "--exec-protocol=test/1":
      for arg in args:
        if arg.startsWith("--out="):
          outPath = arg.substr("--out=".len)
    var ran: seq[string] = @[]
    for i, t in tests:
      let outcome = unittestRunTest(i)
      ran.add t.qualified & "=" & $outcome.status
    unittestEndTests()
    standinRunBlocks()
    if outPath.len > 0:
      writeFile(outPath, "standin: " & ran.join(", "))
    echo "standin answered ", tests.len

macro standinOwnerPoint*(at: untyped): untyped =
  ## The owner's `main:`, written `standinOwnerPoint(<anything>)`; `at`
  ## places it. See the module documentation.
  let info = at.lineInfoObj
  deferredTests["taken"] = nnkBracket.newTree(newLit("the stand-in's owner " &
    "point"), newLit(info.filename & "(" & $info.line & ")"))
  if deferredTests.hasKey("declared"):
    # Resolved in the program, as an owner's code is only there when the
    # program declares such tests.
    result = newCall(ident"standinTakeAndAnswer")
  else:
    result = quote do:
      echo "standin: no registered tests"
      standinRunBlocks()
