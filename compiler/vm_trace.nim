#
#
#           The Nim Compiler
#        (c) Copyright 2024 Metacraft Labs
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## VM execution tracing for CodeTracer.
##
## This module handles all tracing operations, isolated from the main VM code.
## It writes .ct trace files using the CodeTracer trace format (CTFS).
##
## CTFS-M1 update: vm_trace is now compiled unconditionally into `bin/nim`.
## Per-run emission is gated solely by the runtime flag `--trace:<path>`
## (i.e. `optTraceVM in conf.globalOptions and conf.traceOutputPath.len > 0`);
## when the flag is absent, the call sites in vm.nim see `c.vmTracer == nil`
## and short-circuit, so the dormant cost is one nil-check per relevant op.
##
## Values and steps (trace-events.md §"Recorder Integration — Staging
## Values"):
##   * `traceStep` opens a step at the new (path, line, column) and keeps
##     it open; the step is written, as one record carrying its values,
##     when it closes.
##   * A step's values are every variable visible in its frame when it
##     closes (`StepValues` is "all variable values visible at this
##     step"): the frame's parameters, `result` and the locals whose
##     register tenure covers the step (`TCtx.procBindingSlots` /
##     `regSymTable`), read live from the frame's registers, plus the
##     globals the program has written so far, read live from
##     `TCtx.globals`. Reading the registers rather than collecting the
##     writes is what makes a value visible at every later step, shows a
##     value bound from a call's result (`let x = f()` writes the register
##     from the returning frame, where no trace site runs) and shows a
##     variable mutated in place (`s.add x`). Each variable appears once
##     per step.
##   * `traceAssignment` only notes writes: which globals have been
##     written (a local needs no note, its register is read at the step),
##     and which binding a step wrote where several visible ones share a
##     name.
##   * The next step, a recorded call or return, a raise and a catch close
##     the open step. An I/O event writes it (the event is recorded
##     against its exec index) and leaves it open; when it closes, only
##     variables that were not visible when it was written are added.
##   * A recorded call carries the callee's arguments, a recorded return
##     the callee's result. `traceEvalRoot` records the evaluation a
##     per-evaluation trace was made for (the macro, or the `static:`
##     block) as the root call; `closeVmTracer` returns every call still
##     open, then finalises the container.
##
## Variable identification (CTFS-M-Varnames update): the VM trace site
## supplies the owning proc and the target register slot. vmgen.nim
## populates `PCtx.regSymTable[(procId, slot)] -> PSym` for every user
## binding (skLet / skVar / skForVar / skResult / skParam / generic param);
## compiler temporaries (slotTempInt / slotTempFloat / slotTempStr /
## slotTempUnknown / slotTempPerm / slotTempComplex) are deliberately
## absent. `traceAssignment` consults that table:
##
##   * hit  -> emit the value under the symbol's source-level name
##             (`x`, `bar`, `result`, ...). The slot's `r<N>` synthetic
##             label never enters the trace.
##   * miss -> the slot is a temporary; skip the emit entirely. The value
##             never enters the value stream and the synthetic varname
##             never enters the interning pool.
##
## Pre-CTFS-M-Varnames the tracer minted a fresh `r<N>` for every
## assignment, which produced 1.4k-3k synthetic entries in the varname
## pool for trivial programs and made post-hoc audit impossible. The
## table-lookup gate is a single `withValue` (one hash lookup + early
## return on miss), in the same complexity class as TF-M4b's function-side
## filter.

import std/[tables, syncio, os, strutils, sets, hashes]
import msgs, options, lineinfos
import ast, renderer
import results
export results
import codetracer_trace_writer/multi_stream_writer
import codetracer_trace_writer/value_stream
import codetracer_trace_writer/call_stream
import codetracer_trace_writer/cbor
import codetracer_trace_writer/path_filter
import ../dist/checksums/src/checksums/sha2
import codetracer_trace_types
export codetracer_trace_types.EventLogKind
import vm_value_serializer
import vmdef

const builtinNimVmFilterToml* = """
[meta]
name = "builtin-nim-vm-default"
version = 1
description = "Default Nim VM tracer filter - skip stdlib"

[scope]
default_exec = "trace"

[[scope.rules]]
selector = "file:glob:**/lib/system.nim"
exec = "skip"
reason = "Skip the main system module"

[[scope.rules]]
selector = "file:glob:**/lib/system/**"
exec = "skip"
reason = "Skip Nim stdlib system/ subtree"

[[scope.rules]]
selector = "file:glob:**/lib/std/**"
exec = "skip"
reason = "Skip Nim stdlib std/ subtree"

[[scope.rules]]
selector = "file:glob:**/lib/pure/**"
exec = "skip"
reason = "Skip Nim stdlib pure/ subtree"

[[scope.rules]]
selector = "file:glob:**/lib/core/**"
exec = "skip"
reason = "Skip Nim stdlib core/ subtree"

[[scope.rules]]
selector = "file:glob:**/lib/impure/**"
exec = "skip"
reason = "Skip Nim stdlib impure/ subtree"

[[scope.rules]]
selector = "file:glob:**/lib/posix/**"
exec = "skip"
reason = "Skip Nim stdlib posix/ subtree"

[[scope.rules]]
selector = "file:glob:**/lib/windows/**"
exec = "skip"
reason = "Skip Nim stdlib windows/ subtree"

[[scope.rules]]
selector = "file:glob:**/lib/wrappers/**"
exec = "skip"
reason = "Skip Nim stdlib wrappers/ subtree"

[[scope.rules]]
selector = "file:glob:**/lib/deprecated/**"
exec = "skip"
reason = "Skip Nim stdlib deprecated/ subtree"

[[scope.rules]]
selector = "file:glob:**/lib/experimental/**"
exec = "skip"
reason = "Skip Nim stdlib experimental/ subtree"

[[scope.rules]]
selector = "file:glob:**/lib/genode/**"
exec = "skip"
reason = "Skip Nim stdlib genode/ subtree"

[[scope.rules]]
selector = "file:glob:**/lib/js/**"
exec = "skip"
reason = "Skip Nim stdlib js/ subtree"

[[scope.rules]]
selector = "file:glob:**/lib/arch/**"
exec = "skip"
reason = "Skip Nim stdlib arch/ subtree"
"""
  ## TF-M4 builtin default trace-filter (TOML).
  ##
  ## Skips the entire Nim stdlib so that the resulting trace only contains
  ## events from user code. Subsequent filter sources (auto-discovered file,
  ## env var, --trace-filter flags) override these decisions per spec § 5.

type
  ## TF-M4 sentinel for the FileIndex-keyed classification cache.
  ##
  ## We cache the classification decision in a dense seq indexed by
  ## `FileIndex.int32`. Entries take one of three states:
  ##   * `pcUnclassified` — never seen, run the classifier on first access.
  ##   * `pcSkip`         — classifier decided to skip this path.
  ##   * `pcTrace`        — classifier decided to trace; `pathId` is the
  ##                        writer-registered id.
  PathCacheKind* = enum
    pcUnclassified
    pcSkip
    pcTrace

  PathCacheEntry* = object
    kind*: PathCacheKind
    pathId*: uint64

  ## TF-M4b sentinel for the function-identity classification cache.
  ##
  ## Same shape and intent as `PathCacheEntry` but keyed by `PSym.itemId`
  ## (the compiler's stable (module, item) symbol identity). Decision is
  ## derived from the function's defining-file path via the same
  ## classifier instance used for paths — no new selector kinds.
  ##
  ## Per spec § 3 a "scope" is any recorder-identifiable unit of code:
  ## a Nim file index AND a function. TF-M4 wired the path-half;
  ## this enum/struct wires the function-half so that call_entry /
  ## call_exit events for stdlib helpers (`addInt`, `addChars`, `$`, ...)
  ## are suppressed in addition to their per-line step events.
  FuncCacheKind* = enum
    fcUnclassified
    fcSkip
    fcTrace

  FuncCacheEntry* = object
    kind*: FuncCacheKind
    functionId*: uint64

  OpenStepState* = enum
    ## Whether a step is open, and whether it has been handed to the
    ## writer yet (trace-events.md §"Recorder Integration — Staging
    ## Values").
    ossNone        ## no step open
    ossBuffered    ## a step is open and not yet handed to the writer
    ossWritten     ## a step is open and already written (an I/O event
                   ## needed its exec index); closing it amends it

  VisibleBinding* = object
    slot*: int
    sym*: PSym
    varnameId*: uint64
    typ*: PType      ## `valueType(sym)`
    startPc*: int    ## where the binding's tenure of `slot` began
    shadowed*: bool  ## a binding of the same name bound later is visible too

  VisibleSet* = object
    version*: int
    bindings*: seq[VisibleBinding]
    hasShadowed*: bool

  EncodedValue* = object
    fingerprint*: Hash
    data*: seq[byte]

  VmTracer* = object
    writer*: MultiStreamTraceWriter
    outputPath*: string                 ## destination .ct path
    lastLine*: uint32
    lastCol*: int32
      ## Column-Aware-Replay: last 1-based column the dispatch loop
      ## emitted a step for, as the dedup key's third dimension. -1
      ## means "no column ever emitted on the current (file, line)";
      ## any incoming col then breaks dedup. `int32` rather than
      ## `int16` so the sentinel `-1` is unambiguously distinct from
      ## TLineInfo's `col: int16` "unknown" marker after promotion.
    lastFileIndex*: int32
    lastPathId*: uint64                 ## position of the last step opened
    lastEmittedLine*: uint64
    lastEmittedColumn*: uint32          ## 1-based
    haveLastEmitted*: bool              ## true once a step has been opened
    openStep*: OpenStepState
    pathByFileIdx*: seq[PathCacheEntry] ## TF-M4 primary cache: FileIndex-keyed
    pathByCanonical*: Table[string, PathCacheEntry]
      ## TF-M4a secondary cache: canonical path → entry. Two FileIndexes
      ## that resolve to the same physical file share one entry, so the
      ## `paths[]` interning table contains each canonical path exactly
      ## once.
    pathByBasename*: Table[string, seq[string]]
      ## TF-M4d: lazily-built workdir basename → full path index.
      ## Populated on the first canonicalization that needs the
      ## basename probe (i.e. `expandFilename` failed and the input is a
      ## bare basename). The index is built once per tracer lifetime by
      ## walking `metadata.workdir`.
    basenameIndexBuilt*: bool
      ## TF-M4d: gate so the workdir walk runs at most once.
    funcByItemId*: Table[ItemId, FuncCacheEntry]
      ## TF-M4b function-identity cache. Keyed by `PSym.itemId`
      ## (a (module, item) pair, see compiler/astdef.nim). A `Table`
      ## rather than a dense seq because `PSym.id`'s int form is
      ## `(module shl 24) + item`, which is too sparse for a seq
      ## (stdlib pulls in ~100 modules and the high bits push the id
      ## space into the billions). The per-call hot path is therefore
      ## a single hash lookup — still O(1), still single-read.
    functions*: Table[string, uint64]   ## name → functionId (TF-M4-era fallback)
    typeNames*: Table[string, uint64]   ## type name → typeId
    varnameIds*: Table[ItemId, uint64]
      ## CTFS-M-Varnames: cache of `PSym.itemId -> varnameId` for
      ## user-binding symbols already registered with the writer. Keeps the
      ## hot path to one hash lookup (`regSymTable`) + one cache hit
      ## (`varnameIds`) for repeat assignments to the same variable; only
      ## the first assignment to each binding pays for the writer-side
      ## interning-table registration.
    ctx*: PCtx
      ## The VM whose frames the steps are in: its binding tables name the
      ## registers a step's values are read from, and its globals hold
      ## the globals' values. Set by `traceStep`; cleared on close.
    stepFrame*: PStackFrame
      ## The frame the open step executes in, and `stepPc` the last
      ## instruction it executed there: the step's values are read from
      ## this frame's registers when it closes.
    stepPc*: int
    writtenVarnames*: seq[uint64]
      ## The variables an `ossWritten` step was written with; closing it
      ## adds only the others, so a variable appears once per step.
    globalsSeen*: seq[PSym]
      ## Globals the program has written, in first-write order. They are
      ## visible at every later step.
    globalsSeenIds*: HashSet[ItemId]
    stepWrites*: seq[ItemId]
      ## Bindings written since the open step opened (or, with no step
      ## open, since the last one closed), in write order. Where several
      ## visible bindings share a name, the step shows the one it wrote.
    visibleAt*: Table[(ItemId, int), VisibleSet]
      ## The bindings visible at an instruction of a proc, resolved once
      ## per (proc, pc) while the VM's binding tables stay unchanged
      ## (`TCtx.regSymVersion`): a loop's steps reuse the resolution.
    encodedBySym*: Table[ItemId, EncodedValue]
      ## The last value each binding was recorded with, by a fingerprint
      ## of its contents: a value unchanged since the last step is not
      ## serialized again.
    depth*: int
    config*: ConfigRef
    filter*: Classifier                 ## TF-M4: cross-language trace filter
    compileTimeDepth*: int
      ## CTFS-M-CompileTimeFilter: number of nested compile-time-evaluation
      ## scopes currently active. The Nim VM is reused for both runtime
      ## script execution (`nim e` script body, mode `emRepl`) and
      ## compile-time evaluation (`static:` blocks, `{.compileTime.}` proc
      ## bodies, macro/template expansion — modes `emStaticStmt`,
      ## `emStaticExpr`, `emConst`, `emOptimize`). The trace is meant to
      ## describe runtime behaviour only, so emission must be suppressed
      ## while this counter is positive. The counter is incremented by
      ## `enterCompileTime` (called from vm.nim immediately before
      ## `rawExecute` for compile-time eval) and decremented by
      ## `leaveCompileTime` immediately after. Using a counter rather than
      ## a bool defends against any future nesting of compile-time scopes
      ## without changing the hook-side check.

