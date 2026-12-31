<h1><img src="docs/images/banner.png" alt="Amon Hen"></h1>

[![CI](https://github.com/fukusaka/amonhen/actions/workflows/ci.yml/badge.svg)](https://github.com/fukusaka/amonhen/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/fukusaka/amonhen?filter=!vscode-*)](https://github.com/fukusaka/amonhen/releases/latest)
[![License](https://img.shields.io/badge/license-MIT%20OR%20Apache--2.0-blue)](#license)

[Website](https://fukusaka.github.io/amonhen/) · [日本語](README.ja.md)

A quick, responsive Git GUI. What I want, built by hand.

![This repository in Amon Hen: History, the details of the v0.2.17 release commit and its diff](docs/images/history.png)

## Features

- **History** — Browse commits with a branch graph. Search them. Reword, squash, reorder, cherry-pick or revert them. Save them as patches, and apply patches from mail or a diff. Export a commit's files as a zip or tar.gz file, or save commits as a bundle that git can clone.
- **Line-by-line commits** — Pick exactly which lines go into a commit, and throw away the ones you don't want.
- **Undo** — Most operations can be undone, including rewriting history and dropping a stash.
- **Merge editor** — Resolve conflicts with both sides and the result in view.
- **Command line and VSCode** — The same features are available as the `amonhen` command and as a VSCode extension.
- **Over SSH** — Repositories on other machines work just like local ones.

> [!WARNING]
> This is a work in progress. Features, file formats and commands may change without notice, and it comes with no
> warranty. Keep backups of repositories that matter to you.

## Installation

On a Mac (macOS 14.4 or later, Apple silicon):

1. Download the latest [`Amon-Hen-<version>.zip`](https://github.com/fukusaka/amonhen/releases/latest).
2. Unzip it and move `Amon Hen.app` into `/Applications`.
3. Open it.

On Linux (x86_64 or arm64; Ubuntu 24.04, Debian 13, Fedora 40 or later), the GTK4 app is still early:

1. Download the latest `amonhen-gtk-<version>-linux-<cpu>.deb` (Ubuntu, Debian) or `.rpm` (Fedora and others) from
   [Releases](https://github.com/fukusaka/amonhen/releases/latest).
2. Install it with `sudo apt install ./<file>.deb` or `sudo dnf install ./<file>.rpm`. This also installs GTK,
   libadwaita and git.
3. Open Amon Hen from the app list, or run `amonhen-gtk`.

For checking the packages, a tar.gz for Linux without root, the command line, Windows (command line), the VSCode
extension, development builds and install scripts, see [Installation](docs/install.md).

## Documents

- [Installation](docs/install.md)
- [Usage](docs/usage.md): the app, repositories over SSH, the command line
- [VSCode extension](apps/vscode)
- [Front-end features](docs/frontends.md): what the macOS app, the GTK4 app, the VSCode extension and the CLI each have
- [Icons](docs/icons.md): the icons every front end shares, and how they were decided
- [Design](docs/design.md), and how [the VSCode extension](docs/vscode.md) and
  [the engine's protocol](docs/front.md) are built
- [Measurements](docs/measurements.md): what was measured, and what it led to
- [Development](docs/development.md), [a Windows machine](docs/windows.md) and [making a release](docs/release.md)
- [Changelog](CHANGELOG.md)

## License

[MIT](LICENSE-MIT) or [Apache License 2.0](LICENSE-APACHE), at your option.
