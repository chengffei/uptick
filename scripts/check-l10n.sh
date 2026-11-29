#!/bin/bash
# Fails if any language is missing a key that zh-Hans has, or has a key nobody else has.
# Uptick ships en, zh-Hans, zh-Hant, ja, ko, de, fr, es. Keys are the English text.
set -e
cd "$(dirname "$0")/../Resources"
keys() { grep -oE '^"([^"\\]|\\.)*" =' "$1/Localizable.strings" | sort; }
ref=$(keys zh-Hans.lproj); fail=0
for l in zh-Hant ja ko de fr es; do
    if ! diff <(echo "$ref") <(keys $l.lproj) >/dev/null; then
        echo "$l: keys differ from zh-Hans"; diff <(echo "$ref") <(keys $l.lproj) || true; fail=1
    fi
done
[ $fail = 0 ] && echo "l10n ok: $(echo "$ref" | wc -l | tr -d ' ') keys x 7 languages"
exit $fail