proc enterCompileTime*(tracer: var VmTracer) {.inline.} =
  ## CTFS-M-CompileTimeFilter: mark the tracer as currently executing a
  ## compile-time evaluation scope. Called from vm.nim immediately before
  ## any `rawExecute` invocation whose `c.mode` is not `emRepl`
  ## (i.e. evalConstExprAux for static:/const/{.compileTime.} init, and
  ## evalMacroCall for macro bodies). Paired one-for-one with
  ## `leaveCompileTime`.
  inc tracer.compileTimeDepth

proc leaveCompileTime*(tracer: var VmTracer) {.inline.} =
  ## CTFS-M-CompileTimeFilter: pop the compile-time scope. Defends
  ## against caller-side imbalance by clamping at zero rather than
  ## decrementing below it — silent underflow would falsely re-enable
  ## trace emission in a subsequent compile-time scope.
  if tracer.compileTimeDepth > 0:
    dec tracer.compileTimeDepth

proc inCompileTimeContext*(tracer: VmTracer): bool {.inline.} =
  ## CTFS-M-CompileTimeFilter: true when the VM is currently executing
  ## code that runs at compile time. Each trace hook calls this first and
  ## short-circuits when the answer is true, so the trace contains only
  ## the runtime behaviour of the program under trace.
  tracer.compileTimeDepth > 0

proc isBareBasename(p: string): bool {.inline.} =
  ## True when `p` has no path separators — i.e. it's a bare basename
  ## like `tscriptcompiletime.nims` rather than `tests/vm/...nims`.
  for ch in p:
    if ch == DirSep or ch == AltSep:
      return false
  true

proc buildBasenameIndex(tracer: var VmTracer) =
  ## TF-M4d: walk the workdir once and build a basename → seq[fullPath]
  ## index used by `canonicalizePath` to resolve a bare basename to a
  ## real on-disk file. We skip directories that are unlikely to contain
  ## user-relevant Nim source (build caches, VCS metadata, vendored
  ## submodule trees) so the walk cost stays bounded even on
  ## monorepo-scale workdirs.
  ##
  ## The index is only consulted from the OSError fallback in
  ## `canonicalizePath` — the normal `expandFilename` hot path never
  ## touches it.
  tracer.basenameIndexBuilt = true
  let workdir = tracer.writer.metadata.workdir
  if workdir.len == 0 or not dirExists(workdir):
    return
  const skipDirs = [
    "nimcache", ".git", ".hg", ".svn", ".repo", "build", "dist", "bin",
    "node_modules", ".cargo", "target", ".direnv", "result"]
  for entry in walkDirRec(workdir, yieldFilter = {pcFile}, followFilter = {pcDir},
                          relative = false):
    # `walkDirRec` doesn't expose per-directory pruning, so we filter
    # post-hoc: if any path segment matches a known build-artifact dir,
    # skip the entry. This is best-effort — the index is a probe, not a
    # source of truth.
    let rel = entry.relativePath(workdir)
    var skip = false
    for seg in rel.split({DirSep, AltSep}):
      if seg in skipDirs:
        skip = true
        break
    if skip:
      continue
    let ext = entry.splitFile.ext
    # Only index source-like files. The basename probe exists for the
    # compiler's pseudo-path fallback where the basename refers to a
    # Nim source — broadening to all files would blow up the index on
    # binary-heavy workdirs without buying anything.
    if ext != ".nim" and ext != ".nims" and ext != ".cfg":
      continue
    let base = entry.extractFilename
    if base notin tracer.pathByBasename:
      tracer.pathByBasename[base] = @[entry]
    else:
      tracer.pathByBasename[base].add(entry)

proc canonicalizePath(tracer: var VmTracer, p: string): string =
  ## TF-M4a: produce a stable canonical form for path deduplication.
  ##
  ## Two FileIndexes that point at the same physical file (e.g. one
  ## resolved relative to the cwd, another resolved against an absolute
  ## include path) should produce equal strings here. For files that
  ## exist on disk we use `expandFilename` (calls `realpath(3)` /
  ## `GetFullPathName`, which resolves symlinks and case). For
  ## pseudo-paths or files the compiler synthesised that don't actually
  ## exist (the OSError fallback inside the compiler's own
  ## `fileInfoIdx`), we fall back to a syntactic
  ## `absolutePath` + `normalizedPath`. Either way the result is used
  ## consistently as both the classify input and the writer's path
  ## interning key.
  ##
  ## TF-M4d: when `expandFilename` fails and `p` is a bare basename
  ## (e.g. `tscriptcompiletime.nims`), the syntactic fallback resolves
  ## against cwd and yields `<cwd>/<basename>` — which differs from the
  ## workdir-relative form `<cwd>/<subdir>/<basename>` when the file
  ## actually lives in a subdirectory. Both forms then collide as two
  ## distinct `paths[]` entries pointing at the same physical file.
  ## We close the gap with two probes before falling through:
  ##
  ##   1. Scan already-registered canonical paths for a unique
  ##      basename match. Cheap (table walk) and catches the common
  ##      case where the workdir-relative form was registered first.
  ##   2. Walk the workdir tree once (lazy + cached) for a basename
  ##      match. Used when the basename arrives before any of its
  ##      sibling forms.
  ##
  ## Either probe yields a result only if exactly one match is found;
  ## ambiguous matches fall through to the cwd-absolute behaviour to
  ## avoid silently picking the wrong file.
  if p.len == 0:
    return p
  try:
    return expandFilename(p)
  except OSError:
    discard
  # `expandFilename` failed (file not on disk under that name). Before
  # giving up to the cwd-absolute syntactic form, see if `p` is a bare
  # basename we can map to a real file inside the workdir.
  if isBareBasename(p):
    # Probe (1): already-known canonical paths.
    var matches: seq[string] = @[]
    for canon in tracer.pathByCanonical.keys:
      if canon.extractFilename == p:
        matches.add(canon)
    if matches.len == 1:
      return matches[0]
    if matches.len == 0:
      # Probe (2): workdir basename index (lazy build).
      if not tracer.basenameIndexBuilt:
        tracer.buildBasenameIndex()
      if p in tracer.pathByBasename:
        let hits = tracer.pathByBasename[p]
        if hits.len == 1:
          return hits[0]
        # Multiple matches → ambiguous; fall through to the cwd
        # fallback rather than silently picking one.
  try:
    result = absolutePath(p).normalizedPath()
  except OSError, ValueError:
    # Fall back to the input; classify/register will still treat it as
    # a single (uncanonicalized) entry rather than crash.
    result = p

proc shouldSkipPath(tracer: var VmTracer, fileIndex: int32): bool =
  ## TF-M5-Prep-2 (Blocker 1): non-registering counterpart of
  ## `ensurePath`. Used by `traceAssignment` (and any other emit site
  ## that needs to know "would this path be filtered" without forcing
  ## the writer to allocate a paths[] entry for it).
  ##
  ## Returns `true` if the classifier decided to skip this file, or
  ## the FileIndex is invalid. Returns `false` when the path is
  ## tracedeable — the caller is free to emit. Mutates only the
  ## classification caches (`pathByFileIdx`, `pathByCanonical`); does
  ## not touch the writer's interning table. A subsequent
  ## `ensurePath` for the same FileIndex will register the path then.
  ##
  ## Hot-path budget: one array deref on a cached FileIndex (the same
  ## O(1) primary-cache hit `ensurePath` enjoys). Cold path performs
  ## the same canonicalize + classify as `ensurePath` but stops
  ## before `registerPath`.
  if fileIndex < 0:
    return true
  let idx = int(fileIndex)
  if idx < tracer.pathByFileIdx.len:
    let entry = tracer.pathByFileIdx[idx]
    case entry.kind
    of pcSkip:
      return true
    of pcTrace:
      return false
    of pcUnclassified: discard
  else:
    tracer.pathByFileIdx.setLen(idx + 1)

  # Cold path: classify against the same composed Classifier the rest
  # of the tracer consults. Only mutate the SKIP side of the cache —
  # we deliberately do NOT call writer.registerPath, because doing so
  # would pollute the paths[] interning table with files we never
  # emit a step for.
  let rawPath = toFullPath(tracer.config, FileIndex(fileIndex))
  let canonical = canonicalizePath(tracer, rawPath)

  if canonical in tracer.pathByCanonical:
    let cached = tracer.pathByCanonical[canonical]
    tracer.pathByFileIdx[idx] = cached
    return cached.kind == pcSkip

  let decision = classify(tracer.filter, canonical)
  if decision.exec == eaSkip:
    let entry = PathCacheEntry(kind: pcSkip, pathId: 0)
    tracer.pathByFileIdx[idx] = entry
    tracer.pathByCanonical[canonical] = entry
    return true

  # Decision is `trace`, but we don't register here — the next
  # `ensurePath` call (e.g. from traceStep) will do that, and we
  # leave the primary cache as Unclassified so registration runs
  # exactly once. The classification work we did is still useful via
  # the secondary cache (`pathByCanonical`) — `ensurePath` will hit
  # it on its second probe.
  return false

