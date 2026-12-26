# 0020. A release goes to Google Play from the release run, with no key stored

Status: Accepted (2026-12-26).

Implemented as the `google-play` job in `auto-release.yml`. It uploads nothing
until a maintainer has done the setup in
[`docs/releasing.md`](../releasing.md#google-play), and has not run yet.

## Context

[0017](0017-two-android-artifact-kinds.md) made every release build an App
Bundle, kept as the run's `play-bundle-android` artifact. 0.20.0, the first
version on Google Play, was uploaded to closed testing from there by hand. The
next step after closed testing is production, so the target will change.

## Decision

1. **Releases only.** `google-play` runs when `publish` reports the `release`
   channel. Google reviews what goes to a closed track, and testers would get
   an update for every push to `main`; dev builds stay on GitHub.
2. **The track is `PLAY_TRACK` at the top of the workflow**, and nowhere else.
   In the file rather than a repository setting, so moving to production is a
   reviewed commit.
3. **No stored key.** GitHub signs a token saying which repository, tag and
   event a job runs for; Google Cloud's Workload Identity Federation checks it
   and lends the job a service account for an hour. Google is told to accept
   only a pushed tag of this repository, by its numeric id, so a dispatch or a
   pull request gets nothing. The Play API knows people and service accounts
   only, which is why there is a service account in between.
4. **After `publish`, and red when it fails.** Google Play never has a version
   GitHub does not, and a failed upload leaves the GitHub release alone.
   Re-running the job sends the same bundle.
5. **The version is the build's own.** The bundle comes from the job that built
   the APKs, with the same number ([0014](0014-build-identity.md) §6), and the
   Play release is named after the version.

## Rejected alternatives (and why)

**A service account key in a GitHub secret.** Simpler to set up, but it works
from anywhere, for anyone who has it, until somebody revokes it.

**A script of our own against the Play API.** Four calls, but nothing here
could test them except a release. `r0adkll/upload-google-play` makes the same
calls, and names the tracks that exist when the one asked for does not. It and
Google's sign-in action are pinned to a commit, because they are what holds the
access.

**Every push to `main`, to the internal track.** [0014](0014-build-identity.md)
was written with that in mind, and the identity still allows it. It can be a
second track later; nobody has asked for it.

## Consequences

- `status: completed` gives a release to the whole track at once. For
  production, decide whether that is still right: a staged rollout is
  `inProgress` with a `userFraction`, in the same step.
- Google Play shows no "What's new" text: `CHANGELOG.md` is far longer than the
  500 characters it takes, and a short version would have to be written.
- The same number is not enough for a phone to move between GitHub and Google
  Play. Both must be signed with the same key, and the one Google Play uses is
  set in Play Console - see the setup.
