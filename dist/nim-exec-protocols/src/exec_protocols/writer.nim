## exec_protocols/writer: embed the note in the program being compiled.
##
## A program that answers protocols says so in its own file, so that a tool
## can learn it without running the program::
##
##   import exec_protocols/[ids, writer]
##   embedExecProtocols([testProtocol, completeRequestProtocol])
##
## The call belongs at the top level of a module; a macro may also return
## ``execProtocolNote``'s statement in a routine's body (below). It formats
## the document at compile time (a malformed id, or a document over the size
## limit, stops the compile) and emits code that places one record carrying
## it where the target's object format keeps notes
## (``exec_protocols/record``):
##
## * C, C++ and Objective-C backends, ELF targets: an ``SHT_NOTE`` section
##   ``.note.exec-protocols`` with alignment 4, which the linker puts in a
##   ``PT_NOTE`` segment. ``strip`` keeps it.
## * Mach-O targets: the section ``__TEXT,__xproto``.
## * PE targets (MinGW, clang and MSVC): the section ``.xproto``. Under MSVC
##   the record has external linkage and a ``/include`` linker directive, so
##   neither the compiler nor ``/OPT:REF`` drops it.
## * WebAssembly (clang, emscripten): a custom section ``exec-protocols``,
##   written by a top-level assembler statement, since a C section attribute
##   places data in a data segment, not in a custom section.
## * Any other C target: the record as constant data, which a reader finds by
##   scanning the bytes.
## * JavaScript backend: the document as a template literal with real LF
##   bytes, found by a reader's scan.
## * NimScript: nothing.
##
## Several calls in one program are legal, in one module or many: each emits
## its own record, and a reader takes the union of their ids. A record is
## marked used, so neither the compiler nor the linker drops it although no
## code refers to it.
##
## ``execProtocolNote`` returns the same code as a ``NimNode`` for a macro
## that computes the ids itself. The record is placed at the C file's scope
## also when the macro expands in a routine's body, but it is then in the
## program only when the routine's code is generated: a routine the program
## never calls carries no record; ``noteCSource`` and ``noteJsSource`` return
## the emitted text, for a build tool that writes the record into C it
## generates.
##
## A library that answers a protocol on the program's first argument, and
## so must share the program's one note with other such libraries, writes
## it through ``exec_protocols/registry`` instead of calling this module
## directly.
##
## Imports: ``std/macros`` for ``NimNode``, ``std/compilesettings`` for
## the project's path and ``std/macrocache`` for the count of records
## (all compile time only; nothing of them reaches the program), ``exec_protocols/payload`` to format the document,
## and ``exec_protocols/record`` for the record's layout and placement.

import std/[compilesettings, macrocache, macros]
import ./[payload, record]

func octal3(v: int): string =
  ## The byte ``v`` as three octal digits.
  result = newString(3)
  result[0] = char(ord('0') + ((v shr 6) and 7))
  result[1] = char(ord('0') + ((v shr 3) and 7))
  result[2] = char(ord('0') + (v and 7))

func cOctal(s: string): string =
  ## ``s`` as the body of a C string literal: letters and digits as they
  ## are, every other byte as a three-digit octal escape, so no byte can end
  ## the literal, start a trigraph or an escape, or depend on the source
  ## character set.
  for c in s:
    if c in {'a'..'z', 'A'..'Z', '0'..'9'}:
      result.add(c)
    else:
      result.add('\\')
      result.add(octal3(ord(c)))

func isCIdentifier(s: string): bool =
  if s.len == 0 or s[0] notin {'a'..'z', 'A'..'Z', '_'}:
    return false
  for c in s:
    if c notin {'a'..'z', 'A'..'Z', '0'..'9', '_'}:
      return false
  true

