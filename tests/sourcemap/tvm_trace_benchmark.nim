discard """
  action: "run"
  targets: "c"
"""

## Benchmark: NimScript with/without --trace, target <2x overhead.
##
## Runs a compute-heavy NimScript (fibonacci, sorting) with and without
## --trace, five times each, interleaved, and compares the medians of the
## CPU time (user + system) the compiler process used. It fails if tracing
## more than doubles it.
##
## CPU time rather than wall-clock time: on a shared, loaded host the wall
## clock measures the other processes as much as this one (the untraced run
## alone was seen to vary 4x within one minute), so a wall-clock ratio
## passes or fails by chance there. Interleaving the two kinds of run keeps
## a change in load from favouring one of them. Where the CPU time of a
## child process cannot be read (not POSIX), wall-clock time is used.

import std/[os, osproc, times, strutils, assertions, algorithm]
when defined(posix):
  import std/posix

const
  testsDir = currentSourcePath().parentDir
  buildDir = testsDir / "build_tvm_trace_bench"

const benchScript = """
## Benchmark workload: iterative fibonacci + bubble sort to exercise
## multiple opcode types with substantial iteration count.

proc fib(n: int): int =
  var a = 0
  var b = 1
  for i in 0 ..< n:
    let tmp = a + b
    a = b
    b = tmp
  return a

proc bubbleSort(arr: var seq[int]) =
  let n = arr.len
  for i in 0 ..< n:
    for j in 0 ..< n - i - 1:
      if arr[j] > arr[j + 1]:
        let tmp = arr[j]
        arr[j] = arr[j + 1]
        arr[j + 1] = tmp

proc buildString(n: int): string =
  result = ""
  for i in 0 ..< n:
    result.add($i)
    result.add(" ")

proc main() =
  var total = 0
  for i in 0 ..< 200:
    total += fib(30)

  var data: seq[int] = @[]
  for i in countdown(100, 1):
    data.add(i)
  bubbleSort(data)

  discard buildString(500)
  echo total

main()
"""

when defined(posix):
  proc childrenCpu(): float =
    ## CPU seconds (user + system) used so far by this process's waited-for
    ## children.
    var ru: Rusage
    getrusage(RUSAGE_CHILDREN, addr ru)
    float(ru.ru_utime.tv_sec) + float(ru.ru_utime.tv_usec) / 1e6 +
      float(ru.ru_stime.tv_sec) + float(ru.ru_stime.tv_usec) / 1e6

proc measure(nim, scriptFile: string, extraArgs: string = ""): float =
  ## Run the script; return the CPU seconds it took (wall-clock seconds
  ## where CPU time is not available).
  let cmd = nim & " e " & extraArgs & " " & scriptFile
  when defined(posix):
    let before = childrenCpu()
  else:
    let start = epochTime()
  let (output, exitCode) = execCmdEx(cmd)
  doAssert exitCode == 0, "benchmark run failed: " & output
  when defined(posix):
    result = childrenCpu() - before
  else:
    result = epochTime() - start

proc main() =
  # CTFS-M1: the VM trace emitter is unconditional in `bin/nim`; no
  # separate `nim_trace` binary exists. Drive `--trace:` via the same
  # compiler used to build this test.
  let nim = getCurrentCompilerExe()
  doAssert fileExists(nim), "compiler binary not found at: " & nim

  createDir(buildDir)

  let scriptFile = buildDir / "bench_workload.nims"
  let traceFile = buildDir / "bench_trace.ct"
  writeFile(scriptFile, benchScript)

  # Warm-up run (populates filesystem caches, etc.)
  discard measure(nim, scriptFile)

  # Five runs of each kind, interleaved; compare the medians.
  const runs = 5
  var noTraceTimes, traceTimes: seq[float]
  for i in 0 ..< runs:
    noTraceTimes.add(measure(nim, scriptFile))
    # Remove the old trace file to avoid appending to it
    if fileExists(traceFile):
      removeFile(traceFile)
    traceTimes.add(measure(nim, scriptFile, "--trace:" & traceFile))

  sort(noTraceTimes)
  sort(traceTimes)

  let noTraceTime = noTraceTimes[runs div 2]  # median
  let traceTime = traceTimes[runs div 2]      # median

  let ratio = if noTraceTime > 0.0:
    traceTime / noTraceTime
  else:
    1.0

  let overhead = (ratio - 1.0) * 100.0
  let unit = when defined(posix): "s CPU" else: "s"

  echo "Without --trace: " & formatFloat(noTraceTime, ffDecimal, 3) & unit
  echo "With    --trace: " & formatFloat(traceTime, ffDecimal, 3) & unit
  echo "Ratio:           " & formatFloat(ratio, ffDecimal, 2) & "x"
  echo "Overhead:        " & formatFloat(overhead, ffDecimal, 1) & "%"

  if fileExists(traceFile):
    echo "Trace file size: " & $(getFileSize(traceFile) div 1024) & " KB"

  # Fail if overhead exceeds 2x
  doAssert ratio < 2.0,
    "FAIL: tracing overhead " & formatFloat(ratio, ffDecimal, 2) &
    "x exceeds 2x target (no-trace=" &
    formatFloat(noTraceTime, ffDecimal, 3) & unit & ", trace=" &
    formatFloat(traceTime, ffDecimal, 3) & unit & ")"

  removeDir(buildDir)
  echo "PASS: tvm_trace_benchmark - overhead " & formatFloat(ratio, ffDecimal, 2) & "x (< 2.0x)"

main()
