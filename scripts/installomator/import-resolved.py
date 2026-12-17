#!/usr/bin/env python3
"""Turns resolve.sh output into recipes/installomator-resolved.json.

    python3 scripts/installomator/import-resolved.py resolved.tsv

Runs in the trusted half of the workflow: it only reads the TSV the label run produced and
keeps rows that look like plain data (https download, version, Team ID, app name), so a
broken or hostile label can at worst leave its own row out. Labels already imported from
GitHub releases (recipes/installomator.json) are skipped; Uptick checks those itself.
"""
import json
import re
import sys
from datetime import date, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "recipes" / "installomator-resolved.json"
STATIC = ROOT / "recipes" / "installomator.json"
# A vendor page that fails today usually works tomorrow (DaisyDisk, LaunchBar), so a label that
# no longer resolves keeps its last result this long, marked with the day it first failed.
KEEP_DAYS = 14
TYPES = {"dmg", "zip", "pkg", "pkgInDmg", "pkgInZip"}
VERSION = re.compile(r"[0-9][0-9A-Za-z.\-_+]{0,39}")
URL = re.compile(r"https://[^\s\"'<>]{4,600}")
TEAM = re.compile(r"[A-Z0-9]{10}")


def app_name(name, app):
    n = app or (name + ".app" if name else "")
    n = n if n.endswith(".app") else n + ".app"
    return n if 4 < len(n) < 120 and not re.search(r"[$/`\\]", n) else None


def major(version):
    return re.match(r"[0-9]+", version).group(0)


def carry_over(recipes, seen, today):
    """Yesterday's recipes for labels that failed today, until KEEP_DAYS have passed."""
    ids, kept = {r["id"] for r in recipes}, []
    for old in json.loads(OUT.read_text(encoding="utf-8")) if OUT.exists() else []:
        key = (old["app"].lower(), old["team"])
        if old["id"] in ids or key in seen or (*key, major(old["version"])) in seen:
            continue
        since = old.setdefault("staleSince", today.isoformat())
        if today - date.fromisoformat(since) <= timedelta(days=KEEP_DAYS):
            kept.append(old)
    return kept


def main():
    static = {r["id"] for r in json.loads(STATIC.read_text(encoding="utf-8"))} if STATIC.exists() else set()
    static_apps = {(r["app"].lower(), r["team"]) for r in json.loads(STATIC.read_text(encoding="utf-8"))} if STATIC.exists() else set()
    rows = {}
    for line in Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace").splitlines():
        cols = line.split("\t")
        if len(cols) == 9:
            cols.append("")
        if len(cols) != 10:
            continue
        label, arch, name, app, kind, url, version, team, key, installer = (c.strip() for c in cols)
        rows.setdefault(label, {})[arch] = dict(name=name, app=app, kind=kind, url=url, version=version, team=team,
                                                key=key, installer=installer)

    # One recipe per app, Team ID and major version: Firefox and Firefox ESR, or OmniFocus 3 and 4,
    # ship the same app from the same team, and Uptick picks the one matching the installed major.
    recipes, seen, reasons = [], set(static_apps), {}
    for label in sorted(rows):
        rid = f"installomator/{label}"
        arm, intel = rows[label].get("arm64"), rows[label].get("i386")
        base = arm or intel
        why = None
        app = app_name(base["name"], base["app"])
        if rid in static:
            why = "imported from GitHub"
        elif not app:
            why = "no app name"
        elif base["kind"] not in TYPES:
            why = f"type {base['kind'] or 'none'}"
        elif not TEAM.fullmatch(base["team"]):
            why = "no Team ID"
        elif not VERSION.fullmatch(base["version"]):
            why = "no version"
        elif not (arm and URL.fullmatch(arm["url"])):
            why = "no download"
        elif (app.lower(), base["team"]) in seen or (app.lower(), base["team"], major(base["version"])) in seen:
            why = "duplicate"
        if why:
            reasons[why] = reasons.get(why, 0) + 1
            continue
        seen.add((app.lower(), base["team"], major(base["version"])))
        r = {"id": rid, "app": app, "team": base["team"], "version": base["version"], "url": arm["url"], "kind": base["kind"]}
        if intel and URL.fullmatch(intel["url"]) and intel["url"] != arm["url"]:
            r["urlIntel"] = intel["url"]
        if base["key"] == "CFBundleVersion":
            r["versionKey"] = "build"
        # The download holds an installer app to open, not the app itself.
        if base["installer"]:
            installer = app_name("", base["installer"])
            if not installer:
                reasons["installer name unknown"] = reasons.get("installer name unknown", 0) + 1
                seen.discard((app.lower(), base["team"], major(base["version"])))
                continue
            # Docker's CLIInstaller lives inside Docker.app itself: that is a normal app download.
            if installer.lower() != app.lower():
                r["installer"] = installer
        recipes.append(r)
    kept = carry_over(recipes, seen, date.today())
    recipes = sorted(recipes + kept, key=lambda r: r["id"])
    OUT.write_text(json.dumps(recipes, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    print(f"{len(rows)} labels, {len(recipes)} resolved into {OUT.relative_to(ROOT)}")
    print(f"  of those {len(kept)} kept from an earlier run: {', '.join(r['id'].split('/')[1] for r in kept)}")
    for why, n in sorted(reasons.items(), key=lambda x: -x[1]):
        print(f"  skipped {n}: {why}")


if __name__ == "__main__":
    main()