func noteCSource*(document, symbol: string): string =
  ## C source (also valid C++ and Objective-C) that places one record
  ## carrying ``document`` in the target's note section, as a constant named
  ## ``symbol``. ``symbol`` must be a C identifier, unique within the
  ## program; ``document`` should come from ``formatDocument``. The text
  ## needs no header: the target is chosen by the compiler's predefined
  ## macros, the words are the target's native ``uint32``. Raises
  ## ``ValueError`` when ``symbol`` is not a C identifier.
  if not isCIdentifier(symbol):
    raise newException(ValueError, "not a C identifier: " & symbol)
  let descsz = document.len + 1
  let padded = padTo4(descsz)
  let nameBytes = padTo4(noteOwner.len + 1)
  let fields = "{" & $(noteOwner.len + 1) & ", " & $descsz & ", " &
    $noteType & ", \"" & cOctal(noteOwner) & "\", \"" & cOctal(document) &
    "\"}"
  let typeDecl = "struct " & symbol & "_t { NIM_EXEC_PROTOCOLS_U32 namesz, " &
    "descsz, type; char name[" & $nameBytes & "]; char desc[" & $padded &
    "]; };\n"
  # WebAssembly: the record's bytes, little-endian, as assembler data. The
  # escapes are written twice: once for the C literal, once for the
  # assembler's string.
  var wasmBytes = ""
  for c in formatRecord(document, bigEndian = false):
    wasmBytes.add("\\\\")
    wasmBytes.add(octal3(ord(c)))
  result = """
#ifndef NIM_EXEC_PROTOCOLS_U32
#  if defined(__UINT32_TYPE__)
#    define NIM_EXEC_PROTOCOLS_U32 __UINT32_TYPE__
#  else
#    define NIM_EXEC_PROTOCOLS_U32 unsigned int
#  endif
#endif
#if defined(__wasm__)
__asm__(".section \"""" & ".custom_section." & wasmCustomSectionName &
    """\",\"\",@\n.ascii \"""" & wasmBytes & """\"\n.text\n");
#elif defined(_MSC_VER)
#  pragma section("""" & peSectionName & """", read)
#  if defined(_M_IX86)
#    pragma comment(linker, "/include:_""" & symbol & """")
#  else
#    pragma comment(linker, "/include:""" & symbol & """")
#  endif
#  ifdef __cplusplus
extern "C" {
#  endif
""" & typeDecl & """
__declspec(allocate("""" & peSectionName & """")) extern const struct """ &
    symbol & "_t " & symbol & """;
__declspec(allocate("""" & peSectionName & """")) const struct """ &
    symbol & "_t " & symbol & " = " & fields & """;
#  ifdef __cplusplus
}
#  endif
#else
#  if defined(__ELF__)
#    define NIM_EXEC_PROTOCOLS_PLACE_""" & symbol & """ __attribute__((section("""" &
    elfSectionName & """"), used, aligned(4)))
#  elif defined(__APPLE__) && defined(__MACH__)
#    define NIM_EXEC_PROTOCOLS_PLACE_""" & symbol & """ __attribute__((section("""" &
    machoSegmentName & "," & machoSectionName & """"), used, aligned(4)))
#  elif defined(_WIN32) || defined(__CYGWIN__)
#    define NIM_EXEC_PROTOCOLS_PLACE_""" & symbol & """ __attribute__((section("""" &
    peSectionName & """"), used, aligned(4)))
#  else
#    define NIM_EXEC_PROTOCOLS_PLACE_""" & symbol & """ __attribute__((used, aligned(4)))
#  endif
""" & typeDecl & "NIM_EXEC_PROTOCOLS_PLACE_" & symbol & " static const struct " &
    symbol & "_t " & symbol & " = " & fields & """;
#endif
"""

func noteJsSource*(document, symbol: string): string =
  ## JavaScript that holds ``document`` as a template literal, so its bytes,
  ## real LFs included, appear unchanged in the emitted file, where a
  ## reader's scan finds them. Raises ``ValueError`` when ``symbol`` is not
  ## an identifier or ``document`` holds a byte a template literal would
  ## change (a backquote, a backslash, ``$``, a CR); a document from
  ## ``formatDocument`` never does.
  if not isCIdentifier(symbol):
    raise newException(ValueError, "not an identifier: " & symbol)
  for c in document:
    if c in {'`', '\\', '$', '\r'}:
      raise newException(ValueError,
        "the document holds a byte a template literal changes")
  "var " & symbol & " = `" & document & "`;\n"

