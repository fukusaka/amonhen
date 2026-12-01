# Release

[日本語](ja/release.md)

How releases are made, and signing, notarization and build provenance attestation.

## Tags and snapshot

- Pushing a `v<number>` tag (such as `v0.2.0`) makes GitHub Actions publish to the Release the app zip, the GTK4 app's tar.gz, .deb and .rpm files (Linux x86_64,
  aarch64), plus engine-only
  tar.gz files (macOS arm64, Linux x86_64, Linux aarch64) and zip files (Windows x86_64, aarch64). The tag must match
  `workspace.package.version` in `Cargo.toml`, CI must have passed on the tagged commit, and `CHANGELOG.md` must have a
  section for the version with a short summary paragraph under its heading (the summary becomes the Release
  notes, with a link to the whole CHANGELOG). Once those checks pass, the release waits for approval in the
  `release-approval` environment (its required reviewer approves on the workflow run's page) before anything is
  signed or published; the same goes for `vscode-v*` tags. Snapshots don't wait.
- The release isn't compiled again on the tag: when a commit on main raises `workspace.package.version` (and that
  version has no tag yet), main's CI compiles the stable release instead of a snapshot, without signing it
  (`scripts/ci-release-commit.sh`), and after approval the tag's workflow assembles, signs and notarizes what it
  compiled. So tag the commit that raised the version; a tag on any other commit, or after 30 days, compiles the
  release again.