proc computeLineLengths(path: string): seq[uint32] =
  ## Column-Aware-Replay: read `path` once and compute the addressable
  ## column count for every line. Returned table is 0-indexed (line 1
  ## sits at index 0) and matches the format-spec's per-line `length`
  ## field semantics (raw byte count of the line, NOT including the
  ## trailing newline, with `+1` headroom so column = length still maps
  ## to the position immediately after the last source character —
  ## that's where an end-of-line cursor sits).
  ##
  ## Returns an empty seq when the file is unreadable or empty. The
  ## writer's `registerPath` then treats it as "no per-line data
  ## available" and column-aware GLI math falls back to none(uint32)
  ## for that file (reader.lineLength returns none).
  result = @[]
  if path.len == 0 or not fileExists(path):
    return
  var content: string = ""
  try:
    content = readFile(path)
  except IOError, OSError:
    return
  # Walk byte-by-byte. We deliberately stay byte-aware rather than
  # rune-aware: the writer's lineLengths and the reader's
  # `decodeGlobalPositionIndex` both work in bytes, which matches the
  # parser's `tok.col = bufpos - lineStart` (also bytes). Mixing rune
  # and byte counts here would surface as ghost columns in the trace.
  var lineLen: uint32 = 0
  for ch in content:
    if ch == '\n':
      # +1 makes "column == length" a legal "just past the last
      # character" cursor position, matching the writer's contract
      # that `registerStep` lands at column 1 and column advances up
      # to `length` are addressable.
      result.add(lineLen + 1)
      lineLen = 0
    elif ch == '\r':
      # CRLF: don't count the carriage return; the matching newline
      # follows and closes the line.
      discard
    else:
      lineLen += 1
  # Trailing partial line (no terminating newline).
  if lineLen > 0:
    result.add(lineLen + 1)

proc ensurePath(tracer: var VmTracer, fileIndex: int32,
                skip: var bool): uint64 =
  ## TF-M4a: two-level path cache.
  ##
  ## Primary cache (`pathByFileIdx`): a dense seq indexed by
  ## `FileIndex.int32`, identical to TF-M4. Per spec § 6 the hot path is
  ## one array deref — no hashes, no repeated classification.
  ##
  ## Secondary cache (`pathByCanonical`): keyed by the canonicalized
  ## absolute+normalized path. On a primary miss we canonicalize and
  ## consult the secondary cache; if the same physical file was already
  ## seen under a different FileIndex, we reuse its entry (decision and
  ## pathId) and propagate it into the primary cache so subsequent hits
  ## for that FileIndex are O(1) and so the writer's `paths[]` table
  ## contains each canonical path exactly once.
  ##
  ## Sets `skip = true` if the classifier decided to skip this path or
  ## if the index is invalid; in that case the returned pathId is
  ## meaningless. Otherwise returns the registered pathId (which may
  ## legitimately be 0 since the interning table is 0-indexed).
  skip = false
  if fileIndex < 0:
    skip = true
    return 0
  let idx = int(fileIndex)
  if idx < tracer.pathByFileIdx.len:
    let entry = tracer.pathByFileIdx[idx]
    case entry.kind
    of pcSkip:
      skip = true
      return 0
    of pcTrace:
      return entry.pathId
    of pcUnclassified: discard  # fall through to classify
  else:
    tracer.pathByFileIdx.setLen(idx + 1)

  # First encounter for this FileIndex: canonicalize and consult the
  # secondary cache before doing any classify/register work.
  let rawPath = toFullPath(tracer.config, FileIndex(fileIndex))
  let canonical = canonicalizePath(tracer, rawPath)

  if canonical in tracer.pathByCanonical:
    let cached = tracer.pathByCanonical[canonical]
    tracer.pathByFileIdx[idx] = cached
    if cached.kind == pcSkip:
      skip = true
      return 0
    return cached.pathId

  # Genuinely new canonical path — classify and (if traced) register it.
  let decision = classify(tracer.filter, canonical)
  if decision.exec == eaSkip:
    let entry = PathCacheEntry(kind: pcSkip, pathId: 0)
    tracer.pathByFileIdx[idx] = entry
    tracer.pathByCanonical[canonical] = entry
    skip = true
    return 0

  # Column-Aware-Replay: pre-read the source file to populate the
  # writer's per-line length table. `registerPath` only sees the
  # supplied `lineLengths` once — there is no late-update API — so
  # we compute it eagerly on first contact rather than incrementally.
  # When the file is unreadable (synthesised pseudo-paths, packaged
  # stdlib that lives outside the workdir, ...) the helper returns
  # @[] and the writer falls back to the legacy DefaultLinesPerFile
  # GLI scheme for that single path.
  let lineLengths = computeLineLengths(canonical)
  let res = tracer.writer.registerPath(canonical, lineLengths)
  if res.isErr:
    # Path registration failed; cache as skip in both tables to avoid
    # retrying.
    let entry = PathCacheEntry(kind: pcSkip, pathId: 0)
    tracer.pathByFileIdx[idx] = entry
    tracer.pathByCanonical[canonical] = entry
    skip = true
    return 0

  let pathId = res.get()
  let entry = PathCacheEntry(kind: pcTrace, pathId: pathId)
  tracer.pathByFileIdx[idx] = entry
  tracer.pathByCanonical[canonical] = entry
  return pathId

proc ensureFunction(tracer: var VmTracer, name: string): uint64 =
  ## Register a function name if not already registered, return its functionId.
  if name in tracer.functions:
    return tracer.functions[name]

  let res = tracer.writer.registerFunction(name)
  if res.isErr:
    tracer.functions[name] = 0
    return 0

  let funcId = res.get()
  tracer.functions[name] = funcId
  return funcId

proc displayNameForVarname*(name: string): string =
  ## CTFS-M-GensymDisplay: strip Nim's `\`gensymNN` hygiene suffix from a
  ## varname before it enters the trace's varname interning pool.
  ##
  ## Background: when a template/macro body binds a local (e.g.
  ## ``template log(msg) = let line = msg``), the compiler renames the
  ## binding to ``line\`gensymNN`` to avoid identifier collisions across
  ## expansions. The renamed string lives on `PSym.name.s`. The C / cpp /
  ## js backends never expose this suffix to user-facing artefacts — it's
  ## a compiler-internal mechanism — and the .ct trace should match.
  ##
  ## Why this is safe re: varname identity: `traceAssignment` keys the
  ## per-symbol varname cache by `sym.itemId`, so two distinct gensym'd
  ## symbols stay distinct in `varnameIds` even when they normalize to
  ## the same display string. The writer's interning table dedupes by
  ## string, so two distinct PSyms whose stripped names collide will
  ## share one varnameId in the pool — acceptable because at the source
  ## level they ARE the same name (the local `line` in template `log`),
  ## just reinstantiated per expansion, and trace consumers disambiguate
  ## via the surrounding call context.
  ##
  ## Edge case: a user-written identifier literally named ``foo\`gensym42``
  ## (legal only via `quote do:` shenanigans) would be normalized to
  ## `foo`. Treat this as a documented hygiene-display contract rather
  ## than a bug — internal gensym uniqueness is preserved upstream of the
  ## display string.
  let idx = name.find("`gensym")
  if idx >= 0:
    return name[0 ..< idx]
  return name

proc functionNameForTrace*(prc: PSym, config: ConfigRef = nil): string =
  ## CTFS-M-Generics / CTFS-M-OOP: compose an instantiation-aware
  ## function name.
  ##
  ## For ordinary (non-generic, non-method) procs this returns the bare
  ## source-level name (`prc.name.s`) — identical to the pre-Generics
  ## behaviour, so existing snapshots stay byte-stable.
  ##
  ## For generic *instantiations* (`sfFromGeneric in prc.flags`) we
  ## suffix the bare name with the resolved parameter and return types
  ## in the form `name(param1, param2, ...) -> ret`. Two different
  ## instantiations of the same generic — say `f[int]` and `f[string]`
  ## — therefore produce distinct entries in the trace's `functions[]`
  ## table, matching the "the trace shows what happens at runtime"
  ## principle: at runtime they really are different procedures with
  ## different code and different behaviour.
  ##
  ## We use parameter / return types (not the original generic type
  ## arguments) because:
  ##   * After `seminst.generateInstance` the proc's
  ##     `ast[genericParamsPos]` is reset to `emptyNode` — the resolved
  ##     generic args are no longer reachable from the PSym without the
  ##     `ModuleGraph` instance cache, which the tracer does not have
  ##     access to.
  ##   * The proc's resolved signature (`prc.typ`) fully distinguishes
  ##     all observable instantiations: two `sfFromGeneric` PSyms whose
  ##     signatures coincide describe code paths that behave identically
  ##     at the VM level, so collapsing them into one function entry
  ##     would still be correct from a "what happens at runtime"
  ##     standpoint.
  ##
  ## Edge case: parameterless generics (e.g. `proc g[T](): T`)
  ## instantiate with a return-type-only suffix — `g() -> int`,
  ## `g() -> string`.
  ##
  ## CTFS-M-OOP: for methods (`prc.kind == skMethod`, identified by Nim
  ## with the `method` keyword) we suffix the bare name with the
  ## *dispatch type* — the type of the first parameter — in the form
  ## `name[DispatchType]`. The dispatch type is what makes one concrete
  ## method body distinguishable from another in a vtable lookup: at
  ## runtime, two methods sharing a base name but defined on different
  ## object types (e.g. `method sound(d: Dog)` vs `method sound(c: Cat)`)
  ## execute different code, and the trace should reflect that. The
  ## suffix uses the bracketed form rather than the resolved-signature
  ## form used for generics, both to mirror Nim's at-call-site convention
  ## (`pet.sound`) and to keep method entries visually distinct from
  ## generic-instantiation entries in the trace UI. Dispatcher procs
  ## generated by `cgmeth.createDispatcher` carry `sfDispatcher`
  ## alongside `skMethod`; we surface them as `name[dispatch]` so the
  ## trace shows the indirection layer before each concrete-method
  ## entry. A method that is also a generic instantiation (uncommon but
  ## legal — `method m[T](x: First[T])`) goes through the
  ## `sfFromGeneric` branch first because the resolved signature already
  ## captures the dispatch type as parameter 1.
  ##
  ## CTFS-M-Closures: anonymous closures synthesised from a `proc(...) =`
  ## lambda land in the trace as `:anonymous` (the canonical name
  ## minted by `semexprs.semProcAux` via `idents.idAnon`). Two distinct
  ## lambdas in the same program therefore collapse onto one functionId,
  ## which is unhelpful — the user sees only "some anonymous proc was
  ## called", not which one. We rewrite the bare `:anonymous` to
  ## `<anon>@<file>:<line>`, anchored at the lambda's *definition* site
  ## (`prc.info`). Two lambdas defined on different source lines now get
  ## distinct names, the call-side reader can jump directly to the
  ## defining line, and the angle-bracketed form keeps the entry
  ## visually distinct from named procs in the trace UI.
  if prc == nil:
    return ""
  let base =
    if prc.name == nil: ""
    else: prc.name.s
  if prc.typ == nil:
    return base
  if sfFromGeneric in prc.flags:
    # Walk resolved parameter types via `paramTypes` (skips the return
    # type at index 0). `typeToString` with the default `preferName`
    # produces compact, deterministic output (`int`, `string`,
    # `seq[int]`, …) and is the same renderer Nim's own diagnostics
    # use, so the suffix matches what a user would write at the call
    # site.
    var params = ""
    for i, paramType in prc.typ.paramTypes:
      if i > FirstParamAt: params.add(", ")
      params.add(typeToString(paramType))
    let ret =
      if prc.typ.returnType != nil: typeToString(prc.typ.returnType)
      else: ""
    result = base & "(" & params & ")"
    if ret.len > 0:
      result.add(" -> ")
      result.add(ret)
    return
  if prc.kind == skMethod:
    # Methods carry the dispatch type as their first parameter (Nim
    # forbids `method foo(): T` without an object parameter; sem
    # enforces `hasObjParam`). `firstParamType` returns that type
    # directly; we render it with `typeToString` for compact, stable
    # output (`Dog`, `Cat`, `Animal`). If the dispatcher is invoked
    # before any concrete method (the `sfDispatcher` copy created by
    # `cgmeth.createDispatcher`), the first-param type is the *base*
    # type of the method bucket — the trace shows e.g. `sound[Animal]`
    # for the dispatcher entry and `sound[Dog]` / `sound[Cat]` for the
    # concrete-method entries reached through it.
    let firstParam = prc.typ.firstParamType
    if firstParam != nil:
      result = base & "[" & typeToString(firstParam) & "]"
      return
  # CTFS-M-Closures: rename `:anonymous` lambdas to `<anon>@file:line`
  # using the proc's defining-site `info`. We only rewrite the
  # canonical anonymous marker — named local procs (which can still
  # capture state and become closures) keep their source-level names.
  # When a ConfigRef is available we use the *basename* of the
  # defining file so the entry stays compact and readable in the trace
  # UI (`<anon>@adder.nim:3`); without a config we fall back to just
  # the line number (`<anon>@:3`). Two anonymous procs defined on
  # different source lines get distinct functionIds either way.
  if base == ":anonymous" and prc.info.fileIndex.int32 >= 0:
    let line = prc.info.line
    var loc: string
    if config != nil:
      let full = toFullPath(config, prc.info.fileIndex)
      let (_, name, ext) = splitFile(full)
      loc = name & ext & ":" & $line
    else:
      loc = ":" & $line
    result = "<anon>@" & loc
    return
  result = base

