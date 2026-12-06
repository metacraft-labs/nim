## A stand-in for nim-entrypoints, used by
## `munittest_exec_protocol_linked_fixture`.
##
## Why a stand-in rather than nim-entrypoints itself: the standard library's
## test suite cannot depend on a package outside this repository (the real
## package is exercised by `tunittest_exec_protocol` when its checkout sits
## next to this repository). What is under test here is `std/unittest`'s
## decision that another component owns the program's arguments, and how it
## takes that component's test filters. That decision reads only what the
## stand-in provides: nim-entrypoints' claim on the program's Executable
## Protocol Note (through the registry `std/unittest` shares, here the
## distribution's vendored copy), the two names `std/unittest` looks for, and
## the two procedures through which nim-entrypoints hands a test framework
## its filters. Their signatures are nim-entrypoints'.

import std/envvars
import "../../dist/nim-exec-protocols/src/exec_protocols/registry"

when not defined(standinClaimsNothing):
  static: claimNoteOwner("nim-entrypoints", "entrypoints")
else:
  # Its names without its claim, as a library that does not use the
  # registry shows itself (reprobuild's `ct_test_unittest_parallel`), or
  # one whose copy of the registry does not refuse a late claim: only
  # `std/unittest`'s own check, where `suite` and `test` expand, sees it.
  discard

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