- Each tree (the files of a commit) is tested once. A PR's CI tests the PR merged into main and marks that tree as
  tested; when the merge commit on main has the same tree (main hasn't moved since), or differs from an already
  tested parent only in documents, main's CI skips the tests and still passes (`scripts/ci-tested-tree.sh`). CodeQL
  runs on main and weekly, not on PRs.
- On main, CI skips the macOS tests of a commit that main has already moved past by the time a macOS runner
  picks it up (the run still passes; the newer commit's CI tests it), to keep the few macOS runners free. So tag
  main's tip, or a commit whose macOS jobs actually ran (or whose tree was tested in its PR).
- Everything is built by `.github/workflows/build.yml`: each engine on a machine of its own OS and CPU, run there once
  (`scripts/check-engine.sh`) before it is shipped; the GTK4 app on Ubuntu 24.04 for each Linux CPU with the Linux engines put in
  for SSH (`scripts/package-gtk4.sh`); the app compiled on macOS in parallel (`scripts/compile-app.sh`); then assembled and signed (`scripts/package-app.sh`). Locally, `scripts/build-app.sh`
  does the same in one go.
- The VSCode extension uses `vscode-v*` tags and publishes a .vsix with the engine bundled (see
  [VSCode extension](#vscode-extension) below).
- Whenever CI (`ci.yml`) passes on main and the commit is still main's tip (otherwise the newer commit's CI makes it;
  a commit that raises the version gets the stable compile above instead),
  a pre-release named `snapshot` is recreated from that commit (app, engine,
  extension; the version is `<next patch>-snapshot.<commit count>+<sha>`, or `<version>-snapshot.…` between bumping
  the version and tagging it, so a snapshot always sorts below the stable release after it). The Windows engines are built alongside the
  macOS build, and a last job bundles and publishes everything.
- Changes go in [CHANGELOG.md](../CHANGELOG.md) (one file, with sections for the app and engine and for the VSCode
  extension). Before tagging, rename that section's `Unreleased` to the version and date, write a short summary under it, and commit it.
  A released section stays as it was at its tag: CI (`scripts/check-changelog.sh`) fails if one changes later. Merging
  a branch made before a release puts its `Unreleased` entries into the released section, since that heading is now
  the version; move them to a new `Unreleased` section.
- After a release, check it on a real Windows machine with `scripts/check-windows.ps1` (see
  [windows.md](windows.md#checking-a-release-on-the-machine)).

## VSCode extension

| Channel | When it is built | Version |
| --- | --- | --- |
| stable | On pushing a `vscode-v*` tag (separate from the app and engine's `v*`) | `x.y.z` |
| snapshot | Whenever CI passes on main's tip (put on the same `snapshot` pre-release as the app and engine) | `x.y.(z+1)-snapshot.<number of apps/vscode commits since the last release>+<sha>` |

A snapshot is treated as a pre-release of the next patch (or of the version itself between bumping it and tagging it), so installing a stable release is judged newer than the snapshot.

The engines bundled in a stable `.vsix` are built in snapshot mode, since the extension is released
apart from the engine: they carry a snapshot version, and the macOS one is still signed with Developer ID and notarized.
`vscode-release.yml` takes the ones main's CI built for the tagged commit's snapshot, and builds them again only when
there are none (main had moved on, or the build has expired after 7 days).
The `.vsix` also bundles the drawing helper `amonhen-render` for each engine platform (`dist/render`, built and checked
with the engines and signed and notarized the same way on macOS); it is never put in the app or the engine archives.

Steps to cut a stable release:

1. In the "VSCode extension" section of [CHANGELOG.md](../CHANGELOG.md), change `Unreleased` to a heading with the version and date being released, write a short summary under it, and commit it
2. Include `(cd apps/vscode && npm version patch --no-git-tag-version)` in the same commit as 1.
3. Push to main, and once CI has passed: `git tag vscode-v<version> && git push origin vscode-v<version>` (the release
   checks that CI passed on the tagged commit and takes the notes from that CHANGELOG section)

## Landing page

The landing page (<https://fukusaka.github.io/amonhen/>, English and Japanese) is in `site/`. `scripts/build-site.sh`
fills in the latest stable versions of the app and the VSCode extension, and `.github/workflows/pages.yml` publishes
it to GitHub Pages when `site/` changes on main. Both release workflows run it again at the end, so its download links
follow each stable release with nothing to do by hand. To look at it locally:
`scripts/build-site.sh /tmp/site && python3 -m http.server -d /tmp/site`.

## Licenses

The app (`Contents/Resources`), every engine archive and the `.vsix` include `LICENSE-MIT`, `LICENSE-APACHE`, `NOTICE`
and `THIRD-PARTY-NOTICES.md`, the licenses of the dependencies built into them (generated with cargo about from
`about.toml`; musl libc is added by hand in `about.hbs`). CI fails if a dependency uses a license not allowed in
`deny.toml`.

## Build provenance attestation

Files in a Release carry an attestation (artifact attestations) of which commit of this repository and which CI run
built them (for releases after v0.1.0).

```sh
gh attestation verify Amon-Hen-0.2.0.zip --repo fukusaka/amonhen
```

## Signing and notarization (macOS)

The signing and notarization secrets live in the `release` environment, which only `main` and the `v*` and `vscode-v*`
tags may use. Stable releases also need approval in the `release-approval` environment (no secrets; the repository
owner as its required reviewer) before the build that reads them starts.

If the `release` environment's secrets hold a Developer ID Application certificate and an App Store Connect API key,
the app and the macOS engine are signed with Developer ID and submitted to Apple for notarization (the result is stapled
to the app). Even when downloaded with a browser, it opens as is. Stable releases, snapshots and the engine bundled in
stable extension releases are all notarized. `scripts/notarize.sh` checks that each submission comes back Accepted, and
otherwise prints Apple's log and fails the build (a standalone engine has no ticket stapled, so nothing else would
notice).

```sh
base64 -i DeveloperID.p12 | gh secret set AMONHEN_CERT_P12 --env release
gh secret set AMONHEN_CERT_PASSWORD --env release
gh secret set AMONHEN_CERT_NAME --env release --body "Developer ID Application: Name (Team ID)"
base64 -i AuthKey_XXXXXXXXXX.p8 | gh secret set AMONHEN_NOTARY_KEY --env release
gh secret set AMONHEN_NOTARY_KEY_ID --env release --body "<Key ID>"
gh secret set AMONHEN_NOTARY_ISSUER --env release --body "<Issuer ID>"
```

Recreate the Developer ID certificate before it expires (currently about 1 year) and replace `AMONHEN_CERT_P12` and
`AMONHEN_CERT_PASSWORD`. The workflows that call `build.yml` pass the secrets with `secrets: inherit` (without it they
are empty there), and CI stops when they are empty instead of building ad-hoc. Locally, builds without them are ad-hoc
signed, and passing a certificate name in
`AMONHEN_SIGN_IDENTITY` signs with that certificate. The Windows and Linux engines are not signed (see below).

### The update signing key (Sparkle)

The app updates itself with Sparkle (see "Auto-update (Sparkle 2)" in `docs/design.md`), and every update is signed with
an EdDSA key. Make the key pair once with Sparkle's `generate_keys` (SwiftPM puts it in `apps/macos/.build/artifacts`
after a build): it prints the public key and keeps the private key in the login keychain, under the account `amonhen`
(Sparkle's default `ed25519` is shared by every app that signs with Sparkle on the Mac). Export the private key into
the `release` environment's secret through a temporary file outside the repository (so it cannot be committed) and
delete the file, keep the key in the keychain or another backup (without it, installed copies can no longer be
updated), and commit the public key as `apps/macos/sparkle-public-key.txt`.

```sh
apps/macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account amonhen
dir=$(mktemp -d)
apps/macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account amonhen -x "$dir/key"
gh secret set AMONHEN_SPARKLE_KEY --env release < "$dir/key"
rm -rf "$dir"
apps/macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account amonhen -p > apps/macos/sparkle-public-key.txt
```

Without the secret, the zip is not signed and the release is left out of the feed. Without the public key file, the app
has no feed and does not check for updates.

## Windows engines are not signed

The Windows engines are left unsigned for now. Checked in October 2026 with v0.2.5 and vscode-v0.2.3 on Windows 11 Pro:

- Windows adds the Mark of the Web to a zip downloaded with a browser. Explorer's Extract All carries it over to
  `amonhen.exe`; `Expand-Archive` (Windows PowerShell 5.1 and PowerShell 7) doesn't. `Invoke-WebRequest` and `curl`
  don't add it in the first place.
- SmartScreen ("Windows protected your PC") appears only when a marked `amonhen.exe` is started from Explorer
  (double-click). Started from a terminal, even a marked one runs without a warning.
- `amonhen.exe install` writes the engine into `%LOCALAPPDATA%\amonhen` as a new file, so the installed engine (the CLI
  and the shared daemon) has no mark.
- The engines bundled in the .vsix have no mark (also over Remote-SSH), and the extension starts them without a warning.
- Smart App Control (Windows 11) blocks unsigned executables wherever they come from, the bundled engine included. It
  used to be available only on a clean install; recent Windows updates let it be turned on without one. It was off
  on the machine checked.

Signing was weighed against what it would change:

- Azure Artifact Signing (formerly Trusted Signing, $9.99 a month) takes individuals only in the US and Canada.
- An individual (IV/OV) certificate with cloud signing usable from CI (such as SSL.com eSigner) costs about $300 a year,
  and certificates now last at most 460 days.
- Signing doesn't remove the SmartScreen warning at once (EV no longer does either): the reputation still has to build
  up. What it would fix is Smart App Control blocking the engine.

Reconsider when Smart App Control blocks the engine for a user, when Artifact Signing accepts individuals outside the US
and Canada, or when a Windows FE (an app started by double-click) is released.