proc ensureFunctionForSym(tracer: var VmTracer, prc: PSym,
                          skip: var bool): uint64 =
  ## TF-M4b: function-side counterpart of `ensurePath`.
  ##
  ## Classifies the function by its defining-file path (the file where
  ## the function's source resides, i.e. `prc.info.fileIndex`) using the
  ## same `Classifier` instance that `ensurePath` consults. Functions
  ## whose defining file is filtered (e.g. `lib/system/arithmetics.nim`)
  ## get `skip = true`; their call_entry / call_exit events must not be
  ## emitted.
  ##
  ## The classification is cached in `funcByItemId`, keyed by
  ## `PSym.itemId`. Subsequent lookups for the same function symbol are
  ## a single Table read — no canonicalization, no classify call, no
  ## function registration.
  ##
  ## On `skip = true` the returned uint64 is meaningless (callers must
  ## not register a Call/Return event using it).
  skip = false
  if prc == nil:
    # Defensive: a nil prc means we have no symbol to classify. Treat
    # as skip — the caller can't legitimately emit an entry/exit for a
    # nameless function.
    skip = true
    return 0

  let key = prc.itemId
  tracer.funcByItemId.withValue(key, entryPtr):
    case entryPtr[].kind
    of fcSkip:
      skip = true
      return 0
    of fcTrace:
      return entryPtr[].functionId
    of fcUnclassified:
      # Cache shouldn't contain Unclassified entries — they're transient
      # placeholders, never written. Fall through and (re)classify.
      discard

  # First encounter for this PSym: derive the defining-file path,
  # classify against the shared filter, and register the function name
  # only if the decision is `trace`.
  let fileIdx = prc.info.fileIndex
  if int32(fileIdx) < 0:
    # No defining file (synthesised symbol, compiler-internal). Be
    # conservative: skip — symbol's provenance is unknown, can't claim
    # it's user code.
    let entry = FuncCacheEntry(kind: fcSkip, functionId: 0)
    tracer.funcByItemId[key] = entry
    skip = true
    return 0

  let rawPath = toFullPath(tracer.config, fileIdx)
  let canonical = canonicalizePath(tracer, rawPath)
  let decision = classify(tracer.filter, canonical)
  if decision.exec == eaSkip:
    let entry = FuncCacheEntry(kind: fcSkip, functionId: 0)
    tracer.funcByItemId[key] = entry
    skip = true
    return 0

  # Decision is `trace`: register the function name in the writer's
  # interning table. We reuse `ensureFunction(name)` so that overloads
  # sharing a name collapse into one functionId (same as pre-M4b
  # behaviour); the M4b distinction is purely the *filter gate*, not
  # the interning policy.
  #
  # CTFS-M-Generics: for generic instantiations, `functionNameForTrace`
  # returns a name that incorporates the resolved signature
  # (`f(int) -> int`, `f(string) -> string`, …) so `f[int]` and
  # `f[string]` produce distinct functionIds. Non-generic procs still
  # register under the bare `prc.name.s` — byte-stable for existing
  # snapshots.
  let funcId = tracer.ensureFunction(functionNameForTrace(prc, tracer.config))
  let entry = FuncCacheEntry(kind: fcTrace, functionId: funcId)
  tracer.funcByItemId[key] = entry
  return funcId

proc ensureTypeName(tracer: var VmTracer, name: string): uint64 =
  ## Register a type name in the interning table, returning its typeId.
  if name.len == 0:
    return 0
  if name in tracer.typeNames:
    return tracer.typeNames[name]
  let res = tracer.writer.registerType(name)
  if res.isErr:
    tracer.typeNames[name] = 0
    return 0
  let tid = res.get()
  tracer.typeNames[name] = tid
  return tid

proc encodeValue(v: ValueRecord): seq[byte] =
  ## CBOR-encode a ValueRecord for storage in the value stream.
  ## Initialise CborEncoder by hand (rather than via its `init` template)
  ## because the compiler is built with `--experimental:strictDefs` and
  ## `--warningAsError:Uninit`, which trips on `init`'s partial-result
  ## construction.
  var enc = CborEncoder(buf: newSeqOfCap[byte](256))
  enc.encodeCborValueRecord(v)
  enc.getBytes()

proc objectTypeName(t: PType): string =
  ## CTFS-M-ExceptionTypeRefinement: extract the user-visible name of a
  ## nominal type (typically an object or distinct), looking through
  ## `tyAlias` / `tyGenericInst` / `tyGenericBody` wrappers so e.g.
  ## `tyRef IndexDefect` resolves to `"IndexDefect"` rather than the
  ## generic instantiation's anonymous wrapper.
  if t == nil:
    return ""
  let resolved = t.skipTypes({tyAlias, tyGenericInst, tyGenericBody})
  if resolved != nil and resolved.sym != nil:
    return resolved.sym.name.s
  if t.sym != nil:
    return t.sym.name.s
  return ""

proc typeNameForReg(reg: TFullReg, typ: PType): string =
  ## Pick a reasonable type name for interning. Prefers the explicit `typ`,
  ## falls back to the register kind, finally an empty string.
  if typ != nil:
    if isNimNodeType(typ):
      return "NimNode"
    let resolved = typ.skipTypes({tyAlias, tyGenericInst})
    case resolved.kind
    of tyBool: return "bool"
    of tyChar: return "char"
    of tyString: return "string"
    of tyCstring: return "cstring"
    of tyInt..tyInt64: return "int"
    of tyUInt..tyUInt64: return "uint"
    of tyFloat..tyFloat128: return "float"
    of tyEnum: return "enum"
    of tyRef:
      # CTFS-M-ExceptionTypeRefinement: `except T as e:` binds `e` with
      # type `ref T`. Render the underlying object's name so debugger UIs
      # can show `ref IndexDefect` instead of the generic `node` fallback.
      let elem = resolved.elementType
      let inner = objectTypeName(elem)
      if inner.len > 0: return "ref " & inner
      return "ref"
    of tyPtr:
      let elem = resolved.elementType
      let inner = objectTypeName(elem)
      if inner.len > 0: return "ptr " & inner
      return "ptr"
    of tyObject, tyDistinct:
      let name = objectTypeName(resolved)
      if name.len > 0: return name
    else: discard
  case reg.kind
  of rkInt: return "int"
  of rkFloat: return "float"
  of rkNode: return "node"
  of rkNone: return "none"
  of rkRegisterAddr, rkNodeAddr: return "address"

proc varnameIdFor(tracer: var VmTracer, sym: PSym): uint64 =
  ## The interned varname of `sym`, registered on first use.
  ##
  ## CTFS-M-GensymDisplay: the displayed varname drops Nim's
  ## ``\`gensymNN`` hygiene suffix. The cache is keyed by `sym.itemId`, so
  ## distinct gensym'd symbols stay distinct here even when their display
  ## strings collide in the writer's interning pool.
  let key = sym.itemId
  tracer.varnameIds.withValue(key, idPtr):
    return idPtr[]
  let varRes = tracer.writer.registerVarname(displayNameForVarname(sym.name.s))
  result =
    if varRes.isErr: 0'u64
    else: varRes.get()
  tracer.varnameIds[key] = result

proc stampTypeId(value: var ValueRecord, typeId: uint64) =
  ## StepValues stores (varname, CBOR value), not VariableValue.typeId.
  ## The reader reconstructs the type ID from this top-level CBOR field.
  let encodedTypeId = TypeId(typeId)
  case value.kind
  of vrkInt: value.intTypeId = encodedTypeId
  of vrkFloat: value.floatTypeId = encodedTypeId
  of vrkBool: value.boolTypeId = encodedTypeId
  of vrkString: value.strTypeId = encodedTypeId
  of vrkSequence: value.seqTypeId = encodedTypeId
  of vrkTuple: value.tupleTypeId = encodedTypeId
  of vrkStruct: value.structTypeId = encodedTypeId
  of vrkVariant: value.variantTypeId = encodedTypeId
  of vrkReference: value.refTypeId = encodedTypeId
  of vrkRaw: value.rawTypeId = encodedTypeId
  of vrkError: value.errorTypeId = encodedTypeId
  of vrkNone: value.noneTypeId = encodedTypeId
  of vrkBigInt: value.bigIntTypeId = encodedTypeId
  of vrkChar: value.charTypeId = encodedTypeId
  of vrkSet: value.setTypeId = encodedTypeId
  of vrkEnum: value.enumTypeId = encodedTypeId
  of vrkCell, vrkValueRef: discard # These wire variants carry no type ID.

proc valueType(sym: PSym): PType =
  ## The type a binding's value is rendered with: its declared type,
  ## without the `var` / `lent` / `sink` / `static` wrapper the value
  ## itself does not carry.
  if sym == nil or sym.typ == nil:
    return nil
  result = sym.typ
  while result != nil:
    if result.kind in {tyVar, tyLent, tySink, tyAlias} or
        (result.kind == tyStatic and result.hasElementType):
      result = result.elementType
    else:
      break

