# nim-exec-protocols, vendored

`std/unittest` writes the Executable Protocol Note of a test-only program
(`-d:entrypoint=tests`) through these modules. A standard library module
cannot import a Nimble package, so the modules it needs are kept here, in
the repository, and `lib/pure/unittest.nim` imports them by a path relative
to itself.

- Source: <https://github.com/metacraft-labs/nim-exec-protocols>
- Revision: `09347aac2307ed4dd0d6554c79a307dc23811812` (2026-12-06)
- License: Apache-2.0, in `LICENSE` next to this file.
- Files: `src/exec_protocols/{ids,payload,record,writer,registry}.nim`,
  byte for byte as they are at that revision. The reader
  (`src/exec_protocols/reader.nim`) and the umbrella module are not
  vendored: the standard library only writes the note.
- Git blob ids at that revision, as `git ls-tree <revision> LICENSE
  src/exec_protocols/` in nim-exec-protocols lists them for these files:

  ```
  d9a10c0d8e868ebf8da0b3dc95bb0be634c34bfe LICENSE
  8be276ab2c6aaf30b446c18ee22aaaf67029946e src/exec_protocols/ids.nim
  8c2750befd38b8a819400968fa47ecb03c0e6902 src/exec_protocols/payload.nim
  7b608d161d17972dec576c59ff15d6df0b55422d src/exec_protocols/record.nim
  e95567dc1b383a33058274c20227a65a113fabef src/exec_protocols/registry.nim
  50038a2e5592494c8b4a6679ce84b29741e3e9fb src/exec_protocols/writer.nim
  ```

The files are committed, unlike the other trees under `dist/` (koch's
clones, and the dev shell's links to the compiler's sibling checkouts),
because every program that imports `std/unittest` may need them: a Nim
installation is this tree's `lib/`, `config/` and `dist/`, and a builder
that assembles one from a source archive gets this copy with it.

The registry keeps its state in the compiler's `std/macrocache` under
versioned keys, so this copy and the package, when a program also imports
it, share one registry and the program carries one note.

## Updating

Move the copy with the revision the workspace pins for nim-exec-protocols,
never edit it here (a defect is fixed upstream first):

```sh
rev=<new revision>
for m in ids payload record writer registry; do
  git -C ../nim-exec-protocols show "${rev}:src/exec_protocols/$m.nim" \
    > dist/nim-exec-protocols/src/exec_protocols/$m.nim
done
git -C ../nim-exec-protocols show "${rev}:LICENSE" > dist/nim-exec-protocols/LICENSE
```

(Keep the braces in `${rev}`: zsh reads `$rev:s…` as a substitution
modifier, and every file then receives the commit message instead.)

then update the revision and the blob ids above (`git -C ../nim-exec-protocols
ls-tree "$rev" LICENSE src/exec_protocols/`).
`tests/stdlib/tunittest_exec_protocol.nim` checks that every file of the
copy has its listed blob id (`git hash-object`), so a local edit fails it,
and, when a `nim-exec-protocols` checkout sits next to this repository,
that the ids are the package's at the revision.
