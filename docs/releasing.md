# Releasing qUnleashed

For maintainers. What CI does on its own, what a release costs you, and what
each refusal means. The decision behind all of it is
[ADR 0014](adr/0014-build-identity.md); this is the half you need with a
terminal open.

## The model, in four facts

1. **`pubspec.yaml` holds the version being built *toward*, not the last one
   released.** During the 0.16.0 cycle it says `0.16.0`, and every dev build is
   named that. The versions in this file are illustrative; `pubspec.yaml` is
   what the current cycle actually is.
2. **Moving it is a commit somebody makes on purpose.** CI *proposes* a digit
   after a release - a minor, in a draft pull request - and never lands one,
   because patch against minor against major is a decision no rule over the
   previous version can make. The eight released transitions since 0.11.0 are
   four patches and four minors, so the proposal is a coin flip and the draft
   is there to make you look at it. What CI also does is refuse a build whose
   version is wrong (below).
3. **The build number is a counter and means nothing else:**
   `110000 + commits on main × 10 + slot`, where the slot is `0` for a dev
   build and the run attempt for a release. It carries all the ordering,
   because every dev build in a cycle shares one version name. Every file of a
   build has the same one, on GitHub and on Google Play.
4. **Three channels.** `dev` is every push to `main`; `release` is a tag you
   cut; `local` is anybody's own `flutter run`. The channel comes from the
   trigger, never from the tag's prefix.

A build says which of these it is in two places. The Tools screen reads
`qUnleashed for Android v0.16.0-dev (108170 · abc1234)`, and tapping it copies
the line; a release shows no suffix. And every event it reports to Sentry
carries the same identity as its release name and `environment`, with the
submodule commits as the `flipperlib` and `dartufbt` tags. The `version` tag is
the bare `0.16.0` for the release and all its dev builds, so that a chart can
group by it.

That second place used to be a copied log, opening with
`qUnleashed 0.16.0-dev · 108170 · abc1234` and the submodule commits under it.
ADR 0013 §1 removed the log and its Copy button, so the Tools screen is the
only thing a user can read an identity off now - which is also why those two
tags matter: they are how a submodule revision reaches a bug report at all.

## What happens without you

