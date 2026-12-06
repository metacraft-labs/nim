# transf: map a checked field argument of an inline iterator like a field

## Summary

When an inline iterator is called on a field of a case object, for example
`pairs(node.fields)` on a `JsonNode`, the iterator's parameter is bound to a
temporary *copy* of the field instead of to the field itself. Plain fields
are not copied. This PR maps a checked field access the same way as a plain
one, which removes a whole-table copy per walk and makes the two kinds of
field behave the same.

## The bug

`compiler/transf.nim`, `putArgInto`, decides how each argument of an inlined
iterator is bound:

```nim
  case arg.kind
  of nkEmpty..nkNilLit:
    result = paDirectMapping
  of nkDotExpr, nkDerefExpr, nkHiddenDeref:
    result = putArgInto(arg[0], formal)
  ...
  else:
    if skipTypes(formal, abstractInst).kind in {tyVar, tyLent}: result = paVarAsgn
    else: result = paFastAsgn
```

A field of a case object is `nkCheckedFieldExpr` (the `nkDotExpr` plus the
discriminant check). It has no case, so it falls to `paFastAsgn`, and
`transformFor` binds the parameter to a fresh temporary with `nkFastAsgn`:

- On the JS backend that assignment is a deep `nimCopy` of the field.
- On C it is a bitwise copy inside a proc, but a full `=copy` of the field
  when its root is a global.

## Impact

- **Performance.** Every `for k, v in node` / `for v in node.fields.values`
  over a `JsonNode` object copies the whole `OrderedTable`, keys included,
  even when the keys are never read, so the cost grows with the key length.
  Inside a proc, the JS backend's cursor inference already elides this copy.
  At module scope, and wherever cursor inference does not apply, the copy
  remains. Measured at the base commit, 20 walks of a 1000-member object at
  module scope, best of five, `-d:release` (JS under Node 20):

  | backend | key length | base | with this PR |
  |---|---|---|---|
  | JS | 1 byte | 12.4 ms | 6.9 ms |
  | JS | 4000 bytes | 930 ms | 0.95 ms |
  | C | 1 byte | 0.83 ms | 0.15 ms |
  | C | 4000 bytes | 7.3 ms | 0.14 ms |

- **Semantics.** Iterating a checked field sees a snapshot, while iterating
  an ordinary field sees the live object. A loop body that updates the table
  in place therefore behaves differently depending only on whether the
  field happens to sit inside a `case`.

## The fix

`nkCheckedFieldExpr` joins `nkDotExpr` in `putArgInto`, so its root decides
the mapping exactly as it does for an unchecked field. The discriminant
check is not lost; it runs at each access in the iterator body, as for any
other use of the field.

Alternatives considered:

- Keep the temporary but make it a shallow alias on JS. That fixes the cost
  on one backend only, and keeps the snapshot-versus-live difference.
- Change the stdlib (`json.pairs` through `mpairs`/`mvalues`). That fixes
  one caller; every other case-object iterator keeps the copy.

## Tests

`tests/iter/titer_checked_field_arg.nim` (targets `c js`, plain and
`-d:release`):

- iterating `n.t.pairs`, where `t` is a field in a `case` branch, sees an
  in-place update made by the loop body, as an ordinary field does;
- iterating a checked `seq` field works, and iterating the field of the
  wrong branch still raises `FieldDefect`;
- on JS, `values` over a checked table field yields the table's own entries
  (checked by object identity), not copies;
- it prints, without asserting, the walk times for 1-byte and 4000-byte keys.

```
./koch boot -d:release
testament r tests/iter/titer_checked_field_arg.nim
```

At the base commit all four configurations FAIL
(`titer_checked_field_arg.nim(35, 3) seen == @[1, 20]` gets `@[1, 2]`). With
this PR all four PASS. Nothing else changes: `testament cat iter` passes 98
of 98 at the base and 102 of 102 with this PR (the extra four are the new
test), and `testament cat js` passes 252 of 252 in both.

## How it was found

Profiling a JS application that walks large JSON documents showed most of the
time in `nimCopy` under `json.pairs`, with the cost growing with key length.

<!-- PR: https://github.com/nim-lang/Nim/pull/XXXX -->
