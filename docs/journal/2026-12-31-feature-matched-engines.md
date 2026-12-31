# Engines matched by what they can do

[日本語](../ja/journal/2026-12-31-feature-matched-engines.md)

**Adopted**, 2026-12-31. It replaces two earlier ways.

## What was needed

An app talks to an engine on an SSH host, and to the shared daemon on the same machine. The two can be of different versions. A request is sent as a position in a list, so an engine with another list misreads it instead of refusing it.

## What was tried before

- **A protocol number, raised by hand** (until 2026-10-25). Two branches developed side by side both took 30 for different shapes ([#62](https://github.com/fukusaka/amonhen/pull/62), [#63](https://github.com/fukusaka/amonhen/pull/63)). When someone forgot to raise it, a different shape got through.
- **Only the same build** (2026-10-25 to 2026-12-31), by a fingerprint of the sources. This was safe. But every release sent a new engine to every SSH host, though most releases don't change the requests. An app and a VSCode extension of different versions each ran a daemon of their own.

## Decision

- Every request has a name, its feature. The engine answers the greeting with its names in order, and each request is sent at the engine's own position.
- A request the engine lacks is refused before it is sent, and only that function is unavailable. Without a required one, the connection is refused.
- When the shape of a request changes, its name changes. A test compares the shapes with a record and fails otherwise.
- Released versions share one local daemon. An older one is asked to retire, and goes when its last client leaves.

How it works in detail is in [design.md](../design.md#which-builds-work-together).

## What it costs

- A change of meaning without a change of shape is not caught by the test.
- Engines up to 0.5.0 have no list and are replaced once.
- The gate for paired devices still takes only the same build.

## What would reopen it

Not recorded.

## Sources

- [#1135](https://github.com/fukusaka/amonhen/pull/1135) and [#1136](https://github.com/fukusaka/amonhen/pull/1136)
- Commit `3fbf63f54`, merged with [#81](https://github.com/fukusaka/amonhen/pull/81), for the fingerprint