proc shownReg(reg: TFullReg): TFullReg =
  ## What a register holding an address is recorded as: the value it
  ## points to when that value is a scalar (a `var int` parameter, say).
  ## An aggregate behind an address (a `var seq` parameter) stays an
  ## address, as before: it is recorded under its own name in the frame
  ## that owns it, and copying it into every step of every callee would
  ## multiply the trace by the aggregate's size.
  result = reg
  case reg.kind
  of rkRegisterAddr:
    if reg.regAddr != nil:
      let target = reg.regAddr[]
      if target.kind in {rkInt, rkFloat} or
          (target.kind == rkNode and target.node != nil and
           target.node.kind in {nkCharLit..nkNilLit}):
        result = target
  of rkNodeAddr:
    if reg.nodeAddr != nil and reg.nodeAddr[] != nil and
        reg.nodeAddr[].kind in {nkCharLit..nkNilLit}:
      result = TFullReg(kind: rkNode, node: reg.nodeAddr[])
  else: discard

proc encodeRegValue(tracer: var VmTracer, reg: TFullReg,
                    typ: PType): seq[byte] =
  ## The CBOR value of a register as the trace records it. A register
  ## holding an address (a `var` parameter, a view) is recorded as the
  ## value it points to.
  var value: ValueRecord
  let shown = shownReg(reg)
  let astTypeId =
    if isNimNodeType(typ): TypeId(tracer.ensureTypeName("NimNode"))
    else: NoneTypeId
  value = serializeVmValue(shown, typ, astTypeId)
  stampTypeId(value, tracer.ensureTypeName(typeNameForReg(shown, typ)))
  encodeValue(value)

proc encodeNodeValue(tracer: var VmTracer, node: PNode,
                     typ: PType): seq[byte] =
  encodeRegValue(tracer, TFullReg(kind: rkNode, node: node), typ)

proc frameProcId(frame: PStackFrame): ItemId {.inline.} =
  ## Key of the frame's proc in the VM's binding tables (vmgen's
  ## `procIdForRegSymTable`): top-level code and `evalConstExprAux` root
  ## frames (compiled via `genExpr` with `c.prc.sym == nil`) have no proc.
  if frame != nil and frame.prc != nil and not frame.isExprFrame:
    frame.prc.itemId
  else:
    ItemId(module: 0, item: 0)

proc fingerprintNode(h: var Hash, n: PNode, budget: var int) =
  ## Mix everything the serializer reads from `n` into `h`. `budget` caps
  ## the walk (cyclic or very large graphs); at zero the fingerprint is
  ## not trusted (see `fingerprintReg`).
  if budget <= 0:
    return
  dec budget
  if n == nil:
    h = h !& 0
    return
  h = h !& ord(n.kind) !& cast[int](n.typ) !& cast[int](n.flags)
  case n.kind
  of nkCharLit..nkUInt64Lit: h = h !& int(n.intVal)
  of nkFloatLit..nkFloat128Lit: h = h !& hash(n.floatVal)
  of nkStrLit..nkTripleStrLit: h = h !& hash(n.strVal)
  of nkSym: h = h !& cast[int](n.sym)
  of nkIdent: h = h !& cast[int](n.ident)
  of nkEmpty, nkNilLit, nkType, nkCommentStmt: discard
  else:
    h = h !& n.len
    for i in 0 ..< n.len:
      fingerprintNode(h, n[i], budget)

proc fingerprintReg(reg: TFullReg, typ: PType, ok: var bool): Hash =
  ## A hash of what `encodeRegValue` reads from `reg`. `ok` is false when
  ## the value is too large to fingerprint cheaply; it is then encoded
  ## every time.
  var h: Hash = cast[int](typ)
  let shown = shownReg(reg)
  h = h !& ord(shown.kind)
  ok = true
  case shown.kind
  of rkInt: h = h !& int(shown.intVal)
  of rkFloat: h = h !& hash(shown.floatVal)
  of rkNode:
    var budget = 4096
    fingerprintNode(h, shown.node, budget)
    ok = budget > 0
  of rkNone, rkRegisterAddr, rkNodeAddr:
    discard  # recorded as a constant: none, or `<address>`
  !$h

proc encodeBinding(tracer: var VmTracer, sym: PSym, typ: PType,
                   reg: TFullReg): seq[byte] =
  ## `encodeRegValue` for binding `sym` of value type `typ`, reusing the
  ## bytes it was last recorded with when its contents are unchanged.
  var ok = false
  let fp = fingerprintReg(reg, typ, ok)
  if ok:
    tracer.encodedBySym.withValue(sym.itemId, cached):
      if cached.fingerprint == fp:
        return cached.data
  result = tracer.encodeRegValue(reg, typ)
  if ok:
    tracer.encodedBySym[sym.itemId] = EncodedValue(fingerprint: fp, data: result)

proc visibleBindings(tracer: var VmTracer, c: PCtx, pid: ItemId,
                     pc: int): ptr VisibleSet =
  ## The bindings of proc `pid` visible at instruction `pc`, excluding the
  ## compiler's own bindings and filtered code's. Where several share a
  ## name, all are listed and each but the one bound last is `shadowed`.
  let key = (pid, pc)
  tracer.visibleAt.withValue(key, vs):
    if vs.version == c.regSymVersion:
      return vs
  var set = VisibleSet(version: c.regSymVersion)
  c.procBindingSlots.withValue(pid, slots):
    for slot in slots[]:
      var owner: PSym = nil
      var ownerStart = 0
      c.regSymTable.withValue((pid, slot), owners):
        for i in countdown(owners[].high, 0):
          let o = owners[][i]
          if o.startPc <= pc and pc < o.endPc:
            owner = o.sym
            ownerStart = o.startPc
            break
      if owner == nil or owner.name.s.endsWith(":type"):
        # `prefix:type` and the like are the compiler's own bindings (the
        # hidden generic parameter of a `static[T]` parameter): not
        # variables of the program.
        continue
      if shouldSkipPath(tracer, int32(owner.info.fileIndex)):
        continue
      let vid = tracer.varnameIdFor(owner)
      var shadowed = false
      for b in set.bindings.mitems:
        if b.varnameId == vid:
          set.hasShadowed = true
          if b.startPc > ownerStart: shadowed = true
          else: b.shadowed = true
      set.bindings.add VisibleBinding(slot: slot, sym: owner, varnameId: vid,
        typ: valueType(owner), startPc: ownerStart, shadowed: shadowed)
  tracer.visibleAt[key] = set
  result = addr tracer.visibleAt[key]

proc lastWrite(tracer: VmTracer, sym: PSym): int =
  ## Position of `sym`'s last write in `stepWrites`, -1 when not written.
  for i in countdown(tracer.stepWrites.high, 0):
    if tracer.stepWrites[i] == sym.itemId:
      return i
  -1

proc snapshotValues(tracer: var VmTracer): seq[VariableValue] =
  ## Every variable visible at the open step, with its current value: the
  ## globals written so far, then the bindings of the step's frame whose
  ## register tenure covers the last instruction the step executed.
  ##
  ## A variable appears once. Where several visible bindings share a name
  ## (a shadowing `let`, the compiler's `:tmp`s, a template's hidden
  ## globals), the step shows the one it wrote, else the one bound last; a
  ## local hides a global of the same name. A register holding an
  ## aggregate's address, which is recorded as `<address>`, is shown only
  ## on a step that wrote it: as a value it says nothing, and the
  ## aggregate shows under its own name in the frame that owns it.
  result = @[]
  let c = tracer.ctx
  if c == nil:
    return
  var globalWrite: seq[int] = @[]
  for g in tracer.globalsSeen:
    let idx = g.position - 1
    if idx >= 0 and c.globals != nil and idx < c.globals.len:
      let vid = tracer.varnameIdFor(g)
      let written = tracer.lastWrite(g)
      var at = -1
      for i in 0 ..< result.len:
        if result[i].varnameId == vid:
          at = i
          break
      if at >= 0 and globalWrite[at] > written:
        continue  # the step wrote the other global of this name
      let data = tracer.encodeBinding(g, valueType(g),
        TFullReg(kind: rkNode, node: c.globals[idx]))
      if at >= 0:
        result[at].data = data
        globalWrite[at] = written
      else:
        result.add(VariableValue(varnameId: vid, data: data))
        globalWrite.add written
  let nGlobals = result.len
  let frame = tracer.stepFrame
  if frame == nil:
    return
  let visible = tracer.visibleBindings(c, frameProcId(frame), tracer.stepPc)
  for b in visible.bindings:
    if b.slot >= frame.slots.len:
      continue
    if b.shadowed:
      # Shown only when the step wrote it and wrote no binding of the
      # same name after it.
      let w = tracer.lastWrite(b.sym)
      if w < 0:
        continue
      var later = false
      for o in visible.bindings:
        if o.varnameId == b.varnameId and o.sym != b.sym and
            tracer.lastWrite(o.sym) > w:
          later = true
          break
      if later:
        continue
    elif visible.hasShadowed:
      # The binding bound last yields to a same-name one the step wrote.
      var yields = false
      let w = tracer.lastWrite(b.sym)
      for o in visible.bindings:
        if o.varnameId == b.varnameId and o.sym != b.sym and
            tracer.lastWrite(o.sym) > w:
          yields = true
          break
      if yields:
        continue
    let reg = frame.slots[b.slot]
    if reg.kind == rkNone:
      continue  # not given a value yet
    if reg.kind in {rkRegisterAddr, rkNodeAddr} and
        shownReg(reg).kind in {rkRegisterAddr, rkNodeAddr} and
        tracer.lastWrite(b.sym) < 0:
      continue
    let data = tracer.encodeBinding(b.sym, b.typ, reg)
    var replaced = false
    for i in 0 ..< nGlobals:
      if result[i].varnameId == b.varnameId:
        result[i].data = data
        replaced = true
        break
    if not replaced:
      result.add(VariableValue(varnameId: b.varnameId, data: data))

proc closeOpenStep(tracer: var VmTracer) =
  ## Close the open step, giving it every variable visible in its frame.
  ## A step closes at the next step, call, return, raise or catch, and at
  ## the end of the recording (trace-events.md §"Recorder Integration —
  ## Staging Values"). With no step open there is nothing to do: the
  ## values are read from the frame, so the next step shows them.
  ##
  ## Writer errors are swallowed in the same shape as the rest of the
  ## tracer: they cannot be surfaced to the executing VM.
  case tracer.openStep
  of ossNone:
    discard
  of ossBuffered:
    let res = tracer.writer.registerStepWithColumn(tracer.lastPathId,
      tracer.lastEmittedLine, int64(tracer.lastEmittedColumn) - 1'i64,
      snapshotValues(tracer))
    if res.isErr:
      discard
    tracer.stepWrites.setLen(0)
    tracer.openStep = ossNone
  of ossWritten:
    # The record holds the values the step had when it was written; add
    # the variables that became visible since. A variable already written
    # keeps its earlier value here (one value per variable per step); the
    # next step shows its new one.
    var added: seq[VariableValue] = @[]
    for v in snapshotValues(tracer):
      if v.varnameId notin tracer.writtenVarnames:
        added.add(v)
    if added.len > 0:
      discard tracer.writer.amendLastStepValues(added)
    tracer.writtenVarnames.setLen(0)
    tracer.stepWrites.setLen(0)
    tracer.openStep = ossNone

