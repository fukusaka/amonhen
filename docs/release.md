# Release

[日本語](ja/release.md)

How releases are made, and signing, notarization and build provenance attestation.

## Tags and snapshot

| What | When | Where |
| --- | --- | --- |
| App and engine | On pushing a `v<number>` tag, such as `v0.2.0` | Its Release |
| VSCode extension | On pushing a `vscode-v*` tag ([below](#vscode-extension)) | Its Release |
| Snapshot of all three | Whenever CI (`ci.yml`) passes on main's tip | The pre-release `snapshot`, recreated each time |

**Files in an app and engine Release:**

- the app's zip, and its signature for the updater (`.zip.sparkle`)
- the GTK4 app's tar.gz, .deb and .rpm (Linux x86_64, aarch64)
- the engine alone, as tar.gz (macOS arm64, Linux x86_64, Linux aarch64) and zip (Windows x86_64, aarch64)

### Before tagging

- The tag matches `workspace.package.version` in `Cargo.toml`.
- CI has passed on the tagged commit.
- `CHANGELOG.md` has a section for the version, with a short summary paragraph under its heading. The summary becomes the Release notes, with a link to the whole CHANGELOG.

Once those are checked, the release waits for approval in the `release-approval` environment, before anything is signed or published. Its required reviewer approves on the workflow run's page. `vscode-v*` tags wait too, and snapshots don't.

**Tag the commit that raised the version.** Another one takes longer, for these reasons:

- **The release isn't compiled again on the tag.** When a commit on main raises the version, and it has no tag yet, main's CI compiles the stable release instead of a snapshot, without signing it (`scripts/ci-release-commit.sh`). After approval the tag's workflow assembles, signs and notarizes that.
- **A tag on any other commit**, or after 30 days, compiles the release again.

**Check that its macOS tests ran.** Nothing does this for you: CI also passes when it skipped them because main had moved on (see below). Tag main's tip, or a commit whose macOS jobs ran or whose tree was tested in its PR.

### What CI skips

- **Each tree is tested once.** A tree is the files of a commit. A PR's CI tests the PR merged into main, and marks that tree as tested. main's CI skips the tests, and still passes, when its tree is the same, or differs from a tested parent only in documents (`scripts/ci-tested-tree.sh`).
- **CodeQL** runs on main and weekly, not on PRs.
- **macOS tests of a commit main has already moved past** are skipped when a macOS runner picks it up, to keep the few runners free. The run still passes, and the newer commit's CI tests it.

### How it is built

`.github/workflows/build.yml` builds everything. Locally, `scripts/build-app.sh` does the same in one go.

- **Engines**: each on a machine of its own OS and CPU, and run there once before it is shipped (`scripts/check-engine.sh`).
- **The GTK4 app**: on Ubuntu 24.04 for each Linux CPU, with the Linux engines put in for SSH (`scripts/package-gtk4.sh`).
- **The macOS app**: compiled in parallel (`scripts/compile-app.sh`), then assembled and signed (`scripts/package-app.sh`).

### Snapshots

- **The version** is `<next patch>-snapshot.<commit count>+<sha>`. Between bumping the version and tagging it, it is `<version>-snapshot.…`. So a snapshot always sorts below the stable release after it.
- **Only main's tip gets one.** When main has moved on, the newer commit's CI makes it. A commit that raises the version gets the stable compile instead.
- **The Windows engines** are built alongside the macOS build, and a last job bundles and publishes everything.

### The CHANGELOG

[CHANGELOG.md](../CHANGELOG.md) is one file, with sections for the app and engine and for the VSCode extension.

- **Before tagging**, rename that section's `Unreleased` to the version and date, write a short summary under it, and commit it.
- **A released section stays as it was at its tag.** CI fails if one changes later (`scripts/check-changelog.sh`).
- **A branch made before a release** puts its `Unreleased` entries into the released section when merged, since that heading is now the version. Move them to a new `Unreleased` section.

### After a release

Check it on a real Windows machine with `scripts/check-windows.ps1` (see [windows.md](windows.md#checking-a-release-on-the-machine)).

## VSCode extension

| Channel | When it is built | Version |
| --- | --- | --- |
| stable | On pushing a `vscode-v*` tag (separate from the app and engine's `v*`) | `x.y.z` |
| snapshot | Whenever CI passes on main's tip (put on the same `snapshot` pre-release as the app and engine) | `x.y.(z+1)-snapshot.<number of apps/vscode commits since the last release>+<sha>` |

A snapshot is treated as a pre-release of the next patch, or of the version itself between bumping it and tagging it. So a stable release is judged newer than the snapshot.

**What the stable `.vsix` bundles:**

- **The engines**, built in snapshot mode, since the extension is released apart from the engine. They carry a snapshot version. The macOS one is still signed with Developer ID and notarized.
  - `vscode-release.yml` takes the ones main's CI built for the tagged commit's snapshot. It builds them again only when there are none: main had moved on, or the build has expired after 7 days.
- **The drawing helper** `amonhen-render` for each engine platform (`dist/render`). It is built, checked, signed and notarized with the engines, and never put in the app or the engine archives.

**To cut a stable release:**

1. In the "VSCode extension" section of [CHANGELOG.md](../CHANGELOG.md), change `Unreleased` to a heading with the version and date, and write a short summary under it.
2. Run `(cd apps/vscode && npm version patch --no-git-tag-version)`, and put both in the same commit.
3. Push to main. Once CI has passed, run `git tag vscode-v<version> && git push origin vscode-v<version>`. The release checks that CI passed on the tagged commit, and takes the notes from that CHANGELOG section.

## Landing page

The landing page (<https://fukusaka.github.io/amonhen/>, English and Japanese) is in `site/`.

- **Publishing**: `.github/workflows/pages.yml` publishes it to GitHub Pages when `site/`, `docs/images/` or `scripts/build-site.sh` changes on main, and after each snapshot and release. It publishes the updater's feeds (`appcast.xml`, `appcast-snapshot.xml`) too.
- **The download links**: `scripts/build-site.sh` fills in the latest stable versions of the app and the VSCode extension. The links follow each stable release, as both release workflows publish the page again at the end.
- **Looking at it locally**: `scripts/build-site.sh /tmp/site && python3 -m http.server -d /tmp/site`

## Licenses

The app (`Contents/Resources`), every engine archive and the `.vsix` include these:

- `LICENSE-MIT`, `LICENSE-APACHE` and `NOTICE`
- `THIRD-PARTY-NOTICES.md`: the licenses of the dependencies built into them. cargo about generates it from `about.toml`, and musl libc is added by hand in `about.hbs`.

CI fails if a dependency uses a license not allowed in `deny.toml`.

## Build provenance attestation

Files in a Release carry an attestation (artifact attestations) of which commit of this repository and which CI run built them, for releases after v0.1.0.

```sh
gh attestation verify Amon-Hen-0.2.0.zip --repo fukusaka/amonhen
```

## Signing and notarization (macOS)

The app and the macOS engine are signed with Developer ID, and submitted to Apple for notarization. The result is stapled to the app, so it opens as is even when downloaded with a browser. That holds for stable releases, snapshots, and the engine bundled in stable extension releases.

- **The secrets** live in the `release` environment, which only `main` and the `v*` and `vscode-v*` tags may use: a Developer ID Application certificate and an App Store Connect API key.
- **Stable releases** also need approval in the `release-approval` environment before the build that reads them starts. It has no secrets, and the repository owner is its required reviewer.
- **`scripts/notarize.sh`** checks that each submission comes back Accepted. Otherwise it prints Apple's log and fails the build. A standalone engine has no ticket stapled, so nothing else would notice.
- **The workflows that call `build.yml`** pass the secrets with `secrets: inherit`. Without it they are empty there. CI stops when they are empty, instead of building ad-hoc.
- **Locally**, builds without them are ad-hoc signed. Passing a certificate name in `AMONHEN_SIGN_IDENTITY` signs with that certificate.
- **The Windows and Linux engines** are not signed ([below](#windows-engines-are-not-signed)).

Setting the secrets:

```sh
base64 -i DeveloperID.p12 | gh secret set AMONHEN_CERT_P12 --env release
gh secret set AMONHEN_CERT_PASSWORD --env release
gh secret set AMONHEN_CERT_NAME --env release --body "Developer ID Application: Name (Team ID)"
base64 -i AuthKey_XXXXXXXXXX.p8 | gh secret set AMONHEN_NOTARY_KEY --env release
gh secret set AMONHEN_NOTARY_KEY_ID --env release --body "<Key ID>"
gh secret set AMONHEN_NOTARY_ISSUER --env release --body "<Issuer ID>"
```

Recreate the Developer ID certificate before it expires (currently about 1 year), and replace `AMONHEN_CERT_P12` and `AMONHEN_CERT_PASSWORD`.

### The update signing key (Sparkle)

The app updates itself with Sparkle (see "Auto-update (Sparkle 2)" in `docs/design.md`), and every update is signed with an EdDSA key. The key pair is made once:

1. Run Sparkle's `generate_keys`. SwiftPM puts it in `apps/macos/.build/artifacts` after a build. It prints the public key, and keeps the private key in the login keychain.
2. Export the private key into the `release` environment's secret, and delete the file. The file is a temporary one outside the repository, so it cannot be committed.
3. Commit the public key as `apps/macos/sparkle-public-key.txt`.

```sh
apps/macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account amonhen
dir=$(mktemp -d)
apps/macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account amonhen -x "$dir/key"
gh secret set AMONHEN_SPARKLE_KEY --env release < "$dir/key"
rm -rf "$dir"
apps/macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account amonhen -p > apps/macos/sparkle-public-key.txt
```

- **Keep the private key** in the keychain or another backup. Without it, installed copies can no longer be updated.
- **The account is `amonhen`**, as Sparkle's default `ed25519` is shared by every app that signs with Sparkle on the Mac.
- **Without the secret**, the zip is not signed, and the release is left out of the feed.
- **Without the public key file**, the app has no feed and does not check for updates.

## Windows engines are not signed

The Windows engines are left unsigned for now.

**What happens unsigned**, checked in October 2026 with v0.2.5 and vscode-v0.2.3 on Windows 11 Pro:

- **The Mark of the Web** is added to a zip downloaded with a browser. Explorer's Extract All carries it over to `amonhen.exe`, and `Expand-Archive` (Windows PowerShell 5.1 and PowerShell 7) doesn't. `Invoke-WebRequest` and `curl` don't add it in the first place.
- **SmartScreen** ("Windows protected your PC") appears only when a marked `amonhen.exe` is double-clicked in Explorer. Started from a terminal, even a marked one runs without a warning.
- **The installed engine** (the CLI and the shared daemon) has no mark, as `amonhen.exe install` writes a new file into `%LOCALAPPDATA%\amonhen`.
- **The engines bundled in the .vsix** have no mark either, also over Remote-SSH. The extension starts them without a warning.
- **Smart App Control** (Windows 11) blocks unsigned executables wherever they come from, the bundled engine included. It used to need a clean install, and recent updates let it be turned on without one. It was off on the machine checked.

**What signing would cost and change:**

- **Azure Artifact Signing** (formerly Trusted Signing, $9.99 a month) takes individuals only in the US and Canada.
- **An individual (IV/OV) certificate** with cloud signing usable from CI, such as SSL.com eSigner, costs about $300 a year. Certificates now last at most 460 days.
- **The SmartScreen warning** would not go away at once, and no longer does with EV either. The reputation still has to build up.
- **What it would fix** is Smart App Control blocking the engine.

**Reconsider when** Smart App Control blocks the engine for a user, when Artifact Signing accepts individuals outside the US and Canada, or when a Windows FE (an app started by double-click) is released.
