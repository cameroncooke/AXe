# Development Rules

## Code Quality
- No `Any` types unless absolutely necessary
- NEVER remove or downgrade code to fix type errors from outdated dependencies; upgrade the dependency instead
- Always ask before removing functionality or code that appears to be intentional
- Follow Swift best practices
- The viewer's code is shared: everything AXe Mirror (iOS) and AXe for Mac show of another Mac lives in the `MirrorKit` package, and each app is a thin platform layer. Never copy a screen or its logic into an app; add to a seam instead (`MirrorKit/README.md`)
- `axe`, AXe Mirror and AXe for Mac are released apart and must work with each other's released versions. Each says what it is and can do in a hello (`Sources/AXe/Mirror/Shared/MirrorHello.swift`): something one side may lack is a named feature there, with the first version of each product that has it, and is asked for by name, never worked out from a version or from a missing field. A side that sends no hello has none of them. Keep wire changes additive (optional JSON fields, new message numbers, which older sides pass over); only a change an older side cannot survive gets a new protocol number (`axe-mirror/2`). Before a release, run `scripts/e2e-mirror.py` against the last released `axe` too, with `AXE_MIRROR_E2E_OLD_HOST=1`
- A feature that two of them share is not done until both mismatches are accounted for and checked: the newer app with an older `axe`, and the newer `axe` with an older app. For each, decide what the newer side shows and says, and make it graceful: hide what the other side cannot do, or say what is required and what to do, and never a dead end, a control that does nothing, or a message that blames something else (a signing request once said no device was connected when the connected app was only too old to be asked). Cover each direction with a test
- There is one wording for "the other side is too old", and it is made in one place, `MirrorGap` (`MirrorHello.swift`): what the feature requires, what the other side runs, what to do ("Signing requires AXe 2.5 or later. Studio runs AXe 2.4.1. Update AXe on that Mac."), and in a row only "Requires AXe 2.5 or later". Never write such a sentence by hand or invent a variant ("Older AXe", "too old", "needs a newer…"); take `text`, `short` and `fix` from the gap. The version named comes from `MirrorFeature.since`, so a number there is a promise: set it to the version the feature really ships in before that release, and before any app that names it goes to the App Store
- Build tools that do not come with Xcode are pinned in `mise.toml` and installed with `mise install` (Go, for the Wireless Bridge). Do not install them with Homebrew
- AXe works with the Xcode the Mac names (`DEVELOPER_DIR`, then `xcode-select`) and never picks one itself. When none is validly selected it says so and points at `xcode-select` (`XcodeSelection`); AXe for Mac shows the same with an Open Terminal button and changes nothing itself. Keep it that simple.

## Commands
- NEVER commit unless user asks
- If 1Password signing fails for an authorized local commit, commit unsigned with `git -c commit.gpgsign=false commit ...`. Do not stop to ask for approval or change the stored Git signing settings.
- Skip signature verification for that unsigned commit and report that it is unsigned. All other required build, test and code checks still apply.

## GitHub
When reading issues:
- Always read all comments on the issue

## Tools
- GitHub CLI for issues/PRs
- When working on the skill sources in `agent-plugin/skills/axe/`, use the `skill-creator` skill workflow.

