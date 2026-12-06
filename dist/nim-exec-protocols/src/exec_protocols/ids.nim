## exec_protocols/ids: the protocol ids, their grammar and the invocation
## form every protocol shares.
##
## A protocol id names one machine protocol a program answers beside its
## ordinary command line, and the major version of that protocol:
## ``<name>/<major>``. The name matches ``[a-z][a-z0-9-]*``; the major is a
## decimal integer, at least 1, with no leading zeros (``test/1``,
## ``complete-request/1``). Each protocol evolves on its own: a program that
## answers two majors of one protocol lists both ids, and a caller uses the
## highest major it knows (``highestListedMajor``).
##
## Every protocol is invoked in one form::
##
##   <program> --exec-protocol=<id> <protocol arguments...>
##
## ``--exec-protocol=<id>`` is the first argument. Exit code 0 means the
## program answered, 64 (``EX_USAGE`` of ``sysexits.h``) that it does not
## answer that id or the protocol's arguments are not ones the protocol
## defines, and 70 (``EX_SOFTWARE``) that it could not produce its answer.
## A protocol may define more codes; a signal, or a code the protocol does
## not define, is a failure, never an answer.
##
## Imports: nothing. This module is pure constants and string checks, so the
## writer can use it at compile time on every backend (the JavaScript
## backend included) and a standard library that vendors this package can
## import it without a cycle.

const
  # --- The protocols this library knows. -----------------------------------
  testProtocol* = "test/1"
    ## Lists a program's tests and runs some or all of them, writing the
    ## results to a file the caller names with ``--out=<path>``.
  completeRequestProtocol* = "complete-request/1"
    ## Answers a shell's completion request for the program's command line.
  completionScriptProtocol* = "completion-script/1"
    ## Prints a shell's completion script for the program.
  helpJsonProtocol* = "help-json/1"
    ## Prints the program's command line as a JSON document.
  configSchemaProtocol* = "config-schema/1"
    ## Prints the JSON Schema of the program's configuration file.

  knownProtocolIds* = [testProtocol, completeRequestProtocol,
    completionScriptProtocol, helpJsonProtocol, configSchemaProtocol]
    ## Every id this library knows. A reader drops a well-formed id that it
    ## does not know without a report; a caller adds ids of its own with
    ## ``ReadOptions.extraKnownIds``.

  # --- The invocation form. -------------------------------------------------
  execProtocolOptionPrefix* = "--exec-protocol="
    ## The first argument of every protocol invocation, followed by the id.
  exitAnswered* = 0
    ## The program answered.
  exitUsage* = 64
    ## ``EX_USAGE``: the program does not answer that id, or the protocol's
    ## arguments are not ones the protocol defines.
  exitSoftware* = 70
    ## ``EX_SOFTWARE``: the program could not produce its answer (for
    ## example, it cannot write the answer file; it then names the path on
    ## standard error).

func isProtocolName*(s: openArray[char]): bool =
  ## True when ``s`` matches ``[a-z][a-z0-9-]*``.
  if s.len == 0 or s[0] notin {'a'..'z'}:
    return false
  for c in s:
    if c notin {'a'..'z', '0'..'9', '-'}:
      return false
  true

func isMajor*(s: openArray[char]): bool =
  ## True when ``s`` is a decimal integer, at least 1, without leading zeros.
  ## Any number of digits is accepted: the grammar sets no upper bound, and
  ## a reader compares majors as text, so a huge major is never converted to
  ## a machine integer.
  if s.len == 0 or s[0] notin {'1'..'9'}:
    return false
  for c in s:
    if c notin {'0'..'9'}:
      return false
  true

func slashAt(s: openArray[char]): int =
  ## The index of the only ``/`` in ``s``; -1 when there is none or more
  ## than one.
  result = -1
  for i, c in s:
    if c == '/':
      if result >= 0:
        return -1
      result = i

func isProtocolId*(s: openArray[char]): bool =
  ## True when ``s`` is a well-formed protocol id, ``<name>/<major>``.
  let slash = slashAt(s)
  slash > 0 and isProtocolName(s.toOpenArray(0, slash - 1)) and
    isMajor(s.toOpenArray(slash + 1, s.len - 1))

func protocolName*(id: string): string =
  ## The name part of a well-formed id (``"test"`` for ``"test/1"``); ""
  ## when ``id`` is not well formed.
  if not isProtocolId(id):
    return ""
  id[0 ..< slashAt(id)]

func protocolMajor*(id: string): string =
  ## The major part of a well-formed id, as text (``"1"`` for
  ## ``"test/1"``); "" when ``id`` is not well formed.
  if not isProtocolId(id):
    return ""
  id[slashAt(id) + 1 .. ^1]

func protocolId*(name: string; major: Positive): string =
  ## The id ``<name>/<major>``. Raises ``ValueError`` when ``name`` does not
  ## match the name grammar.
  if not isProtocolName(name):
    raise newException(ValueError, "not a protocol name: '" & name &
      "' (a name matches [a-z][a-z0-9-]*)")
  name & "/" & $major

func highestListedMajor*(listed: openArray[string]; name: string;
                         known: openArray[int]): int =
  ## The highest major in ``known`` whose id ``<name>/<major>`` is in
  ## ``listed``; 0 when none is. This is how a caller picks the version to
  ## speak when a program lists several majors of one protocol: the highest
  ## one both sides know.
  result = 0
  for major in known:
    if major > result and major >= 1:
      let id = name & "/" & $major
      for l in listed:
        if l == id:
          result = major
          break

func execProtocolArgument*(id: string): string =
  ## The first argument that invokes the protocol ``id``:
  ## ``--exec-protocol=<id>``. Raises ``ValueError`` when ``id`` is not a
  ## well-formed protocol id, so a malformed id never reaches a program.
  if not isProtocolId(id):
    raise newException(ValueError, "not a protocol id: '" & id &
      "' (an id is <name>/<major>)")
  execProtocolOptionPrefix & id

func parseExecProtocolArgument*(arg: string; id: var string): bool =
  ## True when ``arg`` has the form ``--exec-protocol=<anything>``; ``id``
  ## is then set to the text after ``=``, which the caller checks with
  ## ``isProtocolId`` and against the ids it answers (an unanswered or
  ## malformed id exits ``exitUsage``). False, with ``id`` untouched, for
  ## any other argument.
  if arg.len < execProtocolOptionPrefix.len:
    return false
  for i in 0 ..< execProtocolOptionPrefix.len:
    if arg[i] != execProtocolOptionPrefix[i]:
      return false
  id = arg[execProtocolOptionPrefix.len .. ^1]
  true
