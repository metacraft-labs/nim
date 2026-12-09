## A stand-in for any library that puts an entry point in the program which
## can be combined with others (a command-line library's `main`, say), used
## by `tunittest_exec_protocol`: it declares that entry in the registry
## `std/unittest` shares (the distribution's vendored copy), when it is
## imported, and does nothing else. Only the declaration matters to what is
## under test: whether a test-only `std/unittest` program refuses it.

import "../../dist/nim-exec-protocols/src/exec_protocols/registry"

static:
  addProgramEntry("main", "a combinable stand-in's main " &
    "(munittest_exec_protocol_combinable)", combinable = true)
