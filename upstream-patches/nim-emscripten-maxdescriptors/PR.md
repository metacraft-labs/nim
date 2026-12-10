# selectors, asyncdispatch: maxDescriptors under Emscripten makes no unsupported syscall

## Summary

Under Emscripten (`--os:linux -d:emscripten`), creating a selector, or touching
`asyncdispatch`'s global dispatcher, prints

```
warning: unsupported syscall: __syscall_prlimit64
```

on standard error; in a browser, that is a `console.error`. This PR gives
`maxDescriptors` an Emscripten arm that returns `FD_SETSIZE` with no system call.

## The bug

```nim
import std/[selectors, asyncdispatch]
let s = newSelector[int]()
discard getGlobalDispatcher()
```

Built with `nim c --cpu:wasm32 --os:linux -d:emscripten --cc:clang
--clang.exe:emcc --clang.linkerexe:emcc` and run under `node`, it prints the
warning twice. `selectors.nim` chooses the `poll` backend for Emscripten (epoll
is excluded for it), and `ioselectors_poll.newSelector` sizes the selector with
`maxDescriptors()`. On Linux that template, and `asyncdispatch.maxDescriptors`,
call `getrlimit(RLIMIT_NOFILE, …)`. Emscripten's libc implements `getrlimit` as
`__syscall_prlimit64`, which it does not support: it warns and fails the call.

## The fix

Emscripten has no per-process descriptor limit to ask for. Both
`maxDescriptors` (the `selectors` template and the `asyncdispatch` proc) gain an
`elif defined(emscripten)` arm returning `FD_SETSIZE` (1024 in Emscripten's
libc), the same bound `ioselectors_select` already uses. Native targets are
unchanged.

## Test

`tests/stdlib/tselectors_emscripten.nim` builds a fixture for wasm32 with
`emcc` (a selector, both `maxDescriptors`, the global dispatcher), runs it under
`node`, and fails on any "unsupported syscall" in its output. It needs `emcc` and
`node` on the PATH and passes with a SKIP line without them, so it is inert on
CI hosts without an Emscripten SDK.

- Without the change: the test fails with the two warnings above.
- With it: the test passes.
- `tests/async/tioselectors.nim` passes natively with the change.

Measured on `devel` at the commit in `bundle.toml`, with Emscripten 4.0.21 and
Node 22.