proc writeOpenStep(tracer: var VmTracer) =
  ## Hand the open step to the writer now, keeping it open: an I/O event
  ## is recorded against the current exec index, so the step must exist
  ## before it.
  if tracer.openStep == ossBuffered:
    let values = snapshotValues(tracer)
    tracer.writtenVarnames.setLen(0)
    for v in values:
      tracer.writtenVarnames.add(v.varnameId)
    let res = tracer.writer.registerStepWithColumn(tracer.lastPathId,
      tracer.lastEmittedLine, int64(tracer.lastEmittedColumn) - 1'i64,
      values)
    if res.isErr:
      discard
    tracer.openStep = ossWritten

proc returnAllOpenCalls(tracer: var VmTracer) =
  ## End of the recording: return every call still open (the root call
  ## of a `static:` block, which ends without a `return`, and calls an
  ## exception unwound), so each call's range ends at the last step.
  while tracer.depth > 0:
    closeOpenStep(tracer)
    discard tracer.writer.registerReturn(@[])
    dec tracer.depth

proc finishStagedValues(tracer: var VmTracer) =
  ## End of the recording: close the open step without adding a step
  ## (§"Where the recording ends with values still staged").
  closeOpenStep(tracer)
  returnAllOpenCalls(tracer)

proc findAutoFilter*(scriptPath: string): string =
  ## TF-M4: walk upward from `scriptPath`'s directory looking for a
  ## `.codetracer/trace-filter.toml`. Returns the absolute path on the first
  ## hit, or "" if none is found.
  if scriptPath.len == 0:
    return ""
  var dir = ""
  try:
    let abs =
      if isAbsolute(scriptPath): scriptPath
      else: absolutePath(scriptPath)
    dir = parentDir(abs)
  except OSError:
    return ""
  except ValueError:
    return ""
  while dir.len > 0:
    let candidate = dir / ".codetracer" / "trace-filter.toml"
    if fileExists(candidate):
      return candidate
    let parent = parentDir(dir)
    if parent == dir:
      break
    dir = parent
  return ""

proc parseEnvFilterPaths*(envValue: string): seq[string] =
  ## TF-M4: parse `CODETRACER_TRACE_FILTER` — `::`-separated path list.
  ## Empty entries are skipped.
  result = @[]
  if envValue.len == 0:
    return
  var i = 0
  while i < envValue.len:
    let nextSep = envValue.find("::", i)
    if nextSep < 0:
      let part = envValue[i ..< envValue.len].strip()
      if part.len > 0:
        result.add(part)
      break
    let part = envValue[i ..< nextSep].strip()
    if part.len > 0:
      result.add(part)
    i = nextSep + 2

type
  ComposedClassifier* = object
    ## TF-M5-Prep-2 (Blocker 2): the loaded classifier plus the
    ## provenance chain (path + content sha256) for every source that
    ## contributed rules, in composition order. The provenance feeds
    ## the writer's `setFilterProvenance` so that meta.dat carries the
    ## `FlagHasTraceFilterProvenance` bit and the post-trace JSON
    ## materializer surfaces `metadata.trace_filter.filters[]` per
    ## Trace-Filters.md § 7.
    classifier*: Classifier
    provenance*: seq[FilterProvenance]

proc filterDigest(data: string): array[32, byte] =
  ## Compute SHA-256 of `data` and return the raw 32-byte digest in the
  ## shape the meta.dat writer expects. Uses the bundled
  ## `dist/checksums` module — the same SHA-2 implementation the
  ## compiler already pulls in for ccgtypes/modulegraphs.
  var digest: array[32, byte] = default(array[32, byte])
  let raw = secureHash(Sha_256, data)  # returns array[32, char]
  for i in 0 ..< 32:
    digest[i] = byte(raw[i])
  digest

proc makeProvenance(path: string, content: string): FilterProvenance =
  ## Build one provenance entry: `path` is either a real filter file
  ## path or a sentinel like `<inline:builtin-default>`; `content` is
  ## the literal source bytes whose digest we record.
  FilterProvenance(path: path, sha256: filterDigest(content))

proc loadComposedClassifier*(
    config: ConfigRef, scriptPath: string): Result[ComposedClassifier, string] =
  ## TF-M4: build the per-tracer Classifier from the four-layer composition
  ## defined in `Trace-Filters.md` § 5:
  ##   1. builtin default      (always)
  ##   2. auto-discovered file (`.codetracer/trace-filter.toml`, unless
  ##                            `--no-auto-filter` was passed)
  ##   3. env var               (`CODETRACER_TRACE_FILTER`, `::`-separated)
  ##   4. CLI flags             (`--trace-filter:<path>`, repeatable)
  ## Later sources override earlier ones rule-by-rule per the library's
  ## last-match-wins semantics.
  ##
  ## TF-M5-Prep-2 (Blocker 2): the returned `ComposedClassifier` now
  ## also carries a `provenance: seq[FilterProvenance]` recording each
  ## contributing source (`<inline:builtin-default>` for the embedded
  ## default; absolute file paths for the on-disk sources) together
  ## with the SHA-256 of its source bytes, in the same composition
  ## order the rules were merged. The caller wires this to the writer
  ## via `setFilterProvenance` so meta.dat records the chain (TF-M7).

  var provenance: seq[FilterProvenance] = @[]

  # Layer 1: builtin default. Parsing failure is a programmer bug — surface
  # it loudly rather than silently shipping an unfiltered trace.
  let builtinRes = compileFiltersInline(
    builtinNimVmFilterToml, "<inline:builtin-default>")
  if builtinRes.isErr:
    return err("BUG: builtin trace filter failed to parse: " & builtinRes.error)
  var classifier = builtinRes.get()
  provenance.add(makeProvenance(
    "<inline:builtin-default>", builtinNimVmFilterToml))

  # Layer 2: auto-discovery, unless suppressed.
  if config != nil and not config.noAutoFilter:
    let autoPath = findAutoFilter(scriptPath)
    if autoPath.len > 0:
      let r = compileFilters(@[autoPath])
      if r.isErr:
        return err(r.error)
      let extra = r.get()
      for rule in extra.rules:
        classifier.rules.add(rule)
      classifier.sources.add(autoPath)
      for w in extra.warnings:
        classifier.warnings.add(w)
      classifier.defaultExec = extra.defaultExec
      # Provenance: hash the on-disk bytes. A read failure here would
      # already have failed compileFilters above, so the readFile is
      # best-effort — if it raises now, fall back to an empty digest
      # rather than abort the whole tracer.
      var content = ""
      try:
        content = readFile(autoPath)
      except IOError, OSError:
        content = ""
      provenance.add(makeProvenance(autoPath, content))

  # Layer 3: env var.
  let envPaths = parseEnvFilterPaths(getEnv("CODETRACER_TRACE_FILTER"))
  if envPaths.len > 0:
    let r = compileFilters(envPaths)
    if r.isErr:
      return err(r.error)
    let extra = r.get()
    for rule in extra.rules:
      classifier.rules.add(rule)
    for s in extra.sources:
      classifier.sources.add(s)
    for w in extra.warnings:
      classifier.warnings.add(w)
    classifier.defaultExec = extra.defaultExec
    for p in envPaths:
      var content = ""
      try:
        content = readFile(p)
      except IOError, OSError:
        content = ""
      provenance.add(makeProvenance(p, content))

  # Layer 4: CLI flag(s).
  if config != nil and config.traceFilterPaths.len > 0:
    let r = compileFilters(config.traceFilterPaths)
    if r.isErr:
      return err(r.error)
    let extra = r.get()
    for rule in extra.rules:
      classifier.rules.add(rule)
    for s in extra.sources:
      classifier.sources.add(s)
    for w in extra.warnings:
      classifier.warnings.add(w)
    classifier.defaultExec = extra.defaultExec
    for p in config.traceFilterPaths:
      var content = ""
      try:
        content = readFile(p)
      except IOError, OSError:
        content = ""
      provenance.add(makeProvenance(p, content))

  ok(ComposedClassifier(classifier: classifier, provenance: provenance))

proc initVmTracer*(outputPath: string, scriptPath: string,
                   config: ConfigRef): Result[ptr VmTracer, string] =
  ## Create a new VmTracer. Returns a heap-allocated pointer suitable
  ## for storing in TCtx.vmTracer.
  let writerRes = initMultiStreamWriter(outputPath, scriptPath)
  if writerRes.isErr:
    return err("failed to create trace writer: " & writerRes.error)

  let filterRes = loadComposedClassifier(config, scriptPath)
  if filterRes.isErr:
    # Don't leak the half-built writer.
    var w = writerRes.get()
    w.closeCtfs()
    return err("failed to compile trace filters: " & filterRes.error)
  let composed = filterRes.get()

  var tracer = cast[ptr VmTracer](alloc0(sizeof(VmTracer)))
  tracer[] = VmTracer(
    writer: writerRes.get(),
    outputPath: outputPath,
    lastLine: 0,
    lastCol: -1,
    lastFileIndex: -1,
    lastPathId: 0,
    lastEmittedLine: 0,
    lastEmittedColumn: 0,
    haveLastEmitted: false,
    openStep: ossNone,
    pathByFileIdx: @[],
    pathByCanonical: initTable[string, PathCacheEntry](),
    pathByBasename: initTable[string, seq[string]](),
    basenameIndexBuilt: false,
    funcByItemId: initTable[ItemId, FuncCacheEntry](),
    functions: initTable[string, uint64](),
    typeNames: initTable[string, uint64](),
    varnameIds: initTable[ItemId, uint64](),
    stepPc: -1,
    writtenVarnames: @[],
    globalsSeen: @[],
    globalsSeenIds: initHashSet[ItemId](),
    depth: 0,
    config: config,
    filter: composed.classifier,
    compileTimeDepth: 0,
  )

  template setupOrFail(call: untyped, what: string) =
    let setupRes = call
    if setupRes.isErr:
      tracer.writer.closeCtfs()
      dealloc(tracer)
      return err("failed to " & what & ": " & setupRes.error)

  # Column-Aware-Replay: opt the writer into column-aware step
  # encoding *before* any path / step is registered. This sets bit 4
  # of `meta.dat`'s flag word at close time, switches `registerPath`
  # to the extended record format that carries per-line length
  # tables, and lets `registerStepWithColumn` place each step at its
  # column within a line. The Nim VM tracer always
  # opts in: column data is cheap on this side (it's already in
  # every TLineInfo via the parser), and traces consumed by
  # CodeTracer's replay UI expect column-aware navigation.
  setupOrFail(tracer.writer.enableColumnAwareSteps(),
              "enable column-aware steps")

  # M-capability-flags: the Nim VM tracer carries the full
  # ``(line, column)`` pair from every TLineInfo, so the per-step
  # column is a real statement-start (not a synthetic line marker).
  # Advertise both capability bits so the GUI exposes its M6
  # Alt+click per-column breakpoint affordance and its sub-statement
  # step-over / step-in / step-out controls.  Spec:
  # ``codetracer-trace-format-spec/internal-files.md`` §
  # "Column-Aware Capability Flags".
  setupOrFail(tracer.writer.enableColumnBreakpointsSupport(),
              "advertise column breakpoints")
  setupOrFail(tracer.writer.enableColumnMotionsSupport(),
              "advertise column motions")

  # TF-M5-Prep-2 (Blocker 2): hand the composed provenance chain to
  # the writer so meta.dat carries the `FlagHasTraceFilterProvenance`
  # bit and the post-trace materializer surfaces
  # `metadata.trace_filter.filters[]` per Trace-Filters.md § 7. We
  # pass `recordEvenIfEmpty = true` so the bit is also set on the
  # vanishingly rare path where the chain is empty — the spec uses
  # the bit to distinguish "did not record" from "recorded an empty
  # chain", and the Nim VM tracer always at least loads the embedded
  # builtin default, so this branch is mainly defensive.
  setupOrFail(tracer.writer.setFilterProvenance(composed.provenance,
                                                recordEvenIfEmpty = true),
              "record the trace-filter provenance")

  # TF-M4a: populate `metadata.workdir` so the materializer's
  # `FullOpts(stripPaths: true)` can substitute `<workdir>` into paths
  # rooted in the user's project directory. `initMultiStreamWriter`
  # leaves `workdir` empty, which silently turned `--strip-paths` into
  # a no-op. The current working directory at tracer-init time is the
  # most reliable cross-platform signal for "where the user's code
  # lives" — `nim e --trace:<path>` is conventionally invoked from a
  # project root.
  try:
    tracer.writer.metadata.workdir = getCurrentDir()
  except OSError:
    # Leave workdir empty; the materializer will simply not strip paths
    # rather than crash. This is the same observable behaviour as
    # pre-TF-M4a.
    discard
  ok(tracer)