## Build and test
- `scripts/build.sh` (default, `dev`, `clean`) runs `rm -rf build_products build_derived_data`, and so does `scripts/build.sh frameworks-if-needed` (used by `make build`, `make test`, `make e2e`, `./test-runner.sh` and the benchmarks) whenever it rebuilds stale IDBKit frameworks. Never keep anything that must survive under `build_products/`.
- `make release-check` runs the quick release checks in one go (changelog, script tests, skill copies and lint, open items in `docs/release-readiness.md`, packaging dry run, unit tests) and never the end-to-end suites. Run it before saying the branch is ready; keep the readiness log's checkboxes current, because it fails on any open item.
- Before writing or changing any end-to-end test, read `docs/testing-approach.md` and follow it. In short: there is one harness (`scripts/e2e_harness.py`), one pool of checks (`scripts/e2e_pool.py`) and one entry point (`scripts/e2e.py`); a new test is a new check in the pool with a tier and targets, never a new script, runner or result format. Prove on a simulator whatever a simulator can prove; a device gets one pass of the code that runs only for a device. Tests call only AXe and Apple's own tools and APIs, never a third-party tool.
- After a change, `make smoke` (`scripts/e2e.py --tier smoke`, a few minutes) runs every command once, plain and in agent mode, on the iPhone, iPad and Duo simulators and through AXe Mirror; `make smoke DEVICE=<udid>` adds a physical device. It is the "is anything broken?" check, not a substitute for isolated suite reruns of a failure. `CHECK="text"` runs only the checks whose names hold the text, and `FAIL_FAST=1` stops at the first failure.
- `make cleanup` (`scripts/e2e_cleanup.py`) removes what a stopped smoke or E2E run left: its temporary simulators, processes and folders, and an input quarantine on an "AXe E2E" simulator. A smoke run stopped with Ctrl-C does this itself. It keeps the dedicated "AXe E2E" simulators, which every run reuses; `make cleanup ALL=1` deletes those too.
- The full end-to-end suite (`make e2e`, the whole matrix on iPhone, iPad and Duo) is extremely expensive: it takes hours and ties up the machine and the E2E simulators. Never run it after a small change, to confirm a fix, or because a change touches a shared path.
- For a failure or a fix, run only the affected suites in isolation: `scripts/test-playground-matrix.py` with `--only <iphone|ipad|duo>` and one `--group <Suite>` per suite (see "Focused checks" in `docs/playground-testing.md`). Add the suites that share a changed test helper or script, and the few that exercise a changed product path. Assume the rest still pass.
- Run the full suite once, when a significant portion of the whole project is finished, such as the end of a release's work. A wave of fixes, a merge or a single risky commit is not that point. If in doubt, do not run it; ask.

## Releasing
- A release is made by running the release script, `scripts/release.sh`. It is never made by creating or pushing a tag by hand, and never by editing the changelog's version heading by hand.
- Do not describe or propose a release as "tagging". Say "run the release script", and when asking the owner whether to release, ask whether to run it.
- `scripts/release.sh --help` prints the current version and what each bump would give. With no argument the script proposes a minor bump; pass `major`, `minor`, `patch` or an explicit version such as `2.1.0`. `--dry-run` previews without changing anything.
- The script must be run on `main` with a clean working tree. It asks for confirmation, renames the changelog's `[Unreleased]` heading to the new version and creates the release; the Release workflow then builds, signs and packages. Read the script before the first time you run it.
- Run it only when the owner asks for a release. `make release-check` comes first.

## Performance
- An ordinary simulator interaction must be as fast as in the current release (the latest release tag). This applies to every input route, including selected and agent modes.
- An iPhone Duo interaction must be as fast as the same interaction on an ordinary simulator.
- Any slower result is a regression. Compare against the release binary, run on the same machine and simulator.

## Style
- Keep answers short and concise
- No emojis in commits, issues, PR comments, or code
- No fluff or cheerful filler text
- Technical prose only, be kind but direct (e.g., "Thanks @user" not "Thanks so much @user!")

## Reporting
- End every task with a one- or two-line TL;DR and a visual (chart, table, diagram or status board) of what was done or what the results were.
- Keep any text to what the visual cannot show: decisions needed, caveats, what was not done or not verified.
- When the user asks for full details, give them in full: every figure, failure, command and file path, not a summary.

## Docs
- If modifying or adding/removing commands/options, update README.md and the skill in `agent-plugin/skills/axe/`.

### Changelog
Location: `CHANGELOG.md`

#### Format
Use these sections under `## [Unreleased]`:
- `### Added` - New features
- `### Changed` - Changes to existing functionality
- `### Fixed` - Bug fixes
- `### Removed` - Removed features

#### Rules
- Before adding entries, read the full `[Unreleased]` section to see which subsections already exist
- New entries ALWAYS go under `## [Unreleased]` section
- Append to existing subsections (e.g., `### Fixed`), do not create duplicates
#### Attribution
- **Internal changes (from issues)**: `Fixed foo bar ([#123](https://github.com/cameroncooke/AXe/issues/123))`
- **External contributions**: `Added feature X ([#456](https://github.com/cameroncooke/AXe/pull/456) by [@username](https://github.com/username))`

## **CRITICAL** Tool Usage Rules **CRITICAL**
- NEVER use sed/cat to read a file or a range of a file. Always use the native read tool.
- You MUST read every file you modify in full before editing.
