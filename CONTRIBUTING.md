# Contributing to aiui

Thanks for reading this. aiui is a small project; contributions are
welcome as issues, discussions, or pull requests.

## Quick links

- [Open issues](https://github.com/byte5ai/aiui/issues)
- [Widget catalog](docs/skill.md) (how aiui is meant to be used)
- [Changelog](CHANGELOG.md)

## Repository layout

```
aiui/
├── companion/                Tauri companion (Rust + Svelte 5)
│   ├── src-tauri/            Rust backend, HTTP + lifetime + tunnel manager
│   └── src/                  Svelte frontend — settings window + dialog widgets
├── python/                   aiui-mcp PyPI package (FastMCP server)
│   └── src/aiui_mcp/
├── docs/
│   └── skill.md              Agent-facing widget catalog (shipped into
│                             ~/.claude/skills/aiui/)
├── scripts/
│   ├── assert-rust-toolchain.sh        rustc matches rust-toolchain.toml
│   ├── assert-tauri-cli.sh             the bundler is the one package-lock.json locks
│   ├── check-ci-batch.sh               release gate: the commit has a green CI batch
│   ├── check-doc-claims.sh             no surface promises an install without a click
│   ├── check-i18n-parity.sh            en/de catalogs agree, no hardcoded German
│   ├── check-leaks.sh                  no private infrastructure in this public repo
│   ├── check-release-ordering.sh       guards the order of the release steps
│   ├── check-release-preconditions.sh  manifests + CHANGELOG agree before a release
│   ├── check-skill-drift.sh            keeps both skill.md copies in sync
│   ├── check-svelte-warnings.sh        svelte-check warning ratchet
│   ├── check-tauri-versions.sh         @tauri-apps npm packages match their crates' minor
│   ├── check-updater-feed.sh           validates a release's latest.json
│   ├── check-workflow-pins.sh          every `uses:` pinned by SHA
│   ├── diagnose-session-startup.sh     session-startup troubleshooting dump
│   ├── test-check-*.sh                 self-tests for the guards above
│   └── release.sh                      stub that refuses to run — releases are CI-only
├── script/setup              one-command dev setup (deps + git hooks)
├── .hooks/pre-push           blocks direct pushes to main
├── assets/                   Brand assets (icon, logo, dmg background)
└── CHANGELOG.md
```

## Building locally

Prerequisites: Rust (the version pinned in `rust-toolchain.toml`; rustup
picks it up automatically), Node.js ≥ 20, [uv](https://docs.astral.sh/uv/),
plus Xcode command-line tools on macOS.

```sh
cd companion
npm install
npx tauri build --target aarch64-apple-darwin
```

Output: `companion/src-tauri/target/aarch64-apple-darwin/release/bundle/macos/aiui.app`

On Windows, build the NSIS installer the same way CI does — the config
override skips the updater bundle, which needs the signing key:

```sh
cd companion
npm install
npx tauri build --target x86_64-pc-windows-msvc --bundles nsis \
  --config src-tauri/tauri.ci.conf.json
```

A local build like this is fine for development. It is not a release —
see "Releasing" below.

For the Python side:

```sh
cd python
uv run --locked --extra dev pytest tests/ -v   # the suite CI runs
uv run --locked --extra dev ruff check .       # lint (ruff format --check too)
uv lock --check && uv build                    # dist/aiui_mcp-*.whl + .tar.gz
```

### `python/uv.lock` is tracked

Like `Cargo.lock` and `companion/package-lock.json`, the Python lock is
committed and CI resolves nothing on its own: every resolving step runs
`--locked` (the release's pytest too), and the wheel build verifies the lock
with `uv lock --check` first — `uv build` itself takes no `--locked`. Cargo
runs `--locked` everywhere as well. **Whenever you change a dependency in
`python/pyproject.toml`, run `uv lock` and commit the result in the same
change** — otherwise CI fails with "the lockfile is not up-to-date".

The lock governs what *we* test; it is not what users get. `pyproject.toml`'s
ranges stay the published contract, so `uvx aiui-mcp` on a remote host still
resolves its `mcp` range fresh. `deps-refresh.yml` (dispatched by hand —
no scheduled workflows in this repo) runs the suite against that
freshly-resolved set, which is how an upstream break surfaces here instead of
on someone's remote. Dispatch it before a release.

## CI

`ci.yml` has two halves (#319):

- **Every pull request** runs the light half: the Linux guards, `aiui-mcp` on
  Linux, macOS and Windows, and the companion's frontend checks on Linux
  (`npm audit`, `svelte-check`, the vitest suite). Nothing runs again after
  the merge.
- **The batch** runs every job, adding the Tauri companion on macOS and
  Windows (`cargo test`, `clippy`, the NSIS installer; up to 16–19 min cold).
  It runs only when dispatched on `main`, after a series of merges and before
  every release:

  ```sh
  gh workflow run ci.yml --ref main --repo byte5ai/aiui
  ```

  One batch covers every merge since the last one. A red batch is fixed, or
  its merge reverted, before anything else is merged. If the cause lay
  outside the repo (runner, network), rerun only the failed jobs:
  `gh run rerun <run-id> --failed`.

## Releasing

**Releases run exclusively in GitHub Actions.** Not locally, not on the
maintainer's machine. All signing material lives in Actions secrets
(`MACOS_*`, `TAURI_SIGNING_PRIVATE_KEY*`, `UV_PUBLISH_TOKEN`) — never in a
local keychain, never in the repo. `scripts/release.sh` is a stub that
refuses to run; it exists only to stop anyone from reinventing a local
build path. If Actions is down, wait for it.

Before dispatching, the bump PR has to do all of this:

- bump the version in all **four** manifests —
  `companion/src-tauri/Cargo.toml`, `companion/src-tauri/tauri.conf.json`,
  `python/pyproject.toml` and `companion/package.json`;
- rename `## [Unreleased]` in `CHANGELOG.md` to `## [X.Y.Z] — <date>`, so
  the version being released has a section.

`scripts/check-release-preconditions.sh` is what enforces it, and it runs
twice: in CI on every PR (no argument — the four manifests must agree with
each other and with a CHANGELOG section), and as the release workflow's
first step after checkout (`… X.Y.Z` — the manifests must additionally equal
the dispatched version, and `vX.Y.Z` must not already be on the remote).
Run it locally before opening the bump PR:

```sh
scripts/check-release-preconditions.sh          # the tree agrees with itself
scripts/check-release-preconditions.sh 0.11.0   # …and with what you'll dispatch
```

Releases are cut **from `main` only** — the workflow's very first step
refuses any other ref — and the run executes the drift guards, `pytest` and
`cargo test --lib` *before* the Developer ID certificate is imported, so a
red test never reaches the signing keychain.

### macOS — `release-macos.yml`

Builds on the project's own macOS runner (`macrunner`, Xcode 27; the
binary must stay arm64 with the minimum macOS from `tauri.conf.json`),
refuses a commit without a green CI batch (`scripts/check-ci-batch.sh`: the
newest dispatched `ci.yml` run on `main` for that commit, every job green),
Developer-ID-signs + notarizes via the App Store
Connect API key, produces the DMG + signed updater bundle + `latest.json`,
publishes `aiui-mcp` to PyPI, then tags and cuts the GitHub release **as a
draft**, and dispatches the Windows workflow.

```sh
gh workflow run release-macos.yml -f version=X.Y.Z --repo byte5ai/aiui

# validate-first (no PyPI, GitHub pre-release):
gh workflow run release-macos.yml -f version=X.Y.Z \
  -f prerelease=true -f publish-pypi=false --repo byte5ai/aiui
```

PyPI runs **before** the tag and the release (#191): the companion pins
`aiui-mcp==<version>` on every remote, so an app without its bridge on PyPI
would cut every remote off. The tag and release steps are idempotent, and
a run that failed after pushing the tag can be re-dispatched with the same
version **from the same commit** to recover: the preconditions accept an
existing tag only when it points at the dispatched commit (F-04). That
re-run **re-uploads** what it just built (`gh release upload --clobber`),
and its `latest.json` is merged into the published feed rather than
replacing it, so re-dispatching macOS after the Windows run does not drop
the `windows-x86_64` entry.

A validate-first pre-release (`prerelease=true publish-pypi=false`) is
stamped NOT PROMOTABLE in its notes. Promote a pre-release **only** with
`gh workflow run release-promote.yml -f tag=vX.Y.Z --repo byte5ai/aiui`,
which refuses until `aiui-mcp` for that version is on PyPI and the feed
carries both platforms. `release-windows.yml` likewise refuses to publish a
full release whose bridge is missing from PyPI.

**The release stays a draft until the Windows run completes.** A draft is
not served by `releases/latest/download/latest.json`, which is what every
installed aiui polls — so until both platforms are in the feed, clients
keep resolving the previous, complete one. This is deliberate: a feed
missing a platform does not mean "no update" for that platform, it means
an *error* (`TargetsNotFound`). v0.10.1 shipped exactly that and broke
every Windows client's update check (#190).

### Windows — `release-windows.yml`

Dispatched **automatically** by the macOS workflow, against the tag it
created. Builds the NSIS installer plus the signed updater bundle,
attaches all three artifacts to the draft release, patches `latest.json`
with the `windows-x86_64` entry, validates the assembled feed with
`scripts/check-updater-feed.sh`, and only then publishes the release.

If that run fails, the release **stays a draft and no client sees the new
version** — including macOS users. That is the intended coupling for a
two-platform product: half a release is what caused #190. Fix the cause
and re-dispatch by hand:

```sh
gh workflow run release-windows.yml -f tag=vX.Y.Z --repo byte5ai/aiui
```

The run is idempotent (`gh release upload --clobber`, and the publish step
skips an already-published release), so repeating it is safe.

The Windows `.exe` ships **unsigned** — no Authenticode certificate, so
SmartScreen warns on first launch. That is a deliberate v1 decision, not
an oversight.

Note that this differs from the CI batch build: CI uses
`tauri.ci.conf.json` (`createUpdaterArtifacts: false`) and produces the
unsigned `.exe`. The updater signature (`<installer>.exe.sig`) that the
update feed needs comes from `release-windows.yml` alone.

### The updater feed

`scripts/check-updater-feed.sh <latest.json> <tag> <version>` is the guard
that keeps `latest.json` publishable. It refuses a feed that is missing a
shipped platform, carries an empty signature or url, points an entry at a
different release's artifact, or advertises the wrong version. The list of
platforms aiui ships for lives in that script, in one place — adding one
later is a one-line change there.

`scripts/test-check-updater-feed.sh` exercises it against fixtures and runs
on every PR, so the guard cannot quietly stop guarding.

## Issues

The aiui app's Settings window has a „Report issue" button that opens a
prefilled GitHub issue with the current version + build SHA. Use it — it
saves us a round of „which version are you on?".

For bug reports, please include:

- aiui version (visible in Settings as a chip, e.g. `v0.2.0`)
- Your OS and version (macOS or Windows)
- Whether you hit it locally or via a remote host setup
- What you did / expected / saw

### How issues are classified

Every issue has a **Type** (Bug, Feature or Task). Open issues have exactly
one **Progress** value, optionally a **Priority** (Urgent, High, Medium,
Low), and any number of tags (labels).

- Bug: behaves differently than intended, regressions included.
  Feature: changes what the product can do. Task: everything else.
- Progress: Needs triage (opened from outside, not yet looked at), Accepted,
  Needs info (waits for the reporter), In progress, Needs maintainer (waits
  for a decision or approval), Blocked (external).
- Whoever sets Needs info, Needs maintainer or Blocked says in a comment
  what is missing.
- Blocked by another issue: set the "blocked by" dependency.
- An issue is declined by closing it as "Not planned" or "Duplicate", with a
  comment.
- Set field values through the API only with `POST …/issue-field-values`,
  never with `PUT`.

The issue templates set the Type; `.github/workflows/issue-progress.yml`
sets the first Progress value on every new issue.

## Pull requests

1. Keep changes focused. One PR, one concern.
2. If you're adding a widget, also extend `docs/skill.md` with an anti-
   pattern section — every widget needs guidance for the agent, otherwise
   it degrades into UI slop.
3. New user-facing strings: add them to `companion/src/i18n/de.json` and
   `en.json`, keyed by short stable paths.
4. Run `npm run check` in `companion/` before pushing — catches Svelte /
   TypeScript issues early.
5. If your change would conflict with another PR that is still open — the
   usual case is two changes to the same function — base it on that PR's
   branch instead of `main`:

   ```sh
   gh pr create --base the-other-branch --head your-branch
   ```

   GitHub retargets it at `main` automatically once the parent merges. Say
   in the description which PR it is stacked on and why. CI runs on every
   pull request regardless of base, so a stacked PR is checked like any
   other.

## Design principles

The constraints that shape decisions in this project:

- **User installs nothing per project.** aiui registers itself as a
  global MCP server on first launch — the native app binary locally
  (`aiui --mcp-stdio` in Claude Desktop, Claude Code and Codex), and the
  pinned PyPI package `aiui-mcp==<version>` via `uvx` on registered
  remote hosts.
- **Agents can't make slop.** Rules live both in tool docstrings (always
  visible) and the full skill (auto-installed). Widgets constrain rather
  than expand freedom where that improves outcomes.
- **No ad-hoc web dashboards and apps.** aiui exists to replace the pattern of the
  agent spinning up a temporary local web UI. If a feature request pulls
  in that direction, the answer is usually „more widget primitives" not
  „more escape hatches".
- **Updates are zero-friction.** Every release must flow through the
  in-app updater; no manual zip-swap dance for users.

## License

By contributing, you agree your contribution is licensed under the MIT
license (see [LICENSE](LICENSE)).
