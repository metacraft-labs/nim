# The program `tselectors_emscripten` builds for wasm32 with Emscripten: it
# builds a selector, the first thing `asyncdispatch`'s global dispatcher does,
# and asks `maxDescriptors`.
import std/[selectors, asyncdispatch]

let s = newSelector[int]()
echo "selector built"
s.close()
echo "maxDescriptors ", selectors.maxDescriptors() > 0 and asyncdispatch.maxDescriptors() > 0
discard getGlobalDispatcher()
echo "dispatcher built"
