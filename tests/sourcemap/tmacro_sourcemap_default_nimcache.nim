discard """
  action: "run"
  targets: "c"
  disabled: "win"
"""

## `--sourcemap:on` records macro expansions in the default nimcache too.
##
## Without `--nimcache`, a POSIX build is cached in
## `$XDG_CACHE_HOME/nim/<project>_d`, and `$XDG_CACHE_HOME` defaults to
## `~/.cache`. Macro expansion tracking used to skip every nimcache whose
## path contained `/.cache/nim/`, so a plain `nim c --sourcemap:on prog.nim`
## printed `[warn]: ignoring ~/.cache/nim/prog_d`, wrote no `expanded.nim`
## and left `expansions` empty in `macro_sourcemap_prog.json`: a debugger
## had no macro expansion to show.
##
## This test compiles a program that calls a user macro, without
## `--nimcache`, with `XDG_CACHE_HOME` set to a `.cache` directory under
## the test's build directory. The nimcache then has the default
## `.cache/nim/<project>_d` layout, and the real home directory is left
## alone. On Windows the default nimcache is under the home directory and
## does not depend on `XDG_CACHE_HOME`, so the test runs on POSIX only.

import std/[os, json, strutils, osproc, strtabs, assertions]

const
  testsDir = currentSourcePath().parentDir
  buildDir = testsDir / "build_tmacro_sourcemap_default_nimcache"
  progName = "default_nimcache_prog"

# Calls a user macro: expansion tracking leaves stdlib macros out.
const testProgram = """
import std/macros

macro makeGreeter(name: static string): untyped =
  let procName = ident("greet" & name)
  let message = newLit("hello from " & name)
  result = quote do:
    proc `procName`(): string = `message`

makeGreeter("Macro")

echo greetMacro()
"""

proc main() =
  let nim = getCurrentCompilerExe()
  let srcFile = buildDir / (progName & ".nim")
  let outFile = buildDir / progName
  let cacheHome = buildDir / ".cache"
  # The default nimcache of a debug build: `$XDG_CACHE_HOME/nim/<project>_d`.
  let nimcache = cacheHome / "nim" / (progName & "_d")

  removeDir(buildDir)
  createDir(buildDir)
  writeFile(srcFile, testProgram)

  # The compiler gets this process's environment with XDG_CACHE_HOME
  # replaced.
  let env = newStringTable(modeCaseSensitive)
  for key, value in envPairs():
    env[key] = value
  env["XDG_CACHE_HOME"] = cacheHome

  # No `--nimcache`: the compiler uses its default one.
  let cmd = quoteShellCommand([nim, "c", "--sourcemap:on", "--hints:off",
                               "-o:" & outFile, srcFile])
  let (output, exitCode) = execCmdEx(cmd, env = env)
  doAssert exitCode == 0, "Compilation failed: " & output
  doAssert dirExists(nimcache),
    "the compiler did not use the default nimcache " & nimcache &
    "\ncompiler output:\n" & output

  let sourcemapFile = nimcache / ("macro_sourcemap_" & progName & ".json")
  doAssert fileExists(sourcemapFile),
    "macro_sourcemap_" & progName & ".json not found in " & nimcache
  let js = parseJson(readFile(sourcemapFile))

  let expansions = js["expansions"]
  doAssert expansions.kind == JArray and expansions.len > 0,
    "no macro expansion recorded in the default nimcache " & nimcache &
    "\ncompiler output:\n" & output
  var found = false
  for expansion in expansions:
    if expansion["name"].getStr == "makeGreeter":
      doAssert expansion["fromMacro"].getBool,
        "the expansion of makeGreeter is not marked as a macro's: " & $expansion
      found = true
  doAssert found, "no expansion of makeGreeter in " & $expansions

  let expandedFile = nimcache / "expanded.nim"
  doAssert fileExists(expandedFile),
    "expanded.nim not written to the default nimcache " & nimcache &
    "\ncompiler output:\n" & output
  doAssert js["expandedFilename"].getStr == expandedFile,
    "expandedFilename is " & js["expandedFilename"].getStr & ", not " &
    expandedFile
  let expanded = readFile(expandedFile)
  doAssert "greetMacro" in expanded and "hello from Macro" in expanded,
    "expanded.nim does not hold the expansion of makeGreeter:\n" & expanded

  let (runOutput, runExitCode) = execCmdEx(quoteShell(outFile))
  doAssert runExitCode == 0 and runOutput.strip == "hello from Macro",
    "the compiled program failed: " & runOutput

  removeDir(buildDir)
  echo "Macro sourcemap default nimcache test passed"

main()