const noteCount = CacheCounter"exec_protocols.writer.notes/1"
  ## How many records this compilation has emitted; part of each record's
  ## symbol, so records in one C file never collide. It is kept in the
  ## compiler's ``std/macrocache`` rather than in a module variable, so two
  ## copies of this module in one program (a standard library that vendors
  ## this package, and the package itself) still count together.

func fnv1a(s: string): uint32 =
  ## FNV-1a, 32 bits (http://www.isthe.com/chongo/tech/comp/fnv/). Only
  ## spreads symbol names; nothing depends on its quality.
  result = 2166136261'u32
  for c in s:
    result = (result xor uint32(ord(c))) * 16777619'u32

proc execProtocolNote*(ids: openArray[string];
                       where: NimNode = nil): NimNode {.compileTime.} =
  ## The statement that embeds a note listing ``ids`` (see the module
  ## documentation), for a macro to return at a module's top level or in a
  ## routine's body. Either way the record is placed at the file's scope of
  ## the module's C file; in a routine it is part of the program only when
  ## the routine's code is generated, that is when the program calls it. A
  ## malformed id or an oversized document stops the compile with an error
  ## at ``where`` (a node of the caller's, or the current macro call when
  ## nil).
  var document = ""
  try:
    document = formatDocument(ids)
  except ValueError as e:
    if where.isNil:
      error("embedExecProtocols: " & e.msg)
    else:
      error("embedExecProtocols: " & e.msg, where)
  when defined(nimscript):
    return newEmptyNode()
  else:
    noteCount.inc()
    let count = noteCount.value
    # The program's path and the count make the symbol unique within the
    # program (MSVC gives it external linkage); the hash keeps it short.
    let key = querySetting(SingleValueSetting.projectFull) & "\0" & $count & "\0" & document
    var hex = ""
    let h = fnv1a(key)
    for i in countdown(7, 0):
      hex.add("0123456789abcdef"[int((h shr (4 * i)) and 15)])
    let symbol = "nimExecProtocolsNote" & $count & "_" & hex
    if defined(js):
      # The array form of ``emit``: its strings reach the output verbatim.
      # The plain string form would read every backquote as a reference to a
      # Nim symbol, and the JavaScript template literal is quoted with
      # backquotes. In a routine the literal is part of the routine's code,
      # where the scan finds it as well.
      return nnkPragma.newTree(nnkExprColonExpr.newTree(ident"emit",
        nnkBracket.newTree(newLit(noteJsSource(document, symbol)))))
    # C, C++ and Objective-C: the record's declarations, preprocessor lines
    # included, must stand at the C file's scope. A top-level ``emit`` is
    # written there, but one inside a routine (a macro that expands in a
    # procedure's body) becomes a statement of the routine's C body, where
    # they do not compile. The declaration of a ``{.global.}`` variable is
    # written at the file's scope from either place, so the record goes in
    # front of the declaration of an unused one, through ``codegenDecl``
    # (https://nim-lang.org/docs/manual.html#implementation-specific-pragmas-codegendecl-pragma):
    # its format puts the variable's type and name at ``$#`` and reads ``$$``
    # as a ``$``. The leading line break starts the record's first
    # preprocessor line at a line's start, whatever the compiler writes
    # before the format.
    var format = "\n"
    for c in noteCSource(document, symbol):
      if c == '$':
        format.add("$$")
      else:
        format.add(c)
    format.add("\n$# $#")
    let holder = genSym(nskVar, symbol & "Holder")
    result = nnkVarSection.newTree(nnkIdentDefs.newTree(
      nnkPragmaExpr.newTree(holder, nnkPragma.newTree(ident"global",
        ident"used", nnkExprColonExpr.newTree(ident"codegenDecl",
          newLit(format)))),
      newDotExpr(ident"system", ident"int8"), newEmptyNode()))

macro embedExecProtocols*(ids: static openArray[string]): untyped =
  ## Embeds a note listing ``ids`` in the program. Call it at the top level
  ## of a module; see the module documentation.
  execProtocolNote(ids)
