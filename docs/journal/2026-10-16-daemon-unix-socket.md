# Unix domain sockets for the shared daemon, not XPC

[日本語](../ja/journal/2026-10-16-daemon-unix-socket.md)

**Adopted**, 2026-10-16.

## What was needed

A daemon on the local machine that several clients (the app, the CLI) share, so that one process holds a repository's History and Undo records.

## Options

- **XPC and shared memory.** The first plan (2026-10-15): snapshots in shared memory handed over once through XPC, and requests and notifications through rings in shared memory, waking the other side only when it sleeps.
- **A Unix domain socket and shared memory.** Small requests go over the socket. Large data goes by mapping a file or shared memory.

## Decision

The Unix domain socket.

- The same thing runs on Linux, and the CLI and the VSCode extension can use it too.
- It is fast enough: a small request takes p50 0.08 ms there and back, against 0.04 ms within one process.
- XPC's way of handing over memory gains nothing, since large data does not go through the socket anyway.

## Not adopted

- **XPC**: for the reasons above.
- **Rings in shared memory for requests**: the socket's delay was measured and was not a problem.

## What followed

- Windows uses named pipes behind the same interface (2026-10-17).
- Diffs hand file contents over in shared memory. On the linux repository, p95 was 6.3 ms, against 9.2 ms when the contents went over the socket.

## What would reopen it

Not recorded.

## Sources

- [design.md](../design.md), "When moving to another process or remote"
- Commits `0c986acf4` (the first plan), `21af8c47c` (the daemon), `0c12f9d46` (the reasons), `175ee561c` (shared memory for diffs), `e0cc2c21a` (named pipes)
