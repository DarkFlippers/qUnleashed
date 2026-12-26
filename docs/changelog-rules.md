# Changelog rules

`CHANGELOG.md` is the release notes: a release publishes it as it stands at the
tag, and each dev build publishes the bullets that are new since the previous
one. This file is what goes in it and in what shape.
[`releasing.md`](releasing.md) is what happens to it at release time.
`.github/scripts/check_changelog.sh` enforces the shape on every pull request
and push to `main`; nothing enforces the judgement, which is why it is written
down here.

## What the file holds

`CHANGELOG.md` holds **one** set of notes: everything since the last stable
release, accumulating across the dev builds in between. There is no "changes
since 0.14.1" line, because a dev build is not a predecessor anybody installed
on purpose - the question the file answers is "what is new since the last
release", and the answer runs until the next one.

Write the entry **in the pull request that makes the change**, not at release
time. A release should be a tag on notes that are already written;
reconstructing six weeks of them from commit messages is how 0.12.1 ended up
with none at all.

## Which pull requests need an entry

Every one that changes something a user of the app could notice. Most do not -
a CI fix, a Crowdin sync or a test-only branch has nothing a user would read -
and a gate that is wrong that often needs a bypass label,
which then gets used without being read. So the guard does **not** check
whether a pull request added an entry at all; judgement stays with the author
and the review, and a green `check_changelog.sh` is no evidence either way.

**A dependency or submodule bump is judged by what moved, not by the diff.**
The diff of a bump is a version number or a commit id; the user-facing change
is in the changelogs of the packages that moved, or in the submodule's commits
since its last pin - a `flipperlib` fix reaches users only through one. Read
them and ask which a user of *this* app could feel - a bump that fixes a
launch freeze on a new iOS, or a Bluetooth drop, is an entry, however
infrastructural the pull request looks.

## The shape

```markdown
## Main changes
- Version: 0.16.0
- Tools: **The pull request's title** (by @mishamyte | PR #264 | Closes #142)
## Other changes
- Fixed: **The smaller ones, same shape** (by @apfxtech, @mishamyte | PR #265 | Fixes #150, #151)
```

**One entry per pull request: its area, then its title in bold from a capital
letter, then the credit - and nothing else.** A later pull request on the same
feature gets a line of its own, never an extension of an earlier bullet - the
credit then says which pull request did what. A title with an area prefix
loses it to the area (`Windows: an installer...` reads `Windows: **An
installer...**`); one without takes one (`Build the Linux release...` reads
`Linux: **Build the Linux release...**`). A pull request that also fixed
something its title does not name - and that users of the last release had -
may keep a `Fixed:` line for it under `Other`, in the same shape. A title
may hold a single `*` (`*.sub`) but not `**`, which would end the bold.

**A bullet is one line, however long.** The credit has to be the last thing on
it, so a bullet wrapped across two lines fails with "no well-formed credit" -
the guard reads line by line and cannot see a continuation.

- **Two sections.** `## Main changes` is what somebody would install the build
  for; `## Other changes` is everything else.
- **`- ` bullets**, never `* `, and every bullet opens with an area and a
  colon - `Tools:`, `Archive:`, `Connection:`, `Fixed:`.
- **Every bullet credits somebody**, last on the line:
  `(by @user)`, plus `| PR #1` when there is one and `| Closes #2` or
  `| Fixes #2` when it closed an issue. One pull request per bullet; an issue
  clause may name several - `Closes #548, #549`.
  A change pushed straight to `main` has no pull request to cite and carries
  just the author. The form is unleashed-firmware's, which also uses
  `(OFW PR 4462 | by @kormax)` for something taken from upstream.
- **Every author of the pull request**, comma-separated: `(by @a, @b)`. The
  guard refuses any other spelling of two, such as `(by @a | and @b)`.
- **Areas may carry a hyphen, a dot, a plus or a space** - `Sub-GHz:`,
  `Pixel Draw:` - but must start with a letter.
- **Say which platform it is for, when it is one.** Google Play's "What's new"
  leaves out an entry whose area names Windows, macOS, Linux, iOS or a
  computer, and one whose title does - unless that title, or the area, also
  names Android or a phone. It has 500 characters for all of them, so a short
  title is more likely to be there.
- **The version line** is `- Version: <major.minor.patch>`, first under
  `## Main changes`, and agrees with `pubspec.yaml`. It is not yours to change:
  the release-day pull request moves both together - see
  [`releasing.md`](releasing.md#immediately-after-a-release-open-the-next-cycle).
