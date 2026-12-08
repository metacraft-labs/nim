## exec_protocols/registry: one note per program, whichever library writes
## it and in whichever order the program imports them.
##
## Several libraries in one program can answer protocols on the program's
## first argument: a command-line library answers ``complete-request/1``, a
## test framework ``test/1``, an entry-point library dispatches every
## protocol to the code that answers it. The program still carries one
## note, listing each id once, and one piece of code refuses the ids the
## program does not answer. This module is where those libraries meet at
## compile time:
##
## * ``addProgramProtocol(id, by)`` adds an id to the program's list, the
##   ids the program answers. A repeated id counts once.
##   ``programProtocols()`` is the list, in the order the ids were added.
## * ``claimNoteOwner(owner, module)``: a library that controls a later
##   point in the program, where every id is known (nim-entrypoints'
##   ``main:``), claims the note when it is imported. A program has at most
##   one owner.
## * ``programNote(writer, ids)`` returns the statement that writes the
##   program's one note, listing ``ids``. A library that is not the owner
##   writes the note only when no owner has claimed it (``programNoteOwner() ==
##   ""``), and then refuses the unanswered ids itself.
##
## The pattern for a library that answers a protocol itself, in a macro
## that expands in the program's main module::
##
##   addProgramProtocol(completeRequestProtocol, "mylib's myStatement")
##   if programNoteOwner() == "":
##     result = programNote("mylib's myStatement", programProtocols(), node)
##     # ... and the code that refuses an id not in programProtocols()
##
## and for the owner: ``static: claimNoteOwner("mylib", "mylib")`` at the
## top level of its module, then, at the point it controls, its own ids
## together with ``programProtocols()`` passed to ``programNote``.
##
## **Order.** The compiler reads a program's modules and statements in
## order, and nothing runs at the end of a compile, so a library cannot
## wait for libraries imported after it. A library that writes the note
## before the owner is imported freezes the list:
##
## * when the owner then writes the same ids (the owner adds nothing of its
##   own), ``programNote`` returns no statement: the note that was written
##   already lists the program's ids, and the program carries one note;
## * when the owner, or ``addProgramProtocol``, would add an id the written
##   note does not list, the compile stops with a message that names where
##   the note was written and the fix: import the owner's module before
##   that statement.
##
## A second note is never written: two writers that disagree stop the
## compile instead.
##
## **One answerer.** Every library that writes the note answers from the
## program's main code, never from its own start-up code (the code that
## runs when its module is initialised): a command-line library's answer is
## the program's own parser, and a test framework runs its registered tests
## only when the library that owns the program's arguments asks for them,
## or itself after the program's main code. So an owner that finds the note
## already written answers the same ids in its place, and the program has
## one answerer whichever library wrote the note.
##
## **One registry per compile, whatever the copy.** The state is kept in
## the compiler's ``std/macrocache`` under fixed keys, not in module
## variables, so two copies of this module in one program (a standard
## library that vendors this package, and the package itself) share it.
##
## Everything here runs at compile time only: call it from a macro or a
## ``static:`` block. The readers (``programProtocols``, ``programNoteOwner``,
## ``noteWritten``) are templates, so each call reads the registry as it is
## at that point of the compile.
##
## Imports: ``std/macros`` (``NimNode`` and ``error``) and
## ``std/macrocache`` (the shared state), both compile time only, nothing of
## them reaches the program; ``exec_protocols/ids`` for the id grammar and
## ``exec_protocols/writer`` for the note.

import std/[macrocache, macros]
import ./[ids, writer]

const
  protocolList = CacheSeq"exec_protocols.registry.protocols/1"
    ## The program's ids (``addProgramProtocol``), string literals.
  registryState = CacheTable"exec_protocols.registry.state/1"
    ## ``owner``: [owner, module]. ``written``: [writer, where, ids...].
    ## Each key is set once: a cache table cannot change a value.

proc fail(message: string; where: NimNode) {.compileTime.} =
  if where.isNil:
    error("exec_protocols: " & message)
  else:
    error("exec_protocols: " & message, where)

func listText(ids: openArray[string]): string =
  if ids.len == 0:
    return "no protocol"
  for i, id in ids:
    if i > 0:
      result.add(", ")
    result.add(id)

func sameIds(a, b: openArray[string]): bool =
  ## The same ids, in any order, a repeated id counted once.
  for x in a:
    if x notin b:
      return false
  for x in b:
    if x notin a:
      return false
  true

# The readers below are templates, not procedures: the compiler evaluates a
# call of a ``{.compileTime.}`` procedure whose arguments are all constants
# (here: none) where it meets the call, so a reading procedure would be
# evaluated once, before any library had registered anything, and its
# result kept.

template programProtocols*(): seq[string] =
  ## The ids libraries added with ``addProgramProtocol``, in the order they
  ## were added, each once.
  block:
    var ids: seq[string] = @[]
    for n in macrocache.items(protocolList):
      ids.add(n.strVal)
    ids