proc traceStep*(tracer: var VmTracer, info: TLineInfo, c: PCtx = nil,
                frame: PStackFrame = nil, pc = -1) =
  ## Emit a Step event if the source position (file, line, col) changed
  ## since the last step. This avoids flooding on instructions that map
  ## to the same source position.
  ##
  ## Column-Aware-Replay: dedup is now three-dimensional. The dispatch
  ## loop fires this hook per opcode, and a single user source line
  ## typically generates many opcodes; pre-extension we collapsed all
  ## of them into one step per line. With column-aware mode, we collapse
  ## only opcodes that share the same parser column too — so three
  ## semicolon-separated statements on one line (`var a = 1; var b = 2;
  ## var c = 3`) surface as three distinct steps, one per `var` token's
  ## column. When the column dimension is "unknown" (TLineInfo.col == -1,
  ## set by `unknownLineInfo`) we fall back to one-step-per-line dedup
  ## so synthesised opcodes don't accidentally break dedup with a
  ## spurious "column 0" tag.
  ##
  ## `c`, `frame` and `pc` are the VM, frame and instruction about to
  ## execute: a step's values are read from its frame's registers when it
  ## closes, at the last instruction it executed.
  # CTFS-M-CompileTimeFilter: drop all step emission while the VM is
  # inside a compile-time evaluation scope (static:, {.compileTime.}
  # proc bodies, macro/template body execution). The trace records
  # runtime behaviour only.
  if inCompileTimeContext(tracer):
    return
  if c != nil and tracer.ctx != c:
    tracer.ctx = c
  template stillInOpenStep() =
    # The instruction belongs to the open step: it is the last one the
    # step executed so far, so the step's bindings are looked up there.
    if frame != nil and frame == tracer.stepFrame and
        tracer.openStep != ossNone:
      tracer.stepPc = pc
  let fileIdx = int32(info.fileIndex)
  let line = info.line

  # Skip unknown/invalid line info
  if fileIdx < 0 or line == 0:
    stillInOpenStep()
    return

  # Column-Aware-Replay: convert the parser's 0-based column (or -1 for
  # "unknown") to the trace format's 1-based addressable column.
  # `info.col` is `int16`; we promote to `int32` so the unknown sentinel
  # (-1) survives unambiguously. `col1 = 1` means "first character on
  # the line".
  let col1: int32 =
    if info.col < 0: -1
    else: int32(info.col) + 1

  # Only emit on (file, line, col) change. When `col1` is "unknown"
  # we degrade to (file, line) dedup so that we don't emit a noisy
  # extra step for every synthesised opcode that landed at
  # `unknownLineInfo` after a real one.
  if fileIdx == tracer.lastFileIndex and line == tracer.lastLine:
    if col1 < 0 or col1 == tracer.lastCol:
      stillInOpenStep()
      return

  tracer.lastLine = line
  tracer.lastFileIndex = fileIdx
  tracer.lastCol = col1

  var skip = false
  let pathId = tracer.ensurePath(fileIdx, skip)
  # TF-M4: if the classifier said skip (or registration failed), drop the
  # step itself so we don't anchor phantom events on filtered code. The
  # open step stays open: filtered code is not a step, so it does not
  # close one.
  if skip:
    return

  # Column-Aware-Replay: every position is ONE step at its (line, column),
  # written through `registerStepWithColumn`. A column move is never a
  # separate `DeltaColumn` nudge: a nudge is not a logical step, so a
  # value beside one is unreachable from every step, and a line step at
  # column 1 followed by a nudge puts a step where the program never was
  # (the indentation of the line). The writer picks the encoding by the
  # normative rule (trace-events.md §"Encoding Rules").
  let targetCol: uint32 =
    if col1 > 0: uint32(col1) else: 1'u32
  if tracer.openStep != ossNone and tracer.lastPathId == pathId and
      tracer.lastEmittedLine == uint64(line) and
      tracer.lastEmittedColumn == targetCol:
    # Still at the open step's position: no new step.
    stillInOpenStep()
    return
  closeOpenStep(tracer)
  if frame != nil:
    tracer.stepFrame = frame
    tracer.stepPc = pc
  tracer.lastPathId = pathId
  tracer.lastEmittedLine = uint64(line)
  tracer.lastEmittedColumn = targetCol
  tracer.haveLastEmitted = true
  tracer.openStep = ossBuffered

proc callArgs(tracer: var VmTracer, prc: PSym,
              args: openArray[TFullReg]): seq[CallArg] =
  ## One call argument per formal parameter of `prc`, in declaration
  ## order: `args[i]` is the value passed for the (i+1)-th parameter.
  result = @[]
  if prc == nil or prc.typ == nil or prc.typ.n == nil:
    return
  let formals = prc.typ.n
  for i in 1 ..< formals.len:
    if i - 1 >= args.len:
      break
    if formals[i].kind != nkSym:
      continue
    let param = formals[i].sym
    if param.name.s.endsWith(":type"):
      continue
    let reg = args[i - 1]
    if reg.kind == rkNone:
      continue
    result.add(CallArg(varnameId: tracer.varnameIdFor(param),
                       value: tracer.encodeRegValue(reg, valueType(param))))

proc traceCall*(tracer: var VmTracer, prc: PSym, info: TLineInfo,
                envNode: PNode = nil, args: openArray[TFullReg] = []) =
  ## Emit a Call event.
  ##
  ## TF-M4b: gated on the function-side trace filter. If the callee's
  ## defining-file path is filtered (e.g. it lives in `lib/system/**`),
  ## no Call event is recorded and `tracer.depth` is left unchanged.
  ## The matching `traceReturn` at the return site re-classifies the
  ## same `PSym` (single Table lookup, populated by this call) and
  ## also no-ops, preserving symmetry between entry and exit.
  ##
  ## A recorded call closes the open step (trace-events.md §"Recorder
  ## Integration — Staging Values"); a filtered call records nothing and
  ## leaves it open.
  ##
  ## CTFS-M-Closures: when `envNode` is non-nil the call is a closure
  ## invocation (`opcIndCall` with an `nkTupleConstr` callee). We
  ## serialize the captured environment as a single `:env` CallArg so
  ## that the trace's `call_entry.args[]` exposes the lexical state the
  ## closure carries — without it the closure body appears to run from
  ## thin air. The env's PNode is the second slot of the closure tuple
  ## (`regs[rb].node[1]`), produced by `transf`'s lambdalifting pass;
  ## it walks through the existing `serializeNode` exactly like any
  ## other aggregate value, so cyclic-ref protection, the depth cap,
  ## and the M-ComplexTypes structural shape all carry over for free.
  ##
  ## `args` are the values passed for the callee's parameters, in order;
  ## each becomes a call argument named after its parameter.
  if inCompileTimeContext(tracer):
    return
  var skip = false
  let funcId = tracer.ensureFunctionForSym(prc, skip)
  if skip:
    return
  closeOpenStep(tracer)
  var args = callArgs(tracer, prc, args)
  if envNode != nil and envNode.kind != nkNilLit:
    # The env varname is conventionally `:env` (the same name the
    # lambdalifting pass uses for the hidden parameter). We intern it
    # once via the writer's name pool and reuse the id for every
    # closure call thereafter.
    let envVarRes = tracer.writer.registerVarname(":env")
    let envVarId: uint64 =
      if envVarRes.isErr: 0'u64
      else: envVarRes.get()
    var seen = initHashSet[uint64]()
    let envVal = serializeNode(envNode, envNode.typ, 0, seen)
    args.add(CallArg(varnameId: envVarId, value: encodeValue(envVal)))
  let res = tracer.writer.registerCall(funcId, args)
  if res.isErr:
    discard
  tracer.depth += 1

proc traceReturn*(tracer: var VmTracer, prc: PSym,
                  resultReg: TFullReg = TFullReg(kind: rkNone)) =
  ## Emit a Return event.
  ##
  ## TF-M4b: symmetric with `traceCall`. We re-classify the returning
  ## function via the same `ensureFunctionForSym` cache; on a filter
  ## skip we emit nothing and leave `tracer.depth` unchanged so it
  ## stays balanced with the suppressed entry.
  # CTFS-M-CompileTimeFilter: suppress Return events that match a
  # suppressed Call. Same gate as traceCall — same effect on depth.
  if inCompileTimeContext(tracer):
    return
  var skip = false
  discard tracer.ensureFunctionForSym(prc, skip)
  if skip:
    return
  closeOpenStep(tracer)
  if tracer.depth > 0:
    tracer.depth -= 1
  # `resultReg` is the returning frame's `result`; a proc without one
  # returns the void marker (an empty seq).
  var retVal: seq[byte] = @[]
  if resultReg.kind != rkNone and prc != nil and prc.typ != nil and
      prc.typ.returnType != nil and not isEmptyType(prc.typ.returnType):
    retVal = tracer.encodeRegValue(resultReg, prc.typ.returnType)
  let res = tracer.writer.registerReturn(retVal)
  if res.isErr:
    discard

proc traceRaise*(tracer: var VmTracer, info: TLineInfo,
                 exceptionTypeName: string, message: string = "") =
  ## CTFS-M3: emit a `sekRaise` event in the execution stream at the raise
  ## site.
  ##
  ## Called from `opcRaise` at runtime, AFTER the dispatch-loop's
  ## `traceStep` has emitted a step for the raise statement's source line.
  ## The sekRaise event itself carries no GLI delta; its source-line
  ## context is inherited from the preceding step (which the materializer
  ## resolves via `stepAbsoluteGlobalLineIndex`). The marker exists so
  ## post-trace tooling can distinguish a control-flow raise transition
  ## from an ordinary line step.
  ##
  ## The raise closes the open step, which receives the values staged
  ## while it was open; the marker's own value record stays empty.
  ##
  ## TF-M4 filter gate: if the raise occurs in code whose path was
  ## classified `skip`, we don't have a useful pathId to anchor the
  ## marker to; we still emit the marker (no path is required) but the
  ## preceding `traceStep` call would have early-returned, so no GLI
  ## context is available. Treat this as a tracer-internal short-circuit:
  ## skip the marker too rather than write an event with stale GLI.
  # CTFS-M-CompileTimeFilter: a raise inside compile-time code
  # (e.g. a doAssert in a macro body that fires during expansion) is
  # not a runtime event. The matching traceStep was suppressed, so
  # emitting sekRaise would leave a marker with no anchoring step.
  if inCompileTimeContext(tracer):
    return
  let fileIdx = int32(info.fileIndex)
  if fileIdx < 0 or info.line == 0:
    return
  var skip = false
  discard tracer.ensurePath(fileIdx, skip)
  if skip:
    return

  closeOpenStep(tracer)

  let typeId =
    if exceptionTypeName.len > 0: tracer.ensureTypeName(exceptionTypeName)
    else: 0'u64
  let msgBytes = cast[seq[byte]](message)
  let res = tracer.writer.registerRaise(typeId, msgBytes)
  if res.isErr:
    discard

