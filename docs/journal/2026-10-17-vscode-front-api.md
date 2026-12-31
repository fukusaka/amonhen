# The VSCode extension talks to the shared daemon directly

[日本語](../ja/journal/2026-10-17-vscode-front-api.md)

**Adopted**, 2026-10-17.

## What was needed

The extension had its own code that runs git. It should use the core instead, and History of a large repository must reach TypeScript quickly.

There were two questions: how the extension reaches the core, and in what form large data crosses over.

## Options

How to reach the core:

- **The shared daemon, straight from TypeScript**
- **napi**: load the core into the extension's process
- **The CLI in between**: run it for each request
- **WASM**: run the core inside the extension

The form of the data:

- **JSON** for everything
- **Records**: the core's `repr(C)` records in an `ArrayBuffer`

## Measurements

The linux repository (1.48M commits), Node 26, with `crates/core/examples/transport.rs`.

- **One screen** (256 rows with their text)
  - JSON: 0.51 ms to build, 82 KB, 0.18 ms to read
  - records: 0.013 ms to build, 54 KB, 0.16 ms to read
- **Every row** (dots, lines and IDs)
  - JSON: 1.1 s to build, 137 MB, 0.53 s to read, 386 MB more heap
  - records: 7.8 ms to build, 89 MB, 0.001 ms to read
- **Handing every row to another thread**
  - JSON objects: 1.1 s
  - `ArrayBuffer`: 12 ms to copy, 0.75 ms to transfer

## Decision

- All of the core's work moves into the shared daemon, and the extension connects to it from TypeScript.
- Commands and answers are JSON. Large data is records. Either form is enough for one screen, but only records are for every row.

The CLI goes through the same interface, so it tests what the extension relies on. The contract is in [front.md](../front.md).

## Not adopted

- **napi**: once the core is in the daemon, all it would add is mmap and shared memory. The data is copied between processes on its way to the webview anyway.
- **The CLI in between**: the reason was not recorded.
- **WASM**: left for later, for places where the engine can't run. A build for `wasm32-wasip1` ran in Node, but gix reads packs with mmap, which doesn't work there.

## What followed

- Repeated commands got faster, because the daemon keeps History. On linux, `amonhen log -n 30` takes 0.03 s from the second time, against 0.09 s when each run opens the repository.
- Without a matching engine, the extension still runs on its own git code.

## What would reopen it

Not recorded. For WASM, the likely form was to run only the core's calculations there and leave reading and writing to the extension's git code.

## Sources

- Commits `3c1207926` (the measurement) and `6df6d136f` (the decision and the interface)
- Step 18 of "Implementation order" in [design.md as of 2026-12-31](https://github.com/fukusaka/amonhen/blob/ba7dd70c86f98840d6228edc52cbe2388238e9e2/docs/design.md#implementation-order)
