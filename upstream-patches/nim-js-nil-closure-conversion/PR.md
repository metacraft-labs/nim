# jsgen: a nil converted to a closure type is null, not null.bind(null)

## Summary

On the JS backend, converting `nil` to a closure type (`A(nil)` with
`type A = proc ()`) generates `null.bind(null)`, which throws a `TypeError`
when it runs. This PR generates `null` for that closure.

## The bug

```nim
type A = proc ()
proc take(a: A): bool = a.isNil
echo take(A(nil))
```

`nim js -d:nodejs` compiles this, and running it fails:

```
Temporary1 = null.bind(null); Temporary1.ClP_0 = null; Temporary1.ClE_0 = null;
TypeError: Cannot read properties of null (reading 'bind')
```

`transf.generateThunk` turns a conversion of a routine value to a closure
type into `nkClosure(nkHiddenSubConv(<routine>), nil)`. For `A(nil)` the
routine is the nil literal. The `nkClosure` arm of `jsgen.gen` binds the
routine to the environment unconditionally:

```nim
  of nkClosure:
    if jsNoLambdaLifting in p.config.legacyFeatures:
      gen(p, n[0], r)
    else:
      ...
      lineF(p, "$1 = $2.bind($3); $1.ClP_0 = $2; $1.ClE_0 = $3;$n", ...)
```

## Impact

Any JS program that passes or stores `A(nil)` for a closure type crashes at
that point. `tests/stdlib/ttables.nim` contains such a call in its #23587
block (`repo.getOrDefault(uint32(1), A(nil))`). That test runs on C only, so
it hasn't caught this; run on the JS target it fails with the `TypeError`
above. Release 2.2.4 generates the same code.

## The fix

When the closure's routine is the nil literal, either directly or under a
conversion, the `nkClosure` arm now generates `null`. That is how the JS
backend already represents a nil closure: `isNil` compares it with `null`,
and a nil closure variable is initialised to `null`.

An alternative was to stop `generateThunk` from building a closure out of
`nil` at all. That would change the C backend's AST for the same code too.
The defect is specific to JS code generation, so the change stays there.

## Tests

`tests/js/tnil_closure_conv.nim` checks `A(nil)` passed to a proc, assigned
to a `let`, and used as the default of `Table.getOrDefault`, each of which
must be `nil`.

```
./koch boot -d:release
testament r tests/js/tnil_closure_conv.nim
testament --targets:"c js" r tests/stdlib/ttables.nim
```

At the base commit the new test FAILS with the `TypeError` above, and
`tests/stdlib/ttables.nim` FAILS on `js` (`--mm:refc` and `--mm:orc`) while
passing on `c`. With this PR, both tests PASS on every target they were run
on. `testament cat js` passes 252 of 252 at the base and 254 of 254 with
this PR (the new test is the difference).

<!-- PR: https://github.com/nim-lang/Nim/pull/XXXX -->
