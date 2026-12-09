## A stand-in for nim-entrypoints, used by
## `munittest_exec_protocol_linked_fixture`.
##
## Why a stand-in rather than nim-entrypoints itself: the standard library's
## test suite cannot depend on a package outside this repository (the real
## package is exercised by `tunittest_exec_protocol` when its checkout sits
## next to this repository). What is under test here is what `std/unittest`
## does with another component that owns the program's arguments: in a
## classic build it takes that component's test filters, and in a test-only
## build the program does not compile. Both read only what the stand-in
## provides: nim-entrypoints' claim on the program's Executable Protocol Note
## and its entry points, declared in the registry `std/unittest` shares
## (here the distribution's vendored copy) as nim-entrypoints declares them,
## the two names `std/unittest` looks for, and the two procedures through
## which nim-entrypoints hands a test framework its filters. Their
## signatures are nim-entrypoints'.

import std/envvars
import "../../dist/nim-exec-protocols/src/exec_protocols/registry"

const standinBy = "the stand-in's entries (munittest_exec_protocol_standin)"

static:
  claimNoteOwner("nim-entrypoints", "entrypoints")
  # As nim-entrypoints declares the entries a build enables: both can be
  # combined with other entry points.
  addProgramEntry("main", standinBy, combinable = true)
  addProgramEntry("tests", standinBy, combinable = true)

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
