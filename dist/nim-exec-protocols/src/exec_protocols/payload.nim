## exec_protocols/payload: the document a program's note carries, formatted
## and parsed.
##
## The document lists the protocols a program answers, one id per line::
##
##   exec-protocols/1
##   test/1
##   complete-request/1
##   <an empty line>
##
## * UTF-8 text, LF line ends, no CR, no NUL, no comments.
## * The first line is the header, ``exec-protocols/<major>``. This library
##   reads major 1 (``documentMajor``).
## * Each following line is one protocol id, ``<name>/<major>``
##   (``exec_protocols/ids``).
## * An empty line ends the document, so its last two bytes are LF LF. A
##   document with no id line says that the program answers no protocol.
## * The document is at most 65536 bytes long (``maxDocumentBytes``), the
##   empty line included.
##
## ``parseDocument`` classifies a document as valid, malformed (ignored and
## reported by a reader) or of an unknown major (ignored and reported). In a
## valid document an id line that does not match the id grammar is ignored
## and reported; every other line is used.
##
## Imports: ``exec_protocols/ids`` for the id grammar. Nothing else, so the
## writer can format a document at compile time on every backend.

import ./ids

const
  documentMagic* = "exec-protocols/"
    ## What a document starts with; a reader that finds no note in an image's
    ## sections scans the bytes for it.
  documentMajor* = "1"
    ## The header major this library writes and reads.
  maxDocumentBytes* = 65536
    ## The longest document, its empty line included.

type
  DocumentProblemKind* = enum
    ## Why a document, or one of its lines, is not used.
    dpTooLong = "too-long"
      ## Longer than ``maxDocumentBytes``.
    dpNoEmptyLine = "no-empty-line"
      ## Does not end with the empty line.
    dpTextAfterEmptyLine = "text-after-empty-line"
      ## Bytes follow the first empty line.
    dpControlByte = "control-byte"
      ## Holds a control byte other than LF (CR, NUL, TAB, DEL, ...).
    dpNotUtf8 = "not-utf8"
      ## Is not valid UTF-8.
    dpBadHeader = "bad-header"
      ## The first line is not ``exec-protocols/<major>``.
    dpUnknownMajor = "unknown-major"
      ## The header names a major this library does not read.
    dpBadIdLine = "bad-id-line"
      ## An id line does not match ``<name>/<major>``; only that line is
      ## ignored.

  DocumentProblem* = object
    kind*: DocumentProblemKind
    offset*: int
      ## Byte offset of the problem within the document.
    detail*: string
      ## A short, printable description (offending bytes are escaped).

  DocumentStatus* = enum
    dsValid = "valid"
      ## The document is used; ``ids`` holds its well-formed ids.
    dsMalformed = "malformed"
      ## The document is ignored.
    dsUnknownMajor = "unknown-major"
      ## The document is ignored: its header names another major.

  ParsedDocument* = object
    status*: DocumentStatus
    major*: string
      ## The header's major when the header is well formed, else "".
    ids*: seq[string]
      ## The well-formed ids of a valid document, in order, each once.
    problems*: seq[DocumentProblem]
      ## Why the document is not used, or which id lines are ignored.

func `$`*(p: DocumentProblem): string =
  "offset " & $p.offset & ": " & $p.kind & ": " & p.detail

func printable(s: openArray[char]; limit = 64): string =
  ## ``s`` with every byte outside printable ASCII written as ``\xNN``,
  ## cut to ``limit`` bytes of input, so a report never carries raw
  ## control bytes or a whole hostile line.
  const hexDigits = "0123456789abcdef"
  for i, c in s:
    if i >= limit:
      result.add("...")
      break
    if c in {' '..'~'} and c != '\\':
      result.add(c)
    else:
      result.add("\\x")
      result.add(hexDigits[ord(c) shr 4])
      result.add(hexDigits[ord(c) and 15])

func formatDocument*(ids: openArray[string]): string =
  ## The document listing ``ids``: the header, one id per line in the order
  ## given (a repeated id is written once), and the empty line. Raises
  ## ``ValueError`` when an id is not well formed or the document would be
  ## longer than ``maxDocumentBytes``.
  result = documentMagic & documentMajor & "\n"
  var written: seq[string] = @[]
  for id in ids:
    if not isProtocolId(id):
      raise newException(ValueError, "not a protocol id: '" & printable(id) &
        "' (an id is <name>/<major>; the name matches [a-z][a-z0-9-]*, the " &
        "major is a decimal integer from 1 without leading zeros)")
    if id in written:
      continue
    written.add(id)
    result.add(id)
    result.add('\n')
  result.add('\n')
  if result.len > maxDocumentBytes:
    raise newException(ValueError, "the document listing " & $written.len &
      " ids is " & $result.len & " bytes long; the limit is " &
      $maxDocumentBytes)

func documentEnd*(data: openArray[char]; start: int): int =
  ## The index just past the first empty line at or after ``start`` (the
  ## second LF of the first LF LF), when it lies within ``maxDocumentBytes``
  ## of ``start``; -1 otherwise. A reader's scan uses it to cut a document
  ## out of an image's bytes.
  if start < 0 or start >= data.len:
    return -1
  let stop = min(data.len, start + maxDocumentBytes)
  var i = start + 1
  while i < stop:
    if data[i] == '\n' and data[i - 1] == '\n':
      return i + 1
    inc i
  -1

