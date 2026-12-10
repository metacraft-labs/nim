discard """
  targets: "c"
  joinable: false
"""

# A selector built under Emscripten makes no system call it cannot answer.
#
# `std/selectors` sizes a selector by `maxDescriptors()`, and `asyncdispatch`
# builds one the first time anything asks for its global dispatcher. On Linux
# `maxDescriptors` asks `getrlimit(RLIMIT_NOFILE)`; Emscripten (`--os:linux
# -d:emscripten`) implements `getrlimit` as `__syscall_prlimit64`, which it does
# not support, so every program that touched the dispatcher printed
# "warning: unsupported syscall: __syscall_prlimit64" on its standard error -
# in a browser, a `console.error` on the page's first frame. Emscripten has no
# per-process descriptor limit to ask for; its `FD_SETSIZE` is the bound.
#
# Needs `emcc` and `node` on the PATH (the Emscripten SDK); without them the
# test says so and passes, as a host without a wasm toolchain cannot run it.

import std/[assertions, os, osproc, strutils]

let emcc = findExe("emcc")
let node = findExe("node")
if emcc.len == 0 or node.len == 0:
  echo "SKIP: emcc or node is not on the PATH"
  quit 0

let here = currentSourcePath().parentDir
let lib = here.parentDir.parentDir / "lib"
let fixture = here / "mselectors_emscripten_fixture.nim"
let outDir = getTempDir() / "tselectors_emscripten_" & $getCurrentProcessId()
createDir(outDir)
let js = outDir / "fixture.js"

let build = execCmdEx(quoteShellCommand([getCurrentCompilerExe(), "c",
  "--lib:" & lib, "--hints:off", "--warnings:off",
  "--cpu:wasm32", "--os:linux", "-d:emscripten", "--mm:orc", "--threads:off",
  "--cc:clang", "--clang.exe:emcc", "--clang.linkerexe:emcc",
  "--nimcache:" & (outDir / "cache"), "-o:" & js, fixture]))
doAssert build.exitCode == 0, "the wasm32 fixture did not build:\n" & build.output

# stdout and stderr together: Emscripten writes its syscall warnings to stderr.
let run = execCmdEx(quoteShellCommand([node, js]))
doAssert run.exitCode == 0, "the fixture failed under node:\n" & run.output
doAssert "selector built" in run.output and "dispatcher built" in run.output and
  "maxDescriptors true" in run.output, run.output
doAssert "unsupported syscall" notin run.output,
  "a selector under Emscripten made a system call Emscripten does not support:\n" &
  run.output
removeDir(outDir)
echo "ok"
