## A stand-in for nim-entrypoints, used by
## `munittest_exec_protocol_linked_fixture`.
##
## Why a stand-in rather than nim-entrypoints itself: the standard library's
## test suite cannot depend on a package outside this repository. What is
## under test here is what `std/unittest` does with another component that
## owns the program's arguments: it takes that component's test filters and
## leaves its command line alone. That reads only what the stand-in
## provides: the two names `std/unittest` looks for, and the two procedures
## through which nim-entrypoints hands a test framework its filters. Their
## signatures are nim-entrypoints'.

import std/envvars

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