func utf8ErrorAt(data: openArray[char]): int =
  ## The offset of the first byte that is not part of a well-formed UTF-8
  ## sequence (RFC 3629, section 4: no overlong forms, no surrogates, nothing
  ## above U+10FFFF); -1 when ``data`` is valid UTF-8.
  var i = 0
  while i < data.len:
    let b = ord(data[i])
    if b < 0x80:
      inc i
      continue
    var need = 0
    var lo = 0x80
    var hi = 0xBF
    if b in 0xC2 .. 0xDF:
      need = 1
    elif b == 0xE0:
      need = 2; lo = 0xA0
    elif b in 0xE1 .. 0xEC or b in 0xEE .. 0xEF:
      need = 2
    elif b == 0xED:
      need = 2; hi = 0x9F
    elif b == 0xF0:
      need = 3; lo = 0x90
    elif b in 0xF1 .. 0xF3:
      need = 3
    elif b == 0xF4:
      need = 3; hi = 0x8F
    else:
      return i
    if i + need > data.len - 1:
      return i                      # the sequence is cut off
    # The second byte has the narrowed range; the others are 80..BF.
    let second = ord(data[i + 1])
    if second < lo or second > hi:
      return i
    for k in 2 .. need:
      let c = ord(data[i + k])
      if c < 0x80 or c > 0xBF:
        return i
    i += need + 1
  -1

func parseDocument*(data: openArray[char]): ParsedDocument =
  ## Parses ``data`` as one whole document: from its header up to and
  ## including its empty line, nothing before or after. See the module
  ## documentation for what makes a document valid.
  result = ParsedDocument(status: dsMalformed)
  if data.len > maxDocumentBytes:
    result.problems.add(DocumentProblem(kind: dpTooLong, offset: 0,
      detail: $data.len & " bytes; the limit is " & $maxDocumentBytes))
    return
  # The bytes first, each check stopping at the first bad byte: a reader's
  # scan relies on a malformed document costing no more than its prefix up
  # to that byte (see the scan in ``exec_protocols/reader``).
  for i, c in data:
    if (c < ' ' and c != '\n') or c == '\x7f':
      result.problems.add(DocumentProblem(kind: dpControlByte, offset: i,
        detail: "control byte " & printable([c])))
      return
  let bad = utf8ErrorAt(data)
  if bad >= 0:
    result.problems.add(DocumentProblem(kind: dpNotUtf8, offset: bad,
      detail: "invalid UTF-8 at byte " &
        printable(data.toOpenArray(bad, min(bad + 3, data.len - 1)))))
    return
  # The end: the first empty line must be the last line.
  var firstEmpty = -1
  for i in 1 ..< data.len:
    if data[i] == '\n' and data[i - 1] == '\n':
      firstEmpty = i
      break
  if firstEmpty < 0:
    result.problems.add(DocumentProblem(kind: dpNoEmptyLine,
      offset: data.len, detail: "the document does not end with an empty line"))
    return
  if firstEmpty != data.len - 1:
    result.problems.add(DocumentProblem(kind: dpTextAfterEmptyLine,
      offset: firstEmpty + 1, detail: "'" &
        printable(data.toOpenArray(firstEmpty + 1, data.len - 1)) &
        "' follows the empty line"))
    return
  # The header line.
  var lineEnd = 0
  while data[lineEnd] != '\n':
    inc lineEnd
  # The header is data[0 ..< lineEnd].
  var headerOk = lineEnd > documentMagic.len
  if headerOk:
    for i in 0 ..< documentMagic.len:
      if data[i] != documentMagic[i]:
        headerOk = false
        break
  if headerOk:
    headerOk = isMajor(data.toOpenArray(documentMagic.len, lineEnd - 1))
  if not headerOk:
    result.problems.add(DocumentProblem(kind: dpBadHeader, offset: 0,
      detail: "header '" & printable(data.toOpenArray(0, lineEnd - 1)) &
        "' is not exec-protocols/<major>"))
    return
  for i in documentMagic.len ..< lineEnd:
    result.major.add(data[i])
  if result.major != documentMajor:
    result.status = dsUnknownMajor
    result.problems.add(DocumentProblem(kind: dpUnknownMajor, offset: 0,
      detail: "header major " & printable(result.major) &
        "; this reader reads " & documentMajor))
    return
  result.status = dsValid
  # The id lines, up to the empty line (which starts at firstEmpty).
  var start = lineEnd + 1
  while start < firstEmpty:
    var stop = start
    while data[stop] != '\n':
      inc stop
    if isProtocolId(data.toOpenArray(start, stop - 1)):
      var id = newString(stop - start)
      for i in start ..< stop:
        id[i - start] = data[i]
      if id notin result.ids:
        result.ids.add(id)
    else:
      result.problems.add(DocumentProblem(kind: dpBadIdLine, offset: start,
        detail: "'" & printable(data.toOpenArray(start, stop - 1)) &
          "' is not a protocol id"))
    start = stop + 1
