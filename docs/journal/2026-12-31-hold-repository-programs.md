# A repository's own programs are held until allowed

[日本語](../ja/journal/2026-12-31-hold-repository-programs.md)

**Adopted**, 2026-12-31, for the macOS app and the CLI.

## What was needed

A repository can make git run programs, through hooks and its own `.git/config`. A clone doesn't bring them, but a repository received whole does, such as a zip file or a shared folder.

A test repository with harmless markers showed how little it takes. Looking at its status or a diff ran `core.fsmonitor` and a filter. Plain `git status` does the same.

## Options

- **Ask the user**, and hold the programs until then. It closes the paths that were found, and works the same on every OS.
- **Run the reading in an OS sandbox.** It would also cover flaws in git and gix. It has to be built for each OS, and gets in the way of filters people want, such as Git LFS.

## Decision

- The repository opens at once, with its programs held. A band says so, and Review… lists them.
- Looking works meanwhile. Writing and the network ask first: going on without the programs would skip a hook's checks or a file's conversion.
- The default button keeps them held.
- The answer is kept per repository, on the machine where git runs, and never in the repository.
- It is called "allowing programs", not "trust", because the app already uses that word for signing keys.

## Not adopted

- **Treating repositories opened before as allowed.** It was proposed, so that an update wouldn't bring up many bands at once. They are asked about like any other.
- **Asking again when the settings change.**
- **Asking in the VSCode extension.** VSCode has its own Workspace Trust.
- **The sandbox**, for now. It was left as a possible next step.

## What it costs

- Scripts that commit with the CLI in a repository with hooks need `amonhen programs allow` once.
- While a filter is held, a file can look changed when it isn't.

## Not done yet

The GTK4, Windows, iOS and terminal apps don't have the screens to ask, and run the programs as before.

## What would reopen it

Not recorded.

## Sources

- [#1138](https://github.com/fukusaka/amonhen/pull/1138) (engine and CLI), [#1139](https://github.com/fukusaka/amonhen/pull/1139) (macOS)
- [design.md](../design.md), "Programs a repository sets"
- Notes from the discussion
