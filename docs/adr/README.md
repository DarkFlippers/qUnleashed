# Architecture decision records

One file per decision, with the reasoning that produced it and the
alternatives that were rejected. They came out of the review in
[`../architecture-review.md`](../architecture-review.md), which compares this
codebase against a reference project and the official Flutter guide, and
records an independent reviewer's counter-arguments alongside the replies.

A decision to *not* do something is recorded too. Those are the ones most
likely to be proposed again.

| # | Decision | Verdict in one line |
|---|---|---|
| [0001](0001-state-management.md) | State management | `ChangeNotifier` stays; Riverpod is gated on [0003](0003-test-flipperlib-first.md) |
| [0002](0002-dependencies-are-passed-in.md) | Dependency injection | new code takes dependencies as parameters; existing singletons stay |
| [0003](0003-test-flipperlib-first.md) | Testing `flipperlib` | a `flutter test` step and coverage of the queue and `classifyConnectError` |
| [0004](0004-ratchet-not-lint.md) | Architectural rules | ratchet tests on `analyzer`, not lint plugins |
| [0005](0005-tolerant-decoding.md) | Feed decoding | hand-written and tolerant, with one shared mechanism; no codegen |
| [0006](0006-navigation.md) | Navigation | registry across features, `Navigator` within one; no `go_router` |
| [0007](0007-no-repository-layer.md) | Layers | no repository layer; the rule is no I/O in `build` |
| [0008](0008-swallowed-errors.md) | Swallowed errors | target the paths where the UI is left unresolved, not the count |
| [0009](0009-absence-is-null.md) | Sentinels | absence is `null`; `sha256` becomes `String?`, `timestamp` is deleted |
| [0010](0010-declared-sdk-window.md) | SDK versions | declare the floor CI covers, and accept the reformat it causes |
| [0011](0011-device-scope-above-the-navigator.md) | Device scope | `DeviceScope` moves above the Navigator so pushed routes are in it |
| [0012](0012-the-di-scoreboard-is-the-ratchet.md) | DI metric | amends [0002](0002-dependencies-are-passed-in.md): the scoreboard is the ratchet |
| [0013](0013-observability-with-sentry.md) | Observability | Sentry, once the user has said yes to a window that blocks, wired into `LogService` and `guarded`; submodules expose hooks |
| [0014](0014-build-identity.md) | Build identity | SemVer, pubspec holds the next version and the bump is a commit, the build number is a counter, `-dev` everywhere but the two fields a store validates |
| [0015](0015-hand-written-ffi-bindings.md) | FFI bindings | hand-written and layer-guarded; no `ffigen`, and the two C progress structs stay separate |
| [0016](0016-the-translation-branch-has-one-owner.md) | Translation branch | one owner: Crowdin normalises `@@locale` in the export, the snippet is in the repository, and the sync checks rather than repairs |
| [0017](0017-two-android-artifact-kinds.md) | Android artifacts | APKs and an App Bundle, so two R8 runs and both mappings uploaded; per-ABI APKs kept, for now |
| [0018](0018-windows-installer-and-app-updates.md) | Windows installer and updates | per-user Inno Setup, the MSVC runtime beside the exe, an update check that reads `SHA256SUMS` rather than the API; winget for stable only, and its first step is manual |
| [0019](0019-linux-packages.md) | Linux packages | a .deb, an .rpm, an Arch package and an AppImage per architecture from one script, each checked again after packaging; dependencies declared, EGL and GLES included; a udev rule for USB |
| [0020](0020-google-play-from-ci.md) | Google Play | the release run uploads the App Bundle of every published build, dev builds and releases each to a track set in one place; Google trusts the run itself, so there is no key to store |
| [0021](0021-testflight-and-ios-notifications.md) | TestFlight and iOS notifications | the release run signs the IPA it published, with a certificate Apple keeps, and sends it to TestFlight; iPhones hear about a version on a topic of their own, by hand, once the App Store has it |

## Reading order

[0003](0003-test-flipperlib-first.md) first. It is the precondition for
[0001](0001-state-management.md), and the fact behind it —
96 files of transport, session and reconnect with zero tests — is what makes
several of the other verdicts come out the way they do.

## Format

```markdown
# NNNN. <Title>
Status: Accepted (<date>)
## Context
## Decision
## Rejected alternatives (and why)
## Consequences
## Migration: what happens to legacy code
```

A decision not yet taken is `Status: Proposed (<date>)`, and the status changes
in the commit that implements it. Writing it down first is for the ones whose
cost is in the consequences rather than in the diff.

A decision that is later reversed gets a new ADR that supersedes the old one.
The old file stays, with its status changed — the reasoning that turned out to
be wrong is worth more than a clean directory.
