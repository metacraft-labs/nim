# osproc: give a poDaemon child its own process group on the fork path

## Summary

`startProcess` with `poDaemon` is meant to start the child in a process
group of its own. The `posix_spawn` path does this with
`POSIX_SPAWN_SETPGROUP`. The fork path does not: its child never calls
`setpgid`, so it stays in the caller's group. This PR adds `setpgid(0, 0)`
for `poDaemon` in the fork path's child, before `exec`, so both paths agree.

## Which builds are affected

Since #25206 (first released in v2.4.0) Linux uses `posix_spawn` by default,
so the default build on every POSIX target already gets the group. The fork
path is still taken with `-d:useFork`, and on Linux with `-d:useClone`.
Before v2.4.0 Linux always took it, so on 2.2.x `poDaemon` had no effect on
the process group on Linux.

## Why it matters

A caller that starts a process tree with `poDaemon` and later signals the
group (`kill(-pid, sig)`) to tear the whole tree down gets nothing on the
fork path: the group `pid` does not exist, the call fails with `ESRCH`, and
the grandchildren survive. Signalling the caller's own group instead would
reach the caller.

## The fix

In `startProcessAfterFork`, after the optional `chdir` and before `exec`:

```nim
when not defined(nuttx):
  if poDaemon in data.options:
    if setpgid(0, 0) < 0:
      startProcessFail(data)
```

The `nuttx` guard matches the one around `POSIX_SPAWN_SETPGROUP` on the
spawn path. A failure is reported through the existing error pipe, like a
failed `chdir`.

## Test

`tests/osproc/tdaemon_process_group.nim` runs with the matrix
`; -d:useFork`. It checks that a `poDaemon` child leads its own group and
does not share the parent's, and that a child started without `poDaemon`
stays in the parent's group.

At the base commit the `-d:useFork` entry fails
(`getpgid(pid) == pid ... the child does not lead its own process group`);
with this PR both entries pass. The default entry passes at both.
