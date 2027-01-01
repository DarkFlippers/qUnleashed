#!/usr/bin/env bash
# Covers check_translation_languages.py.
#
# It runs in the nightly Crowdin sync only, against a project no pull request
# can see, so this is where a mistake in it would show.
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/check_translation_languages.py"
CROWDIN_YML="$HERE/../../crowdin.yml"
failures=0

pass() { printf '  ok    %s\n' "$1"; }
fail() {
  printf '  FAIL  %s\n' "$1"
  printf '%s\n' "${2:-}" | sed 's/^/          /'
  failures=$((failures + 1))
}

# expect <name> <exit code> <text its output has> <id:two-letter code>...
# A language's name here is its id with "Name of" before it.
expect() {
  local name="$1" want="$2" text="$3" got=0 out languages='' entry
  shift 3
  for entry in "$@"; do
    languages+="${languages:+,}{\"id\":\"${entry%:*}\",\"name\":\"Name of ${entry%:*}\",\"twoLettersCode\":\"${entry#*:}\"}"
  done
  out="$(printf '{"data":{"sourceLanguage":{"id":"en","name":"English","twoLettersCode":"en"},"targetLanguages":[%s]}}' \
    "$languages" | python3 "$SCRIPT" 2>&1)" || got=$?
  if ((got == want)) && [[ "$out" == *"$text"* ]]; then
    pass "$name"
  else
    fail "$name" "exit $got, wanted $want with: $text"$'\n'"$out"
  fi
}

# The project as it was on 2026-12-26.
expect "one variant per language passes" 0 "9 languages" \
  fr:fr es-ES:es be:be de:de ko:ko ru:ru uk:uk hr:hr
expect "two variants of one language are refused, both named" 1 \
  "::error::Name of de (de) and Name of de-AT (de-AT) would share app_de.arb." \
  de:de uk:uk de-AT:de
expect "an English variant is refused: it would replace the source" 1 \
  "::error::English (en) and Name of en-GB (en-GB) would share app_en.arb." \
  en-GB:en
# Sorani and Kurmanji: the code is not always the start of the id.
expect "every clash is named, not just the first" 1 "would share app_ku.arb." \
  de:de de-AT:de ckb:ku kmr:ku
expect "and the way out is" 1 "Disable the others in Crowdin." \
  de:de de-AT:de

# An answer that is not a project has to stop the sync too.
if printf '' | python3 "$SCRIPT" >/dev/null 2>&1; then
  fail "no answer at all is a failure"
else
  pass "no answer at all is a failure"
fi

# The script reads one code, so crowdin.yml has to name the files by it.
config="$(sed 's/#.*//' "$CROWDIN_YML")"
if [[ "$config" == *'translation: "/translations/app_%two_letters_code%.arb"'* ]]; then
  pass "crowdin.yml names the files by the code the script reads"
else
  fail "crowdin.yml names the files by the code the script reads" "$config"
fi
if [[ "$config" != *languages_mapping* ]]; then
  pass "and gives none of them another name"
else
  fail "and gives none of them another name" "$config"
fi

# After the download there is nothing left to see, so the step has to come
# first and be able to stop it. The script is last in its pipe because a `run`
# without a `shell` has no pipefail.
sync="$(sed 's/#.*//' "$HERE/../workflows/crowdin-rx.yml")"
sync="${sync#*- name: Check every language has a file of its own}"
sync="${sync%%- name: Find the translation pull request*}"
if [[ "$sync" == *$'| python3 .github/scripts/check_translation_languages.py\n'*"uses: crowdin/github-action"* ]] &&
  [[ "$sync" != *if:* && "$sync" != *continue-on-error:* && "$sync" != *runs-on:* ]]; then
  pass "a failure here stops the sync before the download"
else
  fail "a failure here stops the sync before the download" "$sync"
fi

echo
if ((failures > 0)); then
  echo "$failures failed."
  exit 1
fi
echo "All passed."
