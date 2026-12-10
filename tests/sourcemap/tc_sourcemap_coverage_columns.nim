discard """
  action: "run"
  targets: "c"
"""

## Unit test for the coverage check of `sourcemap_coverage_helpers`.
##
## Source Map V3 segments are points. A segment covers its own Nim
## position and the positions after it on the same Nim line, up to the
## next segment of a different position on that line. A position that
## precedes every segment of its line is therefore not covered, even
## though the line has segments: the segment at column 50 of a line
## says nothing about the expression at column 2.
##
## The test writes a `.c.map` sidecar with the compiler's own VLQ
## encoder, reads it back through the helper's `collectAllMaps`, and
## queries `buildIndex` / `isCovered` directly.

# `buildIndex` and `isCovered` are private to the helper, so include it
# (which imports `std/json` and `std/os` here too).
include sourcemap_coverage_helpers

import std/assertions
from compiler/sourcemap_vlq import encodeSegment

type
  Segment = tuple[genLine, genCol, origLine, origCol: int]
    ## A V3 segment into source 0, with 0-based lines and columns.

const
  testsDir = currentSourcePath().parentDir
  buildDir = testsDir / "build_tc_sourcemap_coverage_columns"

  # Listed in generated order. Nim line N is V3 line N - 1.
  segments: seq[Segment] = @[
    (genLine: 0, genCol: 0, origLine: 1, origCol: 0),   # Nim 2:0
    (genLine: 1, genCol: 2, origLine: 2, origCol: 50),  # Nim 3:50, the only one on line 3
    (genLine: 2, genCol: 2, origLine: 3, origCol: 2),   # Nim 4:2
    (genLine: 3, genCol: 2, origLine: 5, origCol: 20),  # Nim 6:20
    (genLine: 3, genCol: 9, origLine: 5, origCol: 8),   # Nim 6:8
    (genLine: 4, genCol: 2, origLine: 5, origCol: 8),   # Nim 6:8 again
  ]

proc encodeMappings(segs: openArray[Segment]): string =
  ## The V3 `mappings` string: `;` between generated lines, `,` between
  ## the segments of a line, every field relative to the previous
  ## segment's, the generated column restarting on each line.
  var genLine, genCol, origLine, origCol = 0
  var lineHasSegment = false
  for s in segs:
    while genLine < s.genLine:
      result.add ';'
      inc genLine
      genCol = 0
      lineHasSegment = false
    if lineHasSegment: result.add ','
    result.add encodeSegment(s.genCol - genCol, 0,
                             s.origLine - origLine, s.origCol - origCol)
    genCol = s.genCol
    origLine = s.origLine
    origCol = s.origCol
    lineHasSegment = true

proc main() =
  let nimSrc = buildDir / "prog.nim"
  let mapPath = buildDir / "prog.c.map"
  removeDir(buildDir)
  createDir(buildDir)
  writeFile(mapPath, $(%*{
    "version": 3,
    "file": "prog.c",
    "sources": [nimSrc],
    "sourcesContent": nil,
    "names": [],
    "mappings": encodeMappings(segments)
  }))

  let collected = collectAllMaps(buildDir, nimSrc)
  doAssert collected.segments.len == segments.len,
    "the map decodes to " & $collected.segments.len & " segments, not " &
      $segments.len
  for i, s in segments:
    let d = collected.segments[i]
    doAssert (d.genLine, d.genCol, d.sourceIdx, d.origLine, d.origCol) ==
      (s.genLine, s.genCol, 0, s.origLine, s.origCol),
      "segment " & $i & " decodes to " & $d

  let idx = buildIndex(collected.segments)

  # Line 3: its only segment is at column 50.
  doAssert not idx.isCovered(3, 2),
    "(3, 2) precedes the only segment of line 3, at column 50"
  doAssert not idx.isCovered(3, 49)
  doAssert idx.isCovered(3, 50)
  doAssert idx.isCovered(3, 75)

  # The segments of other lines cover nothing on line 3, the one on the
  # line before it included, which immediately precedes line 3's
  # segment in the generated code too.
  doAssert idx.isCovered(2, 0)
  doAssert idx.isCovered(2, 70)
  doAssert not idx.isCovered(4, 0)
  doAssert not idx.isCovered(4, 1)
  doAssert idx.isCovered(4, 2)
  doAssert not idx.isCovered(5, 0)
  doAssert not idx.isCovered(1, 0)

  # Line 6: segments at columns 20 and 8 (twice), generated out of
  # source order. Each column covers up to the next one.
  doAssert not idx.isCovered(6, 7)
  doAssert idx.isCovered(6, 8)
  doAssert idx.isCovered(6, 19)
  doAssert idx.isCovered(6, 20)
  doAssert idx.isCovered(6, 40)

  echo "Sourcemap coverage column test passed"

when isMainModule:
  try:
    main()
  finally:
    removeDir(buildDir)
