#!/usr/bin/env python3
"""Checks recipes/*.yml and writes recipes/index.json, the file Uptick downloads.

    python3 scripts/build-recipes.py          # validate and write the index
    python3 scripts/build-recipes.py --check  # validate; fail if the index is out of date (CI)

A recipe is flat `key: value` lines (no nesting, no lists):
    id      the app's CFBundleIdentifier; must equal the file name
    name    optional, for people reading the file
    github  owner/repo: the latest release is the update
    sparkle an appcast URL, for apps that set their feed at run time
    page    the vendor's download page, for apps published nowhere else
    match   with page: regular expression for the download link; its first group is the version
    asset   optional regular expression the download's file name must match
Exactly one of github, sparkle and page.

recipes/installomator-resolved.json (written daily by the Installomator workflow) is appended
too: each entry carries a version and download already resolved, so Uptick runs no shell.
recipes/github-apps.json (written weekly by the GitHub apps workflow) holds recipes like the
.yml ones, generated from each app's latest release; a .yml recipe for the same app wins.
recipes/installomator.json (written by import-installomator.py) is appended as is: those
entries match apps by file name and Team ID ("app", "team") instead of bundle identifier.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RECIPES = ROOT / "recipes"
INDEX = RECIPES / "index.json"
IMPORTED = RECIPES / "installomator.json"
RESOLVED = RECIPES / "installomator-resolved.json"
GITHUB_APPS = RECIPES / "github-apps.json"
KEYS = ["id", "name", "github", "sparkle", "page", "match", "asset"]


def parse(path):
    fields = {}
    for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if ":" not in line or line[0].isspace():
            raise ValueError(f"line {n}: expected 'key: value'")
        key, value = line.split(":", 1)
        key, value = key.strip(), value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
            value = value[1:-1]
        if key not in KEYS:
            raise ValueError(f"line {n}: unknown key '{key}'")
        fields[key] = value
    return fields


def validate(path, r):
    if r.get("id") != path.stem:
        raise ValueError(f"id must equal the file name ({path.stem})")
    if sum(k in r for k in ("github", "sparkle", "page")) != 1:
        raise ValueError("needs exactly one of github, sparkle and page")
    if ("page" in r) != ("match" in r):
        raise ValueError("page and match go together")
    if "page" in r and not r["page"].startswith("https://"):
        raise ValueError("page must be an https URL")
    if "match" in r and re.compile(r["match"]).groups < 1:
        raise ValueError("match needs a group around the version")
    if "github" in r and not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", r["github"]):
        raise ValueError("github must be owner/repo")
    if "sparkle" in r and not r["sparkle"].startswith("https://"):
        raise ValueError("sparkle must be an https URL")
    if "asset" in r:
        re.compile(r["asset"])


def main():
    recipes, errors = [], []
    for path in sorted(RECIPES.glob("*.yml")):
        try:
            r = parse(path)
            validate(path, r)
            recipes.append({k: r[k] for k in KEYS if k in r})
        except (ValueError, re.error) as e:
            errors.append(f"{path.name}: {e}")
    ids = {r["id"] for r in recipes}
    if GITHUB_APPS.exists():
        for r in json.loads(GITHUB_APPS.read_text(encoding="utf-8")):
            if not (r.get("id") and re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", r.get("github", ""))):
                errors.append(f"github-apps.json: incomplete entry {r.get('id')}")
            elif r["id"] not in ids:
                recipes.append(r)
    if IMPORTED.exists():
        for r in json.loads(IMPORTED.read_text(encoding="utf-8")):
            if not (r.get("id") and r.get("app") and re.fullmatch(r"[A-Z0-9]{10}", r.get("team", "")) and r.get("github")):
                errors.append(f"installomator.json: incomplete entry {r.get('id')}")
            elif r["id"] not in ids:
                recipes.append(r)
    if RESOLVED.exists():
        for r in json.loads(RESOLVED.read_text(encoding="utf-8")):
            ok = (r.get("id", "").startswith("installomator/") and r.get("app") and r.get("version")
                  and re.fullmatch(r"[A-Z0-9]{10}", r.get("team", "")) and r.get("url", "").startswith("https://"))
            if not ok:
                errors.append(f"installomator-resolved.json: incomplete entry {r.get('id')}")
            elif r["id"] not in ids:
                recipes.append(r)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        sys.exit(1)
    text = json.dumps(recipes, ensure_ascii=False, indent=1) + "\n"
    if "--check" in sys.argv:
        if not INDEX.exists() or INDEX.read_text(encoding="utf-8") != text:
            print("recipes/index.json is out of date: run python3 scripts/build-recipes.py", file=sys.stderr)
            sys.exit(1)
        print(f"recipes ok: {len(recipes)}")
        return
    INDEX.write_text(text, encoding="utf-8")
    print(f"wrote {INDEX.relative_to(ROOT)}: {len(recipes)} recipes")


if __name__ == "__main__":
    main()
