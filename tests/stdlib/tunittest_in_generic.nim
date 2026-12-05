discard """
  output: '''
[Suite] conformance
  [OK] holds
'''
"""

# `test` inside a generic, instantiated from a module that does not import
# std/unittest: the template's own symbols (`TestStatus`) must be bound in
# unittest, not looked up where the generic is instantiated.
import ./munittest_in_generic

conformance(1)