template programNoteOwner*(): string =
  ## The library that claimed the program's note (``claimNoteOwner``), or
  ## "" when none has.
  (if registryState.hasKey("owner"): registryState["owner"][0].strVal
   else: "")

template ownerModule(): string =
  (if registryState.hasKey("owner"): registryState["owner"][1].strVal
   else: "")

template noteWritten*(): bool =
  ## Whether the program's note has been written (``programNote``).
  registryState.hasKey("written")

type Written = tuple[writer, where: string; ids: seq[string]]

template writtenBy(): Written =
  block:
    let w = registryState["written"]
    var r: Written
    r.writer = w[0].strVal
    r.where = w[1].strVal
    for i in 2 ..< w.len:
      r.ids.add(w[i].strVal)
    r

proc remedy(w: Written): string {.compileTime.} =
  ## How to put every id in the note: an owner that came after the note was
  ## written must come before it; otherwise the id must come before it.
  let owner = programNoteOwner()
  if owner.len > 0 and owner != w.writer:
    "import " & ownerModule() & " (or a module that imports it) before " &
      w.where & ", so that " & owner & " writes the note when every id " &
      "is known"
  else:
    "add every id before " & w.where

proc addProgramProtocol*(id: string; by: string; where: NimNode = nil)
    {.compileTime.} =
  ## Adds ``id`` to the program's ids; ``by`` names the library or
  ## statement that adds it, for messages. A malformed id stops the compile
  ## (at ``where`` when given). After the note has been written, an id it
  ## does not list stops the compile: the program carries one note, and it
  ## is already in the program.
  if not isProtocolId(id):
    fail(by & ": '" & id & "' is not a protocol id (<name>/<major>, such " &
      "as test/1)", where)
  if noteWritten():
    let w = writtenBy()
    if id notin w.ids:
      fail(by & " adds the protocol " & id & " to this program's " &
        "Executable Protocol Note, but " & w.writer & " already wrote " &
        "the note at " & w.where & ", listing " & listText(w.ids) & "; a " &
        "program carries one note: " & remedy(w), where)
  for n in protocolList:
    if n.strVal == id:
      return
  protocolList.add(newLit(id))

proc claimNoteOwner*(owner, module: string) {.compileTime.} =
  ## ``owner`` writes the program's note, later, at a point it controls
  ## where every id is known. Call it at the top level of the owner's
  ## module (``static:``), so it holds as soon as the module is imported.
  ## ``module`` is what a program imports to get the owner, for the message
  ## that tells a program to import it earlier. A second, different owner
  ## stops the compile; the same owner again changes nothing.
  if registryState.hasKey("owner"):
    let current = programNoteOwner()
    if current != owner:
      fail(owner & " and " & current & " both write this program's " &
        "Executable Protocol Note; a program carries one note, written by " &
        "one of them", nil)
    return
  registryState["owner"] = nnkBracket.newTree(newLit(owner), newLit(module))

proc programNote*(writer: string; ids: openArray[string];
                  where: NimNode = nil): NimNode {.compileTime.} =
  ## The statement that writes the program's one note, listing ``ids``, for
  ## a macro to return at a module's top level (``execProtocolNote``).
  ## ``writer`` names the library that writes it, for messages; the owner
  ## writes under the name it claimed the note with. ``where`` is a node of
  ## the caller's, whose position messages name.
  ##
  ## * When another library claimed the note (``claimNoteOwner``), stops
  ##   the compile: a library that is not the owner adds its ids with
  ##   ``addProgramProtocol`` instead.
  ## * When the note was written already, by another library, and listing
  ##   the same ids, returns an empty statement: the program's one note is
  ##   in place. With other ids, or by the same writer, stops the compile
  ##   with the place it was written and the fix.
  let owner = programNoteOwner()
  if owner.len > 0 and owner != writer:
    fail(writer & " writes this program's Executable Protocol Note, but " &
      owner & " claimed it; add the ids with addProgramProtocol", where)
  if noteWritten():
    let w = writtenBy()
    if w.writer == writer:
      fail(writer & " writes this program's Executable Protocol Note a " &
        "second time; it was written at " & w.where, where)
    if sameIds(ids, w.ids):
      return newEmptyNode()
    fail(writer & " writes this program's Executable Protocol Note, " &
      "listing " & listText(ids) & ", but " & w.writer & " already wrote " &
      "it at " & w.where & ", listing " & listText(w.ids) & "; a program " &
      "carries one note: " & remedy(w), where)
  result = execProtocolNote(ids, where)
  # The position as the compiler's own messages write it: the column
  # counted from 1 (``lineInfo`` counts it from 0).
  let place =
    if where.isNil: "(unknown position)"
    else:
      let info = where.lineInfoObj
      info.filename & "(" & $info.line & ", " & $(info.column + 1) & ")"
  var record = nnkBracket.newTree(newLit(writer), newLit(place))
  var listed: seq[string] = @[]
  for id in ids:
    if id notin listed:
      listed.add(id)
      record.add(newLit(id))
  registryState["written"] = record
