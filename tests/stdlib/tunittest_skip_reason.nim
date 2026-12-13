discard """
  targets: "c js"
"""

# `skipReason` gives an `OutputFormatter` the reason a skipped test passed to
# `skip`, inside `testEnded`: `TestResult` carries the status only. A
# formatter here records, for every test that ends, its status and what
# `skipReason` returns at that moment; the record is checked once the tests
# have run.
#
# Negative controls: a test that passes and one that skips without a reason
# both read "", and so does a test that follows a skipped one, so the reason
# is the ending test's and does not carry over. A test inside another test's
# body has a reason of its own: the enclosing test reads its own reason
# whether the nested test skipped or not.

import std/[assertions, unittest]

type SkipRecorder = ref object of OutputFormatter
  ended: seq[(string, TestStatus, string)]

method testEnded(formatter: SkipRecorder, testResult: TestResult) =
  formatter.ended.add (testResult.testName, testResult.status, skipReason())

let recorder = SkipRecorder()
addOutputFormatter(recorder)

suite "skip reasons":
  test "skipped with a reason":
    skip("no network here")

  test "passes after a skip":
    check true

  test "skipped without a reason":
    skip()

  test "skipped with another reason":
    skip("needs a GPU")

  test "passes":
    check 1 + 1 == 2

suite "nested":
  test "skips, then runs a nested test":
    skip("outer reason")
    test "nested passes":
      check true

  test "passes around a nested skip":
    test "nested skips":
      skip("nested reason")

doAssert recorder.ended == @[
  ("skipped with a reason", TestStatus.SKIPPED, "no network here"),
  ("passes after a skip", TestStatus.OK, ""),
  ("skipped without a reason", TestStatus.SKIPPED, ""),
  ("skipped with another reason", TestStatus.SKIPPED, "needs a GPU"),
  ("passes", TestStatus.OK, ""),
  ("nested passes", TestStatus.OK, ""),
  ("skips, then runs a nested test", TestStatus.SKIPPED, "outer reason"),
  ("nested skips", TestStatus.SKIPPED, "nested reason"),
  ("passes around a nested skip", TestStatus.OK, "")], $recorder.ended

