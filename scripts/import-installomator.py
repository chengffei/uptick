#!/usr/bin/env python3
"""Imports Installomator labels that take their download from GitHub releases.

    python3 scripts/import-installomator.py            # download Installomator main and import
    python3 scripts/import-installomator.py LABELS_DIR # import from a local fragments/labels folder

Writes recipes/installomator.json; build-recipes.py merges it into recipes/index.json.

Only labels that call `downloadURLFromGit owner repo`, install a dmg or zip, and name an
expectedTeamID are imported: Uptick checks those without running any of the label's shell.
Labels carry no bundle identifier, so an imported recipe matches an installed app by file
name and Team ID together, and Uptick tries it only when no other source knows the app.

Installomator is Apache-2.0 licensed: https://github.com/Installomator/Installomator
"""
import io
import json
import re
import sys
import tarfile
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "recipes" / "installomator.json"
TARBALL = "https://codeload.github.com/Installomator/Installomator/tar.gz/refs/heads/main"

GIT = re.compile(r'downloadURLFromGit\s+"?([A-Za-z0-9_.-]+)"?\s+"?([A-Za-z0-9_.-]+)"?\s*\)')
FIELD = r'^\s*{}="?([^"\n]*)"?\s*$'


def labels_from_tarball():
    data = urllib.request.urlopen(TARBALL, timeout=60).read()
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tar:
        for member in tar.getmembers():
            if "/fragments/labels/" in member.name and member.name.endswith(".sh"):
                yield Path(member.name).stem, tar.extractfile(member).read().decode("utf-8", "replace")


def labels_from_dir(folder):
    for path in sorted(Path(folder).glob("*.sh")):
        yield path.stem, path.read_text(encoding="utf-8", errors="replace")


def values(text, key):
    return [v.strip() for v in re.findall(FIELD.format(key), text, re.M)]


def asset_pattern(names):
    """One archiveName becomes an anchored regex; several (one per architecture) are dropped,
    since Uptick picks the architecture itself."""
    names = sorted(set(names))
    if len(names) != 1:
        return None
    name = names[0]
    if "$" in name.replace("${appNewVersion}", "").replace("$appNewVersion", ""):
        return None
    # Installomator matches archiveName as a regex against the end of the URL.
    name = name.replace("${appNewVersion}", "[0-9.]+").replace("$appNewVersion", "[0-9.]+")
    return name + ("" if name.endswith("$") else "$")


def convert(label, text):
    git = GIT.search(text)
    if not git:
        return None, "not GitHub"
    types = {t.strip() for t in values(text, "type")}
    if not types or not types <= {"dmg", "zip"}:
        return None, "type " + ",".join(sorted(types)) if types else "no type"
    teams = set(values(text, "expectedTeamID"))
    if len(teams) != 1 or not re.fullmatch(r"[A-Z0-9]{10}", next(iter(teams))):
        return None, "no single Team ID"
    names = values(text, "appName") or [n + ".app" for n in values(text, "name")]
    names = [n if n.endswith(".app") else n + ".app" for n in names]
    if len(set(names)) != 1 or "$" in names[0]:
        return None, "no single app name"
    recipe = {"id": f"installomator/{label}", "app": names[0], "team": next(iter(teams)),
              "github": f"{git.group(1)}/{git.group(2)}"}
    pattern = asset_pattern(values(text, "archiveName"))
    if pattern:
        try:
            re.compile(pattern)
            recipe["asset"] = pattern
        except re.error:
            pass
    return recipe, None


def main():
    source = labels_from_dir(sys.argv[1]) if len(sys.argv) > 1 else labels_from_tarball()
    recipes, skipped, total = [], {}, 0
    for label, text in source:
        total += 1
        recipe, reason = convert(label, text)
        if recipe:
            recipes.append(recipe)
        else:
            skipped[reason] = skipped.get(reason, 0) + 1
    # One recipe per app and Team ID; aliases and duplicates keep the first label.
    seen, unique = set(), []
    for r in sorted(recipes, key=lambda r: r["id"]):
        key = (r["app"].lower(), r["team"])
        if key not in seen:
            seen.add(key)
            unique.append(r)
    OUT.write_text(json.dumps(unique, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    print(f"{total} labels, imported {len(unique)} into {OUT.relative_to(ROOT)}")
    for reason, n in sorted(skipped.items(), key=lambda x: -x[1])[:6]:
        print(f"  skipped {n}: {reason}")


if __name__ == "__main__":
    main()
