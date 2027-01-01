# 0020. Builds go to Google Play from the release run, with no key stored

Status: Accepted (2026-12-26).

Implemented as the `google-play` job in `auto-release.yml`. It uploads nothing
until a maintainer has done the setup in
[`docs/releasing.md`](../releasing.md#google-play). The first dev build went up
on 2026-12-26. Releases go to closed testing until the app has production.

## Context

[0017](0017-two-android-artifact-kinds.md) made every release build an App
Bundle, kept as the run's `play-bundle-android` artifact. 0.20.0, the first
version on Google Play, was uploaded to closed testing from there by hand. The
plan is the same two channels GitHub has: the closed track Alpha for dev builds,
and production for releases, which the app does not have yet.

## Decision

1. **Dev builds to Alpha, releases to production.** Until production opens,
   releases go to Alpha too. A tester gets the highest number across the tracks
   they are in, and [0014](0014-build-identity.md) §6 already orders the two: a
   release is above the dev builds before it, and the next dev build is above
   the release.
2. **The tracks are `PLAY_TRACK_DEV` and `PLAY_TRACK_RELEASE` at the top of the
   workflow**, and nowhere else. In the file rather than a repository setting,
   so moving releases to production is a reviewed commit.
3. **No stored key.** GitHub signs a token saying which repository, ref and
   event a job runs for; Google Cloud's Workload Identity Federation checks it
   and lends the job a service account for an hour. Google is told to accept
   only a push to `main` or a pushed tag of this repository, by its numeric id,
   so a dispatch or a pull request gets nothing. The Play API knows people and
   service accounts only, which is why there is a service account in between.
4. **After `publish`, and red when it fails.** Google Play never has a version
   GitHub does not, and a failed upload leaves the GitHub release alone.
   Re-running the job sends the same bundle. The one exception is a dev build
   before the setup is done, which skips the job so that `main` stays green.
5. **The version is the build's own.** The bundle comes from the job that built
   the APKs, with the same number, and the Play release is named after the
   version - with the number for a dev build, since a cycle's dev builds share
   one version.

## Rejected alternatives (and why)

**A service account key in a GitHub secret.** Simpler to set up, but it works
from anywhere, for anyone who has it, until somebody revokes it.

**A script of our own against the Play API.** Four calls, but nothing here
could test them except a real upload. `r0adkll/upload-google-play` makes the
same calls, and names the tracks that exist when the one asked for does not. It
and Google's sign-in action are pinned to a commit, because they are what holds
the access.

**Dev builds to the internal track.** It is out within minutes, but takes 100
testers at most, and they get only what is on that track: a release would not
reach them.

**Releases only.** The first draft of this. It keeps Alpha calm, but gives
nobody dev builds from Google Play, and leaves the upload untested until the
day of a release.

## Consequences

- Until production opens, everybody who installs from Google Play gets dev
  builds.
- **An upload cancels a review that is still running** and submits everything
  again with the new build; that is the API's default, and the action has no
  input for it. On Alpha it only means testers may skip builds. Once releases
  go to production, a push to `main` would cancel the review of a release and
  submit it again. The API can refuse instead
  (`changesInReviewBehavior: ERROR_IF_IN_REVIEW`), which is the thing to use
  for dev builds then.
- While both go to Alpha they have to arrive in the order of their numbers.
  Google is reported to refuse one that no tester could update to, so a release
  tagged behind a newer dev build would not get there.
  [`releasing.md`](../releasing.md#google-play) says when to tag.
- `status: completed` gives a release to the whole track at once. For
  production, decide whether that is still right: a staged rollout is
  `inProgress` with a `userFraction`, in the same step.
- "What's new" is made from the body of the GitHub release, which can be far
  longer than the 500 characters Google Play takes, so it holds the entries that
  fit and no others: what is new since the previous dev build for a dev build,
  the main changes and "Full list on GitHub" for a release. `play_whats_new.py`
  picks them, and drops what is only about another platform by the words in the
  entry, which is a guess - the run's log says what it dropped. English only:
  the changelog has no other language. The `publish` job makes it, so that this
  one still reads nothing of the repository, and a build goes up without it when
  that fails.
- Until 2026-12-27 a dev build's text was picked from everything since the last
  release, newest first, because testers can miss a build: a new upload cancels
  the review of the one before it. So it repeated the same entries build after
  build. Now what was new in a missed build is only in the changelog on GitHub,
  and the next build may say "Small internal changes" over it.
- The same number is not enough for a phone to move between GitHub and Google
  Play. Both must be signed with the same key, and the one Google Play uses is
  set in Play Console - see the setup.
