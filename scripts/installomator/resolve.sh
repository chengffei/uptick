#!/bin/bash
# Resolves Installomator labels whose version and download are computed by shell
# (curl a vendor page, parse it) into plain data. Runs in GitHub Actions only, never on
# a user's Mac: Uptick reads the result as data and executes nothing.
#
#   scripts/installomator/resolve.sh INSTALLOMATOR_DIR OUT.tsv
#
# Each label runs twice, once as an Apple silicon Mac and once as an Intel Mac, because
# many labels pick the download by `arch`. Output columns, tab separated:
#   label  arch  name  appName  type  downloadURL  appNewVersion  expectedTeamID  versionKey  installer
set -u
SRC="$1/fragments"; OUT="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
RUNNER="$WORK/runner.zsh"

{
  echo '#!/bin/zsh'
  echo 'label="$1"; fakeArch="$2"'
  echo 'installedOSversion=$(sw_vers -productVersion); userLanguage="en_US"'
  echo 'DEBUG=1; INSTALL=""; NOTIFY=silent; LOGGING="ERROR"; curlOptions=()'
  cat "$SRC/functions.sh"
  # After functions.sh, so these win: no logging, no exits that skip the output line.
  cat "$HERE/overrides.zsh"
  echo 'case $label in'
  cat "$SRC"/labels/*.sh
  echo '*) exit 3 ;;'
  echo 'esac'
  echo 'emit'
} > "$RUNNER"
# Labels that call /usr/bin/arch directly get the faked answer too.
sed -i '' 's#/usr/bin/arch#arch#g' "$RUNNER"
chmod +x "$RUNNER"

: > "$OUT"
ls "$SRC/labels" | sed 's/\.sh$//' > "$WORK/labels"
# 8 at a time, 45 s each: a hung vendor page costs one label, not the run. The `sh -c … exit 0`
# matters: BSD xargs stops launching anything once a command dies from a signal (the alarm).
for a in arm64 i386; do
  xargs -P 8 -I{} sh -c 'perl -e "alarm 45; exec @ARGV" "$0" "$1" "$2"; exit 0' "$RUNNER" {} "$a" \
    < "$WORK/labels" >> "$OUT" 2>/dev/null
done
echo "resolved $(wc -l < "$OUT") label runs from $(wc -l < "$WORK/labels") labels"
rm -rf "$WORK"
