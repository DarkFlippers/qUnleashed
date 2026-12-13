# Translating qUnleashed

For translators, and short on purpose. The repository's own
[README](../README.md#translations) covers the mechanics — where the work
happens, why a file edited here is reverted, and how a language is enabled.
This is what is useful once you are in Crowdin looking at a string.

## Your work ships as you go

Nothing waits for a language to be finished. A string you translate ships; one
nobody has reached yet falls back to English in that same screen until it is
done. So a translation is useful from its first string and there is no
threshold to clear.

The sync runs once a day, so expect your work in the app within about a day.

## `languageName` — read this one first

One string behaves unlike every other:

```
languageName = "English"
```

Translate it as **the name of your language, written in your language** —
`Deutsch`, `Русский`, `Українська`, `Polski`. Not as a translation of the word
"English".

It is what the language picker shows for your language, whatever language the
app is currently running in, so it has to be readable to someone who does not
speak that one. Left as "English", it puts a second "English" in the list.

## Placeholders

237 strings carry a placeholder in braces. **Keep every one exactly as it is,
spelling included** — the app substitutes a value at runtime, and a renamed or
dropped placeholder is a blank where a number should be, or a crash.

```
{message}: {reason}
```

Move them wherever your grammar needs: `{reason} — {message}` is fine.
`{Reason}` or `{причина}` is not.

Twenty-four strings pick a form by a number:

```
{count, plural, one{1 frame} other{{count} frames}}
```

Keep the structure and the keywords (`plural`, `one`, `other`), and use the
categories your language actually has — Russian, Ukrainian and Polish need `few`
and `many` where English needs only `one` and `other`. Crowdin shows the right
set of boxes for your language.

Do not add an exact-number branch such as `=1` or `=0`. `gen-l10n` folds `=1`
into `one` and then drops it as overridden, so it costs a build warning and
shows nothing. The English source carries none, deliberately.

## Terms to leave alone

Product, protocol and file names stay in Latin script, spelled exactly as
below. They are what a user searches the web for, and several are printed by the
Flipper on its own screen, where they are not translated either.

| | |
|---|---|
| **Products** | Flipper, Flipper Zero, Unleashed, qUnleashed |
| **Protocols and features** | MIFARE, Sub-GHz, NFC, RFID, iButton, Bad USB, Infrared, DFU, BLE |
| **Tools and sources** | uFBT, `manifest.yml`, `application.fam`, CubeProgrammer, Flipper-IRDB, IRDB, GitHub |
| **Formats and acronyms** | API, SDK, USB, GIF, PNG, RAW, URL, JavaScript |
| **Addresses** | `lab.flipper.net`, OpenCycleMap, and every other URL |

Every term above is one that actually appears in `app_en.arb`; the list is not
aspirational.

Two that look like mistakes and are not. **ApertureFox** is the name behind the
project. **Non-Return-to-Zero**, in `Pulse Code Modulation
(Non-Return-to-Zero)`, is an encoding's full name — the words can be translated,
but prefer whatever your language's technical writing already uses.

Where your language normally transliterates a name of this kind, say so in a
Crowdin comment rather than deciding alone. It is better settled once, for
everyone.

## Tag, not card

The English says **tag** for the NFC or RFID object the Flipper reads or
emulates, whatever its shape: a card, a key fob or a sticker. Use your
language's usual word for an NFC tag, not the word for a card or for a label.
A key name that still says `Card`, such as `mfSourceCard`, means the same tag:
it is kept only so its translations stay linked. **SD card** stays a card.

## Context is already there

All 1456 strings carry a description saying where the string appears and what it
means, and Crowdin shows it beside the string. For a bare word it says whether
it is a verb or a noun, which English leaves ambiguous and most languages do
not.

If a description is unclear or wrong, that is worth an issue. A description that
misleads a translator is a defect in this repository, not in the translation.

## Three things the descriptions will not tell you

- **Use your language's capitalisation, not English's.** Buttons and menu items
  are Title Case in English; most languages do not do that.
- **`\n` is a line break.** Keep it where the layout needs it, which is usually
  where English has it.
- **Length matters.** A label two or three times the English is likely to be cut
  off on a phone. Where your language has a shorter form, prefer it.

## How a translation reaches the app

Crowdin exports it, a nightly job opens a pull request, and merging it ships
it. Two things in that path are worth knowing if it ever goes wrong.

Crowdin names its Spanish `es-ES`, and the file it writes is `app_es.arb` —
`crowdin.yml` decides that. Those have to agree or the build refuses the pair,
so a **Custom Post-Export Processor** app (Project Settings → File Processors)
rewrites the `@@locale` line to match the filename as the file leaves Crowdin.
Its code lives in this repository at `.github/crowdin/normalise_locale.js`, and
[0016](adr/0016-the-translation-branch-has-one-owner.md) says why there.

If that app is removed or edited, the nightly pull request goes red and names
the file. Fixing it means putting the snippet back, not editing the
translation — the next export would undo that.
