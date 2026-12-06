## exec_protocols/record: the record that carries a document in an image,
## and where each object format places it.
##
## In an image with sections the document travels in a record with the
## layout of an ELF note, the same bytes in every format:
##
## ============ ================================================================
## bytes        content
## ============ ================================================================
## 4            ``namesz`` = 10
## 4            ``descsz``: the descriptor's length, its NUL included, its
##              padding not
## 4            ``type`` = 1
## 12           the owner name ``EXECPROTO``, a NUL, and 2 NULs of padding
## ``descsz``   the descriptor: the document (ending with its empty line),
##              then one NUL
## 0 to 3       NULs that pad the record to a multiple of 4 bytes
## ============ ================================================================
##
## The three words are unsigned 32-bit integers in the image's byte order
## (ELF: ``EI_DATA``; Mach-O: as its magic shows; PE and WebAssembly:
## little-endian). A record starts on a 4-byte boundary, and a section can
## hold several records back to back.
##
## ================ ============================================================
## format           place
## ================ ============================================================
## ELF              a section ``.note.exec-protocols``, ``SHT_NOTE``, flag
##                  ``SHF_ALLOC`` only, alignment 4, in a ``PT_NOTE`` segment
##                  (``readelf -n`` lists it)
## Mach-O           the section ``__xproto`` of the segment ``__TEXT``,
##                  alignment 4
## PE               a section ``.xproto`` of initialized read-only data
## WebAssembly      a custom section ``exec-protocols`` holding one or more
##                  records
## text image       the document alone, its bytes unchanged in the file (a
##                  JavaScript string constant with real LF bytes)
## ================ ============================================================
##
## The layout of an ELF note is the one of the System V gABI, "Note Section"
## (https://refspecs.linuxfoundation.org/elf/gabi4+/ch5.pheader.html#note_section).
##
## Imports: nothing. The writer uses this module at compile time on every
## backend.

const
  noteOwner* = "EXECPROTO"
    ## The owner name of the record.
  noteType* = 1'u32
    ## The record's type under ``noteOwner``.
  fdoOwner* = "FDO"
    ## The owner the UAPI group's notes use. Once the group registers a type
    ## for this record, readers accept ``(fdoOwner, <that type>)`` too; pass
    ## it in ``ReadOptions.extraOwners``. The document does not change.

  elfSectionName* = ".note.exec-protocols"
  machoSegmentName* = "__TEXT"
  machoSectionName* = "__xproto"
  peSectionName* = ".xproto"
    ## PE section names hold at most 8 bytes.
  wasmCustomSectionName* = "exec-protocols"

func padTo4*(n: int): int =
  ## ``n`` rounded up to a multiple of 4.
  (n + 3) and not 3

func ownerField*(owner: string): string =
  ## The owner name as it appears in a record: the name, its NUL, and NULs
  ## up to a multiple of 4.
  result = owner & "\0"
  while result.len mod 4 != 0:
    result.add('\0')

func formatRecord*(document: string; bigEndian = false; owner = noteOwner;
                   noteKind = noteType): string =
  ## The bytes of one record that carries ``document``, with the words in
  ## big-endian order when ``bigEndian`` is set and little-endian otherwise.
  ## ``owner`` and ``noteKind`` are parameters only so that a test can build
  ## the record of another owner; a producer keeps the defaults.
  proc word(v: uint32): string =
    result = newString(4)
    for i in 0 .. 3:
      let shift = if bigEndian: 8 * (3 - i) else: 8 * i
      result[i] = char((v shr shift) and 0xFF)
  let descsz = document.len + 1
  result = word(uint32(owner.len + 1)) & word(uint32(descsz)) &
    word(noteKind) & ownerField(owner) & document & "\0"
  while result.len mod 4 != 0:
    result.add('\0')