proc traceCatch*(tracer: var VmTracer, info: TLineInfo,
                 exceptionTypeName: string, c: PCtx = nil,
                 frame: PStackFrame = nil, pc = -1) =
  ## CTFS-M3: emit a `sekCatch` event at the handler-entry site.
  ##
  ## Called from `opcRaise` after the matching handler has been found and
  ## just before `pc` is advanced into the handler body. The `info`
  ## argument is the source position of the matched `except` clause
  ## header (i.e. the line of the `except` keyword) — extracted from the
  ## TLineInfo recorded against the first `opcExcept` of that branch
  ## during codegen.
  ##
  ## Unlike the raise site, the handler-entry line is NOT visited by any
  ## opcode at execution time (`opcExcept` is "never executed", and the
  ## first opcode of the handler body sits on the body's own source line
  ## — line 17 in the canonical try/except/echo example). So we first
  ## emit a normal `traceStep` at the handler's line to update GLI to
  ## the right value, then the sekCatch marker, then control returns to
  ## the dispatch loop which picks up the body's first opcode.
  ##
  ## A stepping debugger walking the execution-order event sequence
  ## therefore sees: …raise(15) → catch(16) → body(17)… , in increasing
  ## source order, with no backwards jumps.
  # CTFS-M-CompileTimeFilter: same rationale as traceRaise — a catch
  # inside compile-time code has no runtime story to tell.
  if inCompileTimeContext(tracer):
    return
  let fileIdx = int32(info.fileIndex)
  if fileIdx < 0 or info.line == 0:
    return

  # Drive the line cursor to the handler-entry line so the sekCatch
  # marker (which carries no GLI itself) materialises at line 16. The
  # underlying `traceStep` honours the same filter / dedup rules as a
  # normal line transition, so an except-handler in filtered code is
  # silently skipped, matching the behaviour at the raise site above.
  traceStep(tracer, info, c, frame, pc)

  # `traceStep` may have early-returned (filtered path). In that case
  # `lastFileIndex` was still updated above the filter gate, but no
  # `registerStep` ran — the writer has no GLI context for this catch.
  # Re-derive the skip decision and bail without emitting the marker.
  var skip = false
  discard tracer.ensurePath(fileIdx, skip)
  if skip:
    return

  closeOpenStep(tracer)
  let typeId =
    if exceptionTypeName.len > 0: tracer.ensureTypeName(exceptionTypeName)
    else: 0'u64
  let res = tracer.writer.registerCatch(typeId)
  if res.isErr:
    discard

proc traceAssignment*(tracer: var VmTracer, sym: PSym, reg: TFullReg,
                      info: TLineInfo, typ: PType = nil,
                      isGlobal = false) =
  ## Note a write by a register-writing opcode.
  ##
  ## A step's values are read when it closes (see the module header), so a
  ## write is only noted: in `stepWrites`, which decides between visible
  ## bindings of one name, and, for a global (written through an address,
  ## so not found from the frame), in `globalsSeen`: its first write makes
  ## it visible at every later step.
  ##
  ## CTFS-M-Varnames: `sym` is the source-level binding written, or `nil`
  ## when the target is a compiler temporary, which never enters the trace.
  ## `reg`, `info` and `typ` are the written value, the writing opcode's
  ## position and the binding's type; the value is read again at the step.
  ## `isGlobal` says `sym` is stored in `TCtx.globals`: the flag `sfGlobal`
  ## does not, a top-level `for` variable carries it and lives in a
  ## register.
  discard reg
  discard info
  discard typ
  # CTFS-M-CompileTimeFilter: nothing is recorded during compile-time
  # evaluation.
  if inCompileTimeContext(tracer):
    return
  if sym == nil:
    return
  if tracer.stepWrites.len < 256:
    tracer.stepWrites.add sym.itemId
  if not isGlobal or sym.position <= 0:
    return
  # TF-M5-Prep-2 (Blocker 1): filter by the symbol's *defining-file* path,
  # not the currently-executing instruction's path, so a stdlib global
  # written by stdlib code the VM executes stays out of the trace.
  if shouldSkipPath(tracer, int32(sym.info.fileIndex)):
    return
  if not tracer.globalsSeenIds.containsOrIncl(sym.itemId):
    tracer.globalsSeen.add(sym)

proc traceEvalRoot*(tracer: var VmTracer, c: PCtx, frame: PStackFrame,
                    evaluated: PSym, info: TLineInfo) =
  ## Record the evaluation a per-evaluation trace is made for as its root
  ## call, before the first step: the macro `evaluated` with the arguments
  ## of `frame` (its parameters' registers), or, when `evaluated` is nil,
  ## the `static:` block at `info`, under the name `static`. Calls the
  ## evaluation makes are its children. The macro's own `return` ends the
  ## root call; a `static:` block's is ended by `closeVmTracer`.
  if inCompileTimeContext(tracer):
    return
  tracer.ctx = c
  var funcId = 0'u64
  var args: seq[CallArg] = @[]
  if evaluated != nil:
    var skip = false
    funcId = tracer.ensureFunctionForSym(evaluated, skip)
    if skip:
      return
    if frame != nil and frame.slots.len > 1:
      args = callArgs(tracer, evaluated,
                      frame.slots.toOpenArray(1, frame.slots.high))
  else:
    const name = "static"
    if name in tracer.functions:
      funcId = tracer.functions[name]
    else:
      var path = ""
      if int32(info.fileIndex) >= 0:
        path = canonicalizePath(tracer, toFullPath(tracer.config, info.fileIndex))
      let res = tracer.writer.registerFunctionAt(path, uint64(max(int(info.line), 1)), name)
      funcId = if res.isErr: 0'u64 else: res.get()
      tracer.functions[name] = funcId
  closeOpenStep(tracer)
  if tracer.writer.registerCall(funcId, args).isOk:
    tracer.depth += 1

proc traceIO*(tracer: var VmTracer, kind: EventLogKind, info: TLineInfo,
              payload: string) =
  ## CTFS-M-IO: emit an IO event into the trace's io_event stream.
  ##
  ## Hooked from:
  ##   * `opcEcho` in vm.nim — `kind = elkWrite`, `payload` = the joined
  ##     argument string with a trailing newline (matching what
  ##     `msgWriteln` actually writes).
  ##   * NimScript callbacks in scriptconfig.nim (`rawExec`, `removeDir`,
  ##     `removeFile`, `createDir`, `setCurrentDir`, `moveFile`,
  ##     `moveDir`, `copyFile`, `copyDir`, `putEnv`, `delEnv`) —
  ##     `kind = elkReadFile`, `payload` = a short human-readable
  ##     description of the operation ("exec: <cmd>", "createDir:
  ##     <path>", ...). The specific operation is encoded in the payload
  ##     prefix; every filesystem / process operation shares one kind.
  ##
  ## CTFS-M-CompileTimeFilter: skipped while the VM is executing
  ## compile-time code. NimScript callbacks fire only at runtime
  ## (`emRepl`) — `opcEcho` could in principle fire from a macro body
  ## (`static: echo "x"` / `echo` inside a macro), and the trace must
  ## not record those as runtime IO.
  ##
  ## Path filtering: unlike steps / values / call events, IO events are
  ## NOT gated on `shouldSkipPath(info.fileIndex)`. IO is anchored to
  ## the most recently emitted step (`stepCount - 1`), and the step
  ## stream already represents user-traceable code only — frames whose
  ## source is filtered never emit a step. NimScript builtins like
  ## `exec` and `copyFile` reach the recorder via stdlib helpers
  ## (`lib/system/nimscript.nim`), so the callback's
  ## `info.fileIndex` typically points into a filtered subtree even
  ## though the *observable* IO belongs to the surrounding user-source
  ## step. Filtering by `info` here would drop those events and defeat
  ## the milestone's purpose ("the trace shows what happens at
  ## runtime"). The `info` argument is retained for future telemetry
  ## (e.g. column-level attribution within the materializer) but does
  ## not currently gate emission.
  ##
  ## The writer records the event against `stepCount - 1`, the most
  ## recently written step, so the open step is written first. It stays
  ## open: values staged after the event still belong to it.
  if inCompileTimeContext(tracer):
    return
  discard info  # currently informational only; see "Path filtering" above

  # No step has ever been emitted in this trace yet (`haveLastEmitted`
  # is set by the first successful `registerStep` and never cleared).
  # The writer would otherwise anchor the event to a phantom step 0,
  # which materializes as an orphan in the JSON output. Drop the event
  # rather than poison the snapshot — in practice this branch fires
  # only for IO that occurs before the first user-visible line of the
  # script (i.e. essentially never; the module-prologue setup runs
  # before any echo / exec the user wrote).
  if not tracer.haveLastEmitted:
    return

  writeOpenStep(tracer)

  let payloadBytes = cast[seq[byte]](payload)
  let res = tracer.writer.registerIOEvent(kind, payloadBytes)
  if res.isErr:
    discard

proc syncVmTracer*(tracer: ptr VmTracer) =
  ## Flush trace data to disk for concurrent readers.
  ##
  ## CTFS-M-Fix: the v4 MultiStreamTraceWriter builds the CTFS container in
  ## memory and only serialises on close, so there is no meaningful
  ## incremental flush available. This is intentionally a no-op; concurrent
  ## reader support for v4 is a later milestone.
  if tracer == nil:
    return

proc closeVmTracer*(tracer: ptr VmTracer): Result[void, string] =
  ## Close the trace writer and free the VmTracer.
  if tracer == nil:
    return ok()

  # Close the open step and return every call still open.
  finishStagedValues(tracer[])
  # The VM and its frames outlive the tracer, which is not managed memory:
  # drop its references to them before it is freed.
  tracer.ctx = nil
  tracer.stepFrame = nil

  # Finalise the in-memory CTFS container (writes interning tables, stream
  # files and meta.dat into the container).
  let closeRes = tracer.writer.close()
  if closeRes.isErr:
    let path = tracer.outputPath
    let msg = closeRes.error
    tracer.writer.closeCtfs()
    dealloc(tracer)
    return err("failed to close trace writer for " & path & ": " & msg)

  # Serialise the container and write it to disk. v4 is in-memory only,
  # unlike the v3 streaming writer, so this is the point where the .ct
  # file actually appears.
  let bytes = tracer.writer.toBytes()
  let path = tracer.outputPath
  try:
    writeFile(path, cast[string](bytes))
  except IOError as e:
    tracer.writer.closeCtfs()
    dealloc(tracer)
    return err("failed to write trace to " & path & ": " & e.msg)
  except OSError as e:
    tracer.writer.closeCtfs()
    dealloc(tracer)
    return err("failed to write trace to " & path & ": " & e.msg)

  tracer.writer.closeCtfs()
  dealloc(tracer)
  return ok()