**Every push to `main` builds all five platforms and replaces one rolling
prerelease tagged `dev`.** One tag, one link to bookmark, no history — the
assets are overwritten each time. A push notification goes to the `app_dev`
topic, and Google Play's closed track and TestFlight get the same build - see
[Google Play](#google-play) and [TestFlight](#testflight).

You do nothing for this. Three things worth knowing:

- **Its notes are what is new since the previous dev build**, under a
  `## New in this build` heading, and every dev page ends with **All changes**
  linking the changelog as it stood at the built commit. Most pushes add no
  bullet, and those pages list their commit subjects instead.
  `release_body.sh` owns every shape it can publish and the reasoning behind
  them, and has a test suite — read it rather than inferring the rules from a
  page. The same body is uploaded as `RELEASE_NOTES.md`, which the Windows
  update prompt shows without its version line and its **All changes** link.
- A burst of commits builds only the newest. The older runs are cancelled, and
  that is deliberate — a dev build is disposable and the rolling release would
  have been overwritten anyway.
- Pushes that only touch `docs/`, `**/*.md`, `.github/ISSUE_TEMPLATE/`,
  `fastlane/` or `LICENSE` do not build. **Translations are not in that
  list**, because they are compiled in.

## Cutting a release

Four steps. The version is the only decision.

1. **Decide the version** and make sure `pubspec.yaml` already holds it. If the
   cycle has been running toward `0.16.0` and that is what you are releasing,
   there is nothing to do. If you want a patch instead, change it to `0.16.1`
   and push that commit to `main` first, and rename the cycle's milestone to
   match — see [Milestones](#milestones).
2. **Create the release in GitHub** with the tag set to the bare version —
   `0.16.0`. **No `dev-` prefix** (see the refusals below). A `v` prefix or any
   other letter prefix is accepted.

   **A commit whose changes are all docs can be tagged** - the release notes,
   pushed and then tagged, is the usual one. `paths-ignore` sits on the same
   `on.push` key as `tags`, but GitHub does not evaluate path filters for a tag
   push: 0.18.1 was tagged on a commit that changed only `CHANGELOG.md`, and
   the tag built while that commit's push to `main` did not (#291).
3. **CI builds and publishes it.** All five platforms, a real release rather
   than a prerelease, marked latest, with **`CHANGELOG.md` as the release
   notes** (its `- Version:` line dropped, since the body's first line already
   carries the version) - also uploaded as the asset `RELEASE_NOTES.md`, which
   the Windows update prompt shows - `SHA256SUMS`, and a push notification to
   `app_release`. The rolling `dev` prerelease is left alone. Check the
   changelog *before* tagging: it is the release body, and no check runs on a
   tag push — `ci.yml` triggers on a push to `main` and on pull requests only.
   It also **closes the milestone named after the released version**, if one
   is open — see [Milestones](#milestones) — and **sends the App Bundle to
   Google Play and the iOS app to TestFlight** — see
   [Google Play](#google-play) and [TestFlight](#testflight). iPhones hear
   about it later, [when the App Store has it](#telling-iphones-about-a-release).
4. **Open the next cycle immediately.** The release run opens a draft pull
   request that bumps `pubspec.yaml` and resets the changelog; set the version
   and merge it. This is not optional — see below.

## Immediately after a release: open the next cycle

Until you bump `pubspec.yaml`, **every push to `main` fails**:

```
::error::Version 0.16.0 has already been published as 0.16.0.
Open the next cycle by bumping pubspec.yaml.
```

That is the guard working, not a bug. It replaced an automatic bump that
guessed minor, and it exists because the alternative failure is much worse: a
dev build named after a released version is refused by TestFlight days later,
far from the commit, and reported as a store problem rather than a versioning
one.

**The release run opens a pull request that does both of these**, bumping
pubspec to the next minor and resetting the changelog - see
[The bot that opens the next cycle](#the-bot-that-opens-the-next-cycle).
Read it, change the version if this cycle is a patch or a major, merge. That is
the whole release-day job, and `main` is green on the merge.

By hand, if the bot is ever not what you want: make the bump the first commit
after the release, and **reset `CHANGELOG.md` in the same commit.** Its notes
have shipped, and `check_changelog.sh` refuses a version line that disagrees
with pubspec - so the two move together or `main` is red either way:

```markdown
## Main changes
- Version: 0.17.0
## Other changes
```

## The changelog

`CHANGELOG.md` is the release notes, written in the pull request that makes
each change. **What goes in it, and in what shape, is in
[`changelog-rules.md`](changelog-rules.md)** - read it before writing or
editing an entry. `check_changelog.sh` enforces the shape on every pull
request and push to `main`. The rest of this runbook is what happens to the
file around a release: reading it before the tag, publishing it, and resetting
it for the next cycle.

## The bot that opens the next cycle

`open-next-cycle` in `auto-release.yml` runs after a release publishes, and
only for a release. It does four things:

1. Reads the version that was just published, from the build job's own output
   rather than a fresh derivation.
2. Computes **the next minor** - 0.16.0 becomes 0.17.0 - and writes it to
   `pubspec.yaml`, leaving every other line alone. **That digit is a guess**:
   four of the eight released transitions since 0.11.0 were patches. It is
   proposed because one of the two has to be, not because it is usually right.
3. Resets `CHANGELOG.md` to its three-line skeleton, in the same commit,
   because `check_changelog.sh` refuses a changelog whose version line
   disagrees with pubspec.
4. Pushes `chore/open-<version>` and opens a **draft** pull request assigned
   to you, titled "Open the 0.17.0 cycle - confirm the digit". A draft cannot
   be merged by reflex, which is the minimum friction that makes the choice
   real on the one day somebody wants `main` green in a hurry.

It carries **no milestone**, which is the point: the version on it is a
proposal, so the milestone it belongs to has no name yet. The first dev build
after the merge creates it — see [Milestones](#milestones).

**It does not push to `main`,** and the first of these three reasons is the one
that decides it:

- The version is a person's call (fact 2). A minor bump is what this project
  almost always opens, so that is what gets proposed - but a proposal in a
  pull request can be changed to a patch or a major before it lands, and a
  commit pushed straight to `main` cannot.
- `main` is branch-protected, so a push would need a bypass or a personal
  token, granted to the workflow that holds the signing keys.
- A push can race a merge and half-apply, leaving the release published and
  the cycle unopened - the state it exists to clear.

So the release-day job is: read the pull request, change the version if this
cycle is not a minor, merge. `main` is green again on the merge.

Two things worth knowing:

- **The pull request carries no checks.** GitHub starts no workflow for an
  event the repository's own `GITHUB_TOKEN` caused. The release run therefore
  runs `check_changelog.sh` against the files before committing them, so the
  *changelog* is verified even though the pull request shows nothing — nothing
  re-runs `derive_version.sh`, so the pull request is not proven to unblock
  `main`. Closing and reopening it by hand starts the checks for free; a
  personal access token or a GitHub App token would do it automatically, at the
  cost of a credential in the release workflow.
- **`gh pr create` needs one repository setting**: Settings → Actions → "Allow
  GitHub Actions to create and approve pull requests". It is on for this
  repository; without it the step fails with "GitHub Actions is not permitted
  to create or approve pull requests" and leaves a pushed branch and no pull
  request.
- **Re-running a failed release re-runs this job.** It reuses an open pull
  request rather than opening a second one, and its push is *not* forced - so a
  version you edited on that branch survives the re-run. Once that pull request
  has merged a re-run fails this job on purpose: `main` is already unblocked,
  so the red is cosmetic.
- **It refuses rather than discarding a late note.** The release published the
  changelog as it stood at the tag, and this job works on `main`. A bullet
  merged while the five builds were running belongs to neither, so rather than
  reset over it the job stops and asks you to open the cycle by hand. Holding
  merges until the release run finishes avoids it entirely.

`open_next_cycle.sh` is the file-writing half and is tested on its own,
including that what it writes satisfies `check_changelog.sh`.

## Milestones

**One open milestone per cycle, named after its version, plus `Backlog`.**
This repository's decision, taken on 2026-10-13 and modelled on
unleashed-firmware's milestones as they stood then. Two jobs in
`auto-release.yml` hold the ends of a cycle so nobody has to remember, both
through `cycle_milestone.sh`:

| | |
|---|---|
| `close-release-milestone` | On a release, closes the milestone whose title is the released version. No such milestone, or one already closed, leaves the run green and says so in an annotation — the binaries are published and this is bookkeeping. It closes with open items left in it too, and then **names** them in a `::warning::` and in the step summary. And if what it closed held **nothing at all**, and the warning below has not named the old milestone already, it says so and lists what is still open: an empty milestone for the released version means the work is filed under another name — see the change of version below. |
| `ensure-cycle-milestone` | On every dev build that publishes, creates a milestone titled after the version in `pubspec.yaml`, with no description, unless one of that name already exists. One that exists but is **closed** gets a `::warning::` rather than being recreated: the close was somebody's decision, and a cycle with no open milestone has nowhere to file its work. |

**Why the second runs per dev build rather than on the cycle pull request.**
The digit in that pull request is a proposal (fact 2), so a milestone created
alongside it is left behind every time the patch digit was the answer. Reading
pubspec as merged gets the name right instead, for a job and one lookup per dev
build — and it means a cycle opened by hand gets its milestone, and one deleted
mid-cycle is recreated. Recreated empty: deleting a milestone strips it from
every item that was in it, and nothing restores those.

So a cycle's milestone lives like this: the cycle pull request merges → the
next dev build whose five platforms and `publish` all succeed creates the
milestone → work lands in it through the cycle → that version's release closes
it. The gap between the merge and the milestone is therefore a build, not a
moment: roughly an hour, and longer if a platform build fails, since the job
hangs off `publish`. (The cycle opener always edits `pubspec.yaml`, which
`paths-ignore` does not cover, so that push does always build.)

**If you change the version mid-cycle, rename the milestone right away.**
`0.17.3` became `0.18.0` and `0.19.1` became `0.20.0` like that. The push that
changes `pubspec.yaml` is a dev build like any other. If the milestone has its
new name by the time that build publishes, `ensure-cycle-milestone` finds it and
does nothing. If not, it creates a second, empty one, and the cycle's work stays
under the old name.

Both jobs **warn about an open milestone with a lower version than the one they
published**. It has two possible causes, which look the same to the jobs, so
nothing is renamed for you:

- **The cycle changed its version.** Move what is already in the new milestone
  to the old one - a Crowdin sync files its pull request there - delete the new
  one, and give the old one its name. Close it if the release is already out.
- **The lower version was released** and its milestone was never closed. Close
  it.

They say nothing about a milestone with a higher version, because that is
usually a later cycle's, opened early to plan it. So after *lowering* a version,
check yourself where the cycle's work is: only the release can notice, by a new
milestone that held nothing, and one Crowdin pull request in it hides that.

Nothing scheduled sits in a closed milestone, and nothing unscheduled sits in a
version's one: that is `Backlog`.

Neither job touches an item's milestone, and neither maintains `Backlog`.
Putting a pull request or an issue in the current milestone is still a person's
job, and anything triaged but not scheduled belongs in `Backlog`. The one
exception is the Crowdin sync's pull request: `crowdin-rx.yml` files it in the
milestone named after `pubspec.yaml`'s version on every run that finds it
open, so a milestone set on it by hand lasts only until the next run. From a
release until the next cycle's milestone exists there is nothing to file it
in; the sync then says so in the pull request's body, and one merged in that
gap is yours to file. One still open at a release is named in the release's
open-item warning and needs no move if it is still open when that milestone
exists: the sync then files it in the next cycle.

## When CI refuses

Four refusals, with their text. The fifth, a version already published, has
its own section above because it is the one you will meet routinely. Each is
`derive_version.sh` saying the build would not have been what it claimed.

`release_body.sh` refuses on its own account too, in the `publish` job, and its
text is not listed here: the body it writes is prose rather than a build
identity, so it prefers publishing the whole changelog with a `::warning::` or
`::notice::` on the run to blocking a publish. Only three things stop it — a
shallow checkout (same cause and remedy as the section below, different
wording), a `GITHUB_SHA` that is not the checked-out commit, and a missing or
malformed `GITHUB_*`. A red `publish` with none of the four texts below is one
of those three; read its annotation, which names the variable or the remedy.

### The tag does not match pubspec

```
::error::Tag 0.17.0 names 0.17.0 but pubspec.yaml says 0.16.0.
Bump pubspec in a commit of its own, or tag the version it holds.
```

You tagged a version the commit does not hold. Either tag `0.16.0`, or push a
pubspec bump to `main` first and tag that commit. Do not tag a commit whose
pubspec you have not updated — that is the shape that broke the release of
2026-10-01.

### The tag uses the `dev-` prefix

```
::error::The tag dev-0.16.0 uses the dev- prefix, which is no longer a
channel: a dev build comes from a push to main, and 'dev' is the rolling
prerelease. Tag the version itself.
```

This is the old habit — seven of this repository's tags are `dev-*`, from when
that was how a dev build was made. It is refused rather than mapped, because
`dev` is now the rolling prerelease's own tag name: a `dev-0.16.0` push would
have deleted and recreated that prerelease, left its own tag with no release
and no assets, and labelled the binaries a dev build. Every job would have
succeeded. Tag `0.16.0`.

### The tag has something after the patch number

```
::error::Tag must be a semantic version with an optional prefix - 0.6.1,
v0.6.1, alpha-0.6.1 - and nothing after the patch number. Got
'beta-0.16.0-rc1'.
```

There is no release-candidate form. `beta-0.16.0-rc1` would have matched
`0.16.0` and published claiming to be the real release.

### A shallow checkout

```
::error::This checkout is shallow or not a repository, so the commit count
would be wrong. Use fetch-depth: 0.
```

Only reachable if a workflow loses its `fetch-depth: 0`. The build number
counts commits and the published-version guard reads every tag, and a shallow
clone answers `1` to the count — a plausible number that collides with every
other shallow build. The script refuses rather than produce one.

## If a release job fails halfway

**Re-run it.** Re-running a release increments the run attempt, which is the
slot in the build number, so the retry produces a number the stores have not
already refused — `110031` becomes `110032`.

Re-running `publish` alone is safe: it reuses the artifacts from the first
attempt, and the version and number it quotes come from the build job's
outputs rather than from a fresh derivation, so the release cannot describe a
build nobody made. That is the cheap option when the failure was in publishing
itself. It does not help when the job stopped on a missing or an unknown file:
the artifacts are the same, so it stops again.

On a **dev** build what the page then says depends on how far the first attempt
got, and all three outcomes are fine:

- It published. The first attempt retagged `dev` at this very commit, so the
  re-run baselines against itself and the list is replaced by "Nothing new:
  this is a rebuild of the commit the previous dev build came from". Google
  Play, if the first attempt did not get that far, says only "Full list on
  GitHub".
- It failed between clearing the old prerelease and publishing. `dev` is gone,
  so the re-run publishes the whole changelog under a `::warning::`. Google Play
  then shows the first entries that fit, which may not include this build's.
- It failed before clearing. `dev` still names the previous build, and the
  re-run produces the ordinary `## New in this build` list.

The binaries and the link are unaffected in all three, and the next push
restores the usual list.

Re-run the **whole workflow** when the failure was in a build, or when you do
not know which it was — the binaries then get the new slot as well as the
release text.

`google-play` and `testflight` can be re-run alone too: they send what the first
attempt built, and nothing reaches a store until the last call succeeds. GitHub
also re-runs them after `publish`. If one then goes red because the number has
already been used, that build was sent the first time and there is nothing to
fix. Re-running the whole workflow of a release after a successful upload sends
it again under the new number, so testers get one more update.

A dev build is the opposite: re-running one produces the same number on
purpose. It is disposable, and the fix for wanting a fresh one is another
commit. Both stores refuse a number they already have, so re-running all of a
dev build that was sent there ends red at `google-play` and `testflight`, with
nothing to fix.

## Google Play

Every build that is published on GitHub is also sent to Google Play. The tracks
are two lines at the top of `auto-release.yml`:

| Line | What goes there | Now | Later |
|---|---|---|---|
| `PLAY_TRACK_DEV` | every dev build, as `0.20.1-dev (121160)` | `alpha` | `alpha` |
| `PLAY_TRACK_RELEASE` | releases, as `0.20.1` | `alpha` | `production` |

They take the API's names, not Play Console's: `alpha` is the closed testing
track called Alpha, `beta` is **open** testing, `production` is everyone. A
name that does not exist fails the job, and the error lists the ones that do.

"What's new" there is taken from the GitHub page of the same build, in the 500
characters Google allows: for a dev build what is new since the previous one,
and for a release the main changes with "Full list on GitHub" under them. A dev
build with no new entry, or only ones about other platforms, says "Small
internal changes. Full list on GitHub". It does not say that nothing changed,
because code can change without an entry. What did not fit, or is not about
Android, is listed in the log of the `publish` job. To change the text of one
release, edit it in Play Console.

Google can review an upload before testers get it, and with managed publishing
on, somebody then has to publish it in Play Console. A new upload cancels a
review that is still running and sends its own build instead, so on a busy day
testers may only get the last one.

**While both lines say the same track, tag a release after the dev build of its
commit is done, and before the next push.** Google refuses a number lower than
the track already has. A dev build that comes second is harmless: its run goes
red and testers have the release. A release that comes second does not get to
Google Play at all.

The reasons for all of it are in [ADR 0020](adr/0020-google-play-from-ci.md).

### Setting it up, once

There is no key and no GitHub secret: Google is told to trust this repository's
own runs. Until this is done dev builds skip Google Play, and a release goes red
at the `google-play` job.

**1. Google Cloud.** Any project will do, the Firebase one included. As its
owner, open [Cloud Shell](https://shell.cloud.google.com), put the project's id
in the first line and run:

```bash
PROJECT=your-project-id
gcloud config set project "$PROJECT"
gcloud services enable androidpublisher.googleapis.com iam.googleapis.com \
  iamcredentials.googleapis.com sts.googleapis.com cloudresourcemanager.googleapis.com

# The account that uploads. It gets no role in the project and no key.
gcloud iam service-accounts create play-upload --display-name="qUnleashed Google Play upload"

# Trust GitHub for pushes to main and for pushed tags, of this repository only.
# The number is DarkFlippers/qUnleashed's id, which nobody can take over by
# taking the name.
gcloud iam workload-identity-pools create github --location=global --display-name="GitHub Actions"
gcloud iam workload-identity-pools providers create-oidc qunleashed \
  --location=global --workload-identity-pool=github \
  --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository_id=assertion.repository_id" \
  --attribute-condition="assertion.repository_id == '1223564890' && assertion.event_name == 'push' && (assertion.ref == 'refs/heads/main' || assertion.ref_type == 'tag')"

# Let those runs use the account.
NUMBER="$(gcloud projects describe "$PROJECT" --format='value(projectNumber)')"
gcloud iam service-accounts add-iam-policy-binding "play-upload@$PROJECT.iam.gserviceaccount.com" \
  --role=roles/iam.workloadIdentityUser \
  --member="principalSet://iam.googleapis.com/projects/$NUMBER/locations/global/workloadIdentityPools/github/attribute.repository_id/1223564890"

echo "PLAY_SERVICE_ACCOUNT = play-upload@$PROJECT.iam.gserviceaccount.com"
echo "PLAY_WORKLOAD_IDENTITY_PROVIDER = projects/$NUMBER/locations/global/workloadIdentityPools/github/providers/qunleashed"
```

**2. Play Console**, as the owner or an admin: Users and permissions → Invite
new users → the `play-upload@…` address. Under **App permissions** add
qUnleashed and tick only **Release apps to testing tracks**. Nothing under
Account permissions. If the upload answers with a permission error, add **View
app information (read-only)**: Google's help does not say whether the first one
includes it.

**3. GitHub**: Settings → Secrets and variables → Actions → **Variables**, and
add the two lines the script printed. They are not secrets.

The next push to `main` that builds is the first real run. To try it without
one, choose **Re-run all jobs** on the last `main` run, unless that build has
already been sent. If the upload fails, the GitHub release is not affected: fix
the setup and choose **Re-run failed jobs**.

### The signing key, before open testing or production

A phone can move between the GitHub APK and Google Play only if both are signed
with the same key. The GitHub one's certificate is, as SHA-256:

```
A7:03:93:80:39:47:E7:9A:87:0B:8D:E1:47:40:1E:45:8C:B4:D4:F1:04:6B:25:39:6B:AF:E4:73:C2:E7:8A:EE
```

Compare it with **App signing key certificate** on Play Console's Play app
signing page. If it is different, Google made a key of its own, and everybody
who changes source has to uninstall first. It can be replaced with ours only
**before the app is released to open testing or production**
([Google's help](https://support.google.com/googleplay/android-developer/answer/9842756)).

### Moving to production

1. In Play Console, give the service account **Release to production, exclude
   devices, and use Play App Signing** for qUnleashed.
2. Set `PLAY_TRACK_RELEASE: production` in a pull request. A release uses the
   workflow as it is in the tagged commit, so merge it before tagging.
3. Decide in the same pull request whether everybody gets a release at once, and
   what a dev build does while Google reviews a release - ADR 0020,
   Consequences.

## TestFlight

Every build that is published on GitHub is also sent to TestFlight, dev builds
and releases, by the `testflight` job. It signs the IPA of the same run, so the
build number is the one every other platform has. The IPA on GitHub stays
unsigned.

**Until the setup below is done the job is skipped, for releases too.** After
that, a failure turns the run red and leaves the GitHub release alone. Fix what
the job says and choose **Re-run failed jobs**: it sends the same build.

- A build shows in App Store Connect after Apple has processed it, which can
  take an hour. A group of internal testers then gets it, if it was made with
  **Enable automatic distribution**. A group of external testers gets a build
  only when somebody adds it there, and the first one after a beta review.
- Apple can still refuse a build while processing it. The run is green by then,
  and only an email from App Store Connect says so.
- **Tag a release after the dev build of its commit is done, and before the next
  push**, as for [Google Play](#google-play): Apple is reported to refuse a
  number lower than the last one within a version.
- Sending a release to the App Store is done by hand in App Store Connect:
  choose the build under the new version and submit it.

The reasons are in [ADR 0021](adr/0021-testflight-and-ios-notifications.md).

### Setting it up, once

It needs a paid Apple Developer account, and its Account Holder.

**1. The app's identifier**, on
[developer.apple.com](https://developer.apple.com/account/resources/identifiers/list):
Identifiers → + → App IDs → App. Bundle ID: Explicit,
`com.darkflippers.qunleashed`. Turn on **Push Notifications** in the list below
it. The Team ID is on the Membership details page.

**2. The app**, in [App Store Connect](https://appstoreconnect.apple.com): Apps →
+ → New App → iOS, with that Bundle ID. Apple refuses an upload for an app that
is not there yet. Then, under TestFlight, make a group of internal testers with
**Enable automatic distribution**. Internal testers are users of the App Store
Connect account, so invite them under Users and Access first.

**3. The key for uploads**, in App Store Connect: Users and Access →
Integrations → App Store Connect API. On a new account the Account Holder has to
press **Request Access** there first. Then Team Keys → +. Access: **Admin**,
because Xcode's cloud signing is refused to a lower role. The `.p8` file can be
downloaded once. The Key ID is beside the key, the Issuer ID above the list.

**4. Notifications.** On developer.apple.com: Keys → +, turn on **Apple Push
Notifications service (APNs)** for both Sandbox and Production, and download the
`.p8`. Then in the [Firebase console](https://console.firebase.google.com):
Project settings → Cloud Messaging → the iOS app → **APNs Authentication Key** →
Upload, as the **production** key, with the Key ID and the Team ID. This is
another key than the one in step 3, and it goes nowhere else.

**5. GitHub**: Settings → Secrets and variables → Actions.

| Name | Kind | Value |
|---|---|---|
| `APP_STORE_CONNECT_KEY_P8` | secret | the whole text of the `.p8` file from step 3 |
| `APP_STORE_CONNECT_KEY_ID` | variable | the Key ID from step 3 |
| `APP_STORE_CONNECT_ISSUER_ID` | variable | the Issuer ID from step 3 |
| `APPLE_TEAM_ID` | variable | the Team ID from step 1. **Add it last**: it is what turns the job on. |

The next push to `main` that builds is the first real run. When its build is on
an iPhone, send a message to the topic `app_release_ios` from the Firebase
console, under Messaging. Firebase reports success even when Apple's key is
wrong, so only the iPhone shows that step 4 worked.

### Telling iPhones about a release

Android gets a notification about a release from the release run. iPhones get
theirs when the version is in the App Store, and somebody has to send it:
Actions → **App Store release notification** → Run workflow, with the version.
It asks the App Store first and sends nothing while the App Store has another
version. A tap opens the app's page in the App Store.

iPhones get no notification about dev builds of the app, because TestFlight
sends its own. Firmware notifications are the same on both.

## Building locally with the things CI has

CI passes a set of defines from its own secrets — the map key, the build
server — plus the build identity `derive_version.sh` derives, in a JSON file it
writes outside the workspace. A local build gets none of them unless you say so,
which is usually right: `flutter run` works without any of it.

When you do want them, copy the template and fill in what you need:

```bash
cp dart-defines.local.example.json dart-defines.local.json
flutter run --dart-define-from-file=dart-defines.local.json
```

`dart-defines.local.json` is gitignored; the `.example.` file beside it is not,
so never put a real value in the template. [`local-config.md`](local-config.md)
lists the other local files a clone lacks.

| Key | What it is | Where it comes from |
|---|---|---|
| `QU_CHANNEL` | `local`, and leave it that way | — |
| `QU_SENTRY_DSN` | the project errors are reported to | Sentry → Project → Settings → Client Keys (DSN), and the `SENTRY_DSN` repo secret |
| `QU_CARTO_KEY` | basemap tiles | the `QU_CARTO_KEY` repo secret |
| `QU_BUILD_SERVER_KEY` | the Flibler build server | the `QU_BUILD_SERVER_KEY` repo secret |
| `QU_BUILD_SERVER_URL` | only to point at a different server; leave it empty for the public one | in CI, the `QU_BUILD_SERVER_URL` repo secret |
| `QLOG`, `QLOG_LEVEL` | make a build talk | see `LogService` |

**The DSN is public, and the auth token is not.** A DSN identifies a project
and authorises nothing but writing to it, which is why it is compiled into
every shipped binary and why it is safe in a file on your disk. Leave it empty
and the app says `[Telemetry] not reporting: no DSN was compiled in` once, in
the log, and sends nothing. The token is the next section.

**`QU_CHANNEL` stays `local`.** Setting it to `dev` or `release` makes your own
tree report as a build somebody could otherwise go and look at. `local` is the
compiled-in default for exactly that reason — see `BuildIdentity.channelName`
in `lib/services/build_identity.dart`.

### The auth token is not one of these

`SENTRY_AUTH_TOKEN` must **never** be a `--dart-define`: a define is compiled
into the binary, and anyone with the APK could read it out. It belongs in the
environment — `~/.sentryclirc` or a user-level variable — and is only needed
for uploading debug files, never for checking that an error arrives.

In CI it is a repository secret, read by the `Upload debug symbols to Sentry`
step in each of the four build jobs and by nothing else. No build step gets
it: on Android the Sentry Gradle Plugin mints the R8 mapping's UUID and ships
it inside the APK, but the mapping is *sent* by that same upload step
afterwards, so that a Sentry outage costs a warning rather than the release.
A run without the token builds and publishes normally and says so in the log
and the job summary; the traces from that build are just not symbolicated, and
its Android Java frames are not deobfuscated. That is deliberate — a fork has
to be able to build.

**The DSN's secret is `SENTRY_DSN`, and the define it becomes is
`QU_SENTRY_DSN`.** The two spellings are not a typo: the secret is named for
Sentry, beside `SENTRY_AUTH_TOKEN`, and the define is named for this app,
beside `QU_CARTO_KEY`. The four `Derive the build identity` steps map one to
the other. Nothing reads `secrets.QU_SENTRY_DSN` — a build wired to that name
compiles with the define empty, publishes green, and reports nothing, which is
what happened on the first push to `main` after ADR 0013 merged. The script
now says `::warning::No DSN` on a `dev` or `release` build rather than
omitting the define in silence, and says the same of the map key and the build
server key. `SENTRY_ORG` and `SENTRY_PROJECT` exist as
secrets but are read by nothing — `pubspec.yaml`'s `sentry:` block supplies
both to `sentry_dart_plugin`.

### Checking that reporting works

```bash
cp dart-defines.local.example.json dart-defines.local.json   # fill in the DSN
flutter run --dart-define-from-file=dart-defines.local.json
```

The build reports as `qunleashed@<version>-local+<build>` in the `local`
environment, so its events are one filter away from anything shipped. It sends
nothing before **Allow** is tapped in the window it opens with, or the switch in
Settings → Diagnostics is on. The console says `[Telemetry] not reporting:` and
the reason — which is how to tell "I forgot the define" from "nobody has
answered" from "the SDK is broken".

## The Linux runtime floor

A Flutter Linux app links against the host's GTK and GLib and ships neither, so
the oldest system the binary can start on is decided by the image it was
compiled on. `ubuntu-latest` is not a floor — it is whatever GitHub last
pointed that label at, and when it moved from 22.04 to 24.04 it took a
published asset with it: 0.11.2 could not start on Ubuntu 22.04, Mint 21.x,
Debian 12 or Ubuntu 23.10, because GLib 2.80 had added
`g_once_init_enter_pointer`, GObject's type machinery picks it up when compiled
against 2.80 headers, and 2.72 has never had it
([#280](https://github.com/DarkFlippers/qUnleashed/issues/280)).

So the Linux job pins its images, `ubuntu-22.04` for x64 and
`ubuntu-22.04-arm` for arm64, and `check_linux_abi.sh` asserts the floor after
every Linux build. Both architectures build on the same release, because the
floor is one promise; `--check-runner` refuses a pin that splits them.
`check_linux_abi.sh --print-floor` prints the current numbers rather than
repeating them here.

Two checks, because the ABI has two halves and neither substitutes for the
other:

| | |
|---|---|
| The build machine's GLib | GLib has no symbol versioning, so there is no general rule to apply to the finished binary — only a hand-maintained list of which symbol arrived in which release, which nobody is going to keep. The machine compiling it answers the same question in one number, and this is the half that catches #280. |
| The bundle's versioned references | glibc, libstdc++ and the C++ ABI do version their symbols, so the artifact states its own requirement and `objdump -T` is asked directly. |

**Raising the floor drops distributions**, so it is a release-note-worthy
decision and belongs in a commit of its own — one that edits the supported-systems
table in `README.md` in the same breath, because that table is the promise a
user reads, and `check_linux_abi_test.sh` holds it to `--print-floor`. The
packages take the glibc and GLib floor from `--print-floor` themselves. The
.rpm states glibc as a symbol version, `libc.so.6(GLIBC_2.35)(64bit)`, which
exists only for a glibc release that defines a version node of that name -
check that the new number does before raising it.

Two separate things will force the question, on different dates: GitHub
retiring the `ubuntu-22.04` or `ubuntu-22.04-arm` runner label, and 22.04
leaving Ubuntu's standard support in April 2027. Three ways out, in the order
they cost:

1. **Build in an `ubuntu:22.04` container** on a newer runner. Keeps the promise
   exactly as it stands; costs the container setup on every Linux build.
2. **Set `GLIB_VERSION_MIN_REQUIRED` and `GLIB_VERSION_MAX_ALLOWED` to
   `GLIB_VERSION_2_72`** in `linux/CMakeLists.txt`, which sets neither today.
   That is the gate GObject uses to decide which symbol to emit, so it fixes
   the GLib half on a newer image — but only the GLib half. glibc, libstdc++
   and GTK's own `GDK_VERSION_MAX_ALLOWED` still come from the image, and the
   artifact check would still have to pass. Useful, not sufficient on its own.
3. **Raise the numbers** in `check_linux_abi.sh`, update the README table, and
   say in the release notes which systems stopped being supported.

## The export-compliance declaration

`ios/Runner/Info.plist` sets `ITSAppUsesNonExemptEncryption` to `false`, which
is why App Store Connect stops asking about export compliance on every upload.
It is a statement to Apple, not a build setting, and whoever signs the
submission owns it — so the premises are here rather than in the commit that
added the key.

What it rests on, as of 0.17.3:

| | |
|---|---|
| TLS and the hashes | HTTPS through `package:http`, and `crypto`'s SHA-256/MD5 for firmware and update manifests. Standard, and exempt. |
| Crypto-1 | `lib/modules/cpp/hardnested` implements MIFARE Classic's cipher to attack it. A 48-bit symmetric key, under the 56-bit threshold that brings a symmetric algorithm into scope. |
| faaccrack | `lib/modules/cpp/faaccrack` recovers a rolling-code seed. A search over a keystream, not an implementation of a cipher that protects anything here. |

**Adding or vendoring a cipher above 56 bits means this key and the App Store
Connect answer both have to change**, and that is the sentence worth
remembering: in this repository, cryptographic code is a scheduled activity
rather than a one-off, so the premise sits in the part of the tree most likely
to move. The failure mode is not a red build — it is a false statement on a
submission, found by Apple or not at all.

`android/app/src/main/AndroidManifest.xml` has the other half of the
store-facing paperwork and it is not resolved: `MANAGE_EXTERNAL_STORAGE`
requires a Play declaration form, an approved use case and a demo video, and
nothing here defends it yet.

## The privacy manifest

`ios/Runner/PrivacyInfo.xcprivacy` is the second statement to Apple, and since
1 May 2024 the harder one: App Store Connect **rejects** an upload whose
manifest does not describe the required reason APIs the app uses. It is not a
warning and not a review note - it happens before a human sees the build.

Nothing in this project can see that gate. No job on a pull request builds iOS,
the release job builds unsigned, and the first machine that checks is Apple's,
after the `testflight` job has uploaded.
`test/privacy_manifest_test.dart` stands in for it and is the reason to read
this section before changing the file.

**iOS only, and that is a premise rather than an omission.** Apple's own
sentence names the platforms: "Describe the reasons your app or third-party SDK
on iOS, iPadOS, tvOS, visionOS, or watchOS uses these APIs." macOS is absent
from that list, and this project ships macOS as a DMG outside the Mac App Store
anyway - which is also why two real calls in the submodules are not gaps, see
below.

Two halves, and they fail differently.

**The data half** - `NSPrivacyTracking`, `NSPrivacyTrackingDomains`,
`NSPrivacyCollectedDataTypes` - feeds the privacy report and has to agree with
the App Privacy answers in App Store Connect. What is declared today:

| | |
|---|---|
| Crash data, performance data, other diagnostic data | Sentry, once the user has allowed it, with one switch that turns it off ([ADR 0013](adr/0013-observability-with-sentry.md) §1). `tracesSampleRate` is 1.0. Not linked to an identity and not used for tracking: there are no accounts and `sendDefaultPii` is false (§6.1). |
| Device id | Sentry's installation id, once the user has allowed reports (§6.1), and Firebase's, which `firebase_core` init alone sends, plus the FCM token of a signed build, which is what a notification is sent to. |
| **Coarse location, not declared: decide before the next upload** | Sentry derives a city from the address a report comes from (§6.3). Google Play is told; this manifest and the App Privacy answers are not. |
| **Precise location, deliberately absent** | The app reads location and never sends it. §6.2's scrubber replaces decimal coordinates of four or more places before any event leaves - deliberately narrow, and its own dartdoc says what that misses - and §6.4 masks `FlutterMap` in the replay for exactly this reason. Declaring it would be a false statement in the stricter direction. |

**The API half** - `NSPrivacyAccessedAPITypes` - is the one that rejects an
upload. Apple's rule is per binary: each executable or dynamic library that
uses a required reason API needs a manifest in *its own* bundle, and the same
page says a third-party SDK "can't rely on the privacy manifest files for apps
that link the third-party SDK". Both Podfiles say `use_frameworks!`, so every
development pod is its own dynamic framework and answers for itself - which is
why `qunleashed_hardnested` ships one of its own, through `resource_bundles` in
its podspec.

Plugins are different since #283. Swift Package Manager links every plugin that
ships a Swift package into the app's own executable, so for those this manifest
is the formal answer, and their own manifests ship beside it as resource
bundles. Of the plugins, only `irondash_engine_context` and
`super_native_extensions` are still frameworks of their own on iOS;
flipperlib's iOS pod compiles nothing.

So one of the app's three entries is **conservative**, and one is in part: the
uses behind them are real, but they are in `Flutter.framework`, a binary the
app's manifest does not formally answer for, and no Apple text promises it
covers them.

| Category | Reason | Why |
|---|---|---|
| `UserDefaults` | `CA92.1` | `flutter_foreground_task` and `universal_ble` both reach `UserDefaults.standard` and ship no declaration of their own. Both are in the app's executable since #283, so this entry is their formal answer rather than cover, and the only one of the three with a named cause this project can watch. `CA92.1` and not `1C8F.1`, which is for an App Group: this app is in none. |
| `SystemBootTime` | `35F9.1` | The engine declares `35F9.1` itself, and this entry is conservative cover for it. Sentry's Cocoa SDK ships its own manifest, but since #283 its code is in the app's executable - the `Sentry.framework` beside it is a stub that carries only that manifest - so for Sentry this entry is the formal answer. The call this repository owns is `lib/modules/cpp/hardnested/util_posix.c`, and it is declared **in the pod's manifest**, not this one, because that is the framework it lands in. |
| `FileTimestamp` | `C617.1` | Every first-party `File.stat()` and `lastModified()` read goes through `dart:io`, so the symbol is in `Flutter.framework` - which declares this category itself, with `0A2A.1` and `C617.1`. Declared here as well, conservatively. `C617.1` covers metadata of files in the app container; `DDA9.1` was rejected because it forbids sending anything derived off-device, which a log line cannot promise. `0A2A.1` is not available to an app - Apple allows it only to third-party SDKs, which is how the engine declares it and this app may not. |

**What is actually guarded, and why that is the half worth guarding.**
`test/privacy_manifest_test.dart` reads `.flutter-plugins-dependencies` - the
file `flutter pub get` writes - walks the iOS half of every plugin Flutter
resolved, and pins the set of plugins that use a required reason API and
declare none themselves. Today that set is exactly three:

| finding | answered by |
|---|---|
| `flutter_foreground_task:UserDefaults` | the app's `CA92.1` |
| `universal_ble:UserDefaults` | the app's `CA92.1` |
| `device_info_plus:DiskSpace` | nothing, deliberately - see below |

This is the half that moves. This repository's own Apple code uses exactly one
such API and now ships a manifest beside it, in the pod that compiles it; the
plugin set changes on every dependency bump, and a bump is how `CA92.1` came to
be needed at all. A fourth entry fails the test with the plugin's name, instead
of arriving as a rejected upload months later. The two rules that keep it
honest are both derived rather than listed: a plugin whose iOS podspec declares
no `source_files` compiles nothing into the app and is skipped - which is
flipperlib's position, and stops being true the day it gains native iOS code -
and `Package.swift` is read as the build manifest it is rather than as product
code.

**One category is used and declared nowhere.**
`device_info_plus` 13.3.0 reads `NSFileSystemSize` and `NSFileSystemFreeSize`
unconditionally in `FPPDeviceInfoPlusPlugin.m`, and ships a manifest whose
`NSPrivacyAccessedAPITypes` is an empty array. That call **is** reached on iOS:
`lib/modules/extensions/super_native_extensions/lib/src/drag_interaction/long_press_handler.dart`
awaits `DeviceInfoPlugin().deviceInfo` with no platform guard on every
long-press drag, and only reads the result under `if (deviceInfo is
AndroidDeviceInfo)` - so on iOS the value is fetched and thrown away. The
sibling call in `super_context_menu` is guarded with
`defaultTargetPlatform == TargetPlatform.android` and shows what the fix looks
like.

No disk-space reason is declared here, because none of Apple's four describes
fetching a number and discarding it. Since #283 the symbol is in the app's
executable rather than `device_info_plus.framework`, so the declaration is
arguably this manifest's to make. Two ways out, in the order they are worth
trying: guard that call in our fork of
`super_native_extensions` (a pull request there plus a submodule bump here);
failing that, declaring `85F4.1` or `E174.1` is a statement whoever submits has
to be willing to make. Version 13.3.0 still declares nothing. The first upload is where Apple would name it.

`file_picker` 8.3.7 ships an empty manifest too, and has no required reason API
call to declare, so it is not in the same position.

## What is not automated yet

Honest list, so nobody waits for something that is not coming.

| | |
|---|---|
| The App Store | A release reaches TestFlight by itself, once [that is set up](#testflight). Sending it to review, and [telling iPhones](#telling-iphones-about-a-release) when it is out, is done by hand. |
| The *decision* in the version bump after a release | `open-next-cycle` proposes a minor bump and opens the pull request; which digit moves is still a person's call (fact 2). |
| Release commits in the submodules | Each Sentry release gets the app's commits automatically. [ADR 0013](adr/0013-observability-with-sentry.md) §3 wants flipperlib's and dartufbt's too, so a suspect commit can be found in a submodule; they go as event tags today, not as release commits. |
| winget | [ADR 0018](adr/0018-windows-installer-and-app-updates.md) §7: the first submission to `microsoft/winget-pkgs` is a manual pull request, and the `komac update` step that follows each stable release needs a classic token with `public_repo` and a fork of `winget-pkgs`. Neither exists yet. |
| `installerStore` | 0014 §1 wants the actual install source — TestFlight, Play, a sideload — read at runtime and reported. Not read anywhere yet. |

## Where each piece lives

| | |
|---|---|
| `.github/scripts/derive_version.sh` | The one place a trigger becomes a build identity: version, number, channel, three commits. Everything above is this script. |
| `.github/scripts/derive_version_test.sh` | Its tests. Run it directly; it needs no Flutter. |
| `.github/scripts/pubspec_version.sh` | The one reader of pubspec's version line, for every script and workflow that needs it. `windows.ps1` cannot run it and repeats the rule. Its tests are beside it. |
| `.github/scripts/build/common.sh` | What the four bash build scripts share: the version their files are named after, which Flutter they run, and how they run it. A local build with neither version variable set takes pubspec's; `FLUTTER_BIN` picks a Flutter that is not the one on `PATH`. `build_common_test.sh` is its test, and starts the build scripts up to their first call to Flutter. |
| `.github/scripts/check_changelog.sh` | The changelog's shape, including that its version line agrees with pubspec. Its tests are beside it. |
| `docs/changelog-rules.md` | What goes in the changelog and in what shape - the rules `check_changelog.sh` enforces, and the judgement it cannot. |
| `.github/scripts/open_next_cycle.sh` | The pubspec bump and changelog reset the release-day pull request carries. Its tests are beside it. |
| `.github/scripts/cycle_milestone.sh` | The cycle's milestone: created on a dev build, closed on a release. Its tests are beside it. |
| `.github/scripts/check_linux_abi.sh` | The Linux runtime floor, checked after every Linux build. `--print-floor` states it. It also holds the checks `build/linux.sh` calls on the debug information Sentry gets and on the stripped copy it packages. Its tests are beside it. |
| `.github/scripts/build/linux_package.sh` | The Linux downloads: a .deb, an .rpm, an Arch package and an AppImage per architecture, built from the stripped bundle with a pinned nfpm and AppImage runtime. It opens each package again, compares the bundle inside with the one built and runs `check_linux_abi.sh` over it. `linux_package_test.sh` is its test; [ADR 0019](adr/0019-linux-packages.md) is the decision. |
| `linux/packaging/` | What the packages add around the bundle: the `.desktop` file that gives the window its icon, the AppStream metainfo, the udev rule for the USB serial port and DFU mode, the nfpm config and the AppImage's `AppRun`. |
| `.github/scripts/check_release_assets.sh` | The files a release publishes, by name, all but `SHA256SUMS`. The publish job stops when one is missing or when `dist/` holds another, and publishes all of `dist/` once it passes - so a download that is added, renamed or dropped changes this list. Its tests are beside it. |
| `.github/scripts/release_body.sh` | What a release page says: the whole changelog for a release, what is new since the previous dev build for a dev one. Its tests are beside it. |
| `.github/scripts/play_whats_new.py` | What Google Play shows under "What's new": the entries on the release page that fit and are about Android. Its tests are beside it. |
| `.github/scripts/testflight.py` | Signs the iOS app a run built and sends it to TestFlight. Its tests are beside it, with stand-ins for Apple's tools. |
| `.github/workflows/auto-release.yml` | The triggers, the five builds, the publish job, the rolling prerelease, the Google Play and TestFlight uploads, the cycle opener and the two milestone jobs. |
| `.github/workflows/app-store-push.yml` | The notification that tells iPhones a version is in the App Store. Started by hand. |
| `ios/Runner/Runner.entitlements` | What a signed iOS build may do: receive notifications. Set in `ios/Flutter/Release.xcconfig`, and read by `testflight.py`. |
| `lib/services/build_identity.dart` | How the app reads what was compiled in, and formats it for a person. |
| `windows/packaging/qunleashed.iss` | The Windows installer. Its `AppId` must never change - [ADR 0018](adr/0018-windows-installer-and-app-updates.md) says why. `windows.ps1` compiles it into the one Windows download, beside the app, and fails without `ISCC` on any machine. The release job then installs and uninstalls that download (`windows_smoke_test.ps1`) before anything is uploaded. |
| `windows/packaging/launcher.cs` | The one Windows download's own code: started with a `/` switch it runs the setup inside it with the same switches, started with `--update` it unpacks the app into a folder it removes afterwards and runs it - the in-app update's window - and otherwise it unpacks the app and runs it. Winget and the smoke test rely on the first, the in-app update on the second - [ADR 0018](adr/0018-windows-installer-and-app-updates.md) §5 and §9. `windows_launcher_test.ps1` tests the second and the third over a stand-in for the app, on every pull request and in the release job before the build. |
| `lib/services/app_update/` | The in-app update: it reads each track's `SHA256SUMS` and the `RELEASE_NOTES.md` it lists, so both names, and `SHA256SUMS`'s line format, are load-bearing beyond `checksums.sh` and `auto-release.yml`. It drops the notes' first line when that starts `version: `, and the last when it is the `[All changes](...)` link. On Windows its window, which runs the setup, is `lib/services/windows_setup/`. |
| `ios/Runner/PrivacyInfo.xcprivacy` | The app's privacy manifest, wired into the Runner target's `Resources` phase. `test/privacy_manifest_test.dart` guards both halves. |
| `android/app/build.gradle.kts` | The Sentry Android Gradle Plugin's configuration: the R8 mapping's UUID, which ships in the APK, and what the plugin is told not to do — including send anything. |
| `.github/actions/upload-debug-symbols/` | Every debug file that leaves a build job: the Dart plugin's upload, and `upload_r8_mapping.sh` with its own pinned `sentry-cli`. Both report into the job summary, and neither can fail a release — a Sentry fault must not discard one that is already built. |
| `.github/scripts/verify_apks.sh` | The opposite trade, deliberately: it *can* fail a release, because what it checks is the APK rather than the upload. A mapping that did not reach Sentry can be sent again from the same commit; an APK that shipped with no UUID in it can never be addressed, so only a rebuild fixes it. |
| `pubspec.yaml` | The version. Nothing else about the identity lives here — the build number is derived. |
