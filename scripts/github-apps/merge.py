#!/usr/bin/env python3
"""Adds inspect.py's findings to state.json and writes recipes/github-apps.json.

    python3 scripts/github-apps/merge.py INSPECTED.json

Runs in the trusted half of the workflow: INSPECTED.json is data from packages anyone can
publish, so every field is checked again here. An app becomes a recipe only if
  - no other source covers it: no feed of its own, no Homebrew cask, no hand-written recipe;
  - its release tag is the version inside the app, or every check would report a false update;
  - no other repository ships the same bundle ID. A bundle ID stays with the repository that
    had it first, so a copycat cannot take over an app's users;
  - it is signed with a Team ID, or has at least 20 stars. (Uptick also refuses an update
    whose Team ID differs from the installed copy's.)
"""
import json
import re
import sys
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
STATE = HERE / "state.json"
OUT = ROOT / "recipes" / "github-apps.json"
CASKS = "https://formulae.brew.sh/api/cask.json"
SLUG = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
BUNDLE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9_-]+)+")
# Template IDs many unrelated apps ship with.
PLACEHOLDER = re.compile(r"^com\.apple\.|^(com|org|io)\.(example|yourcompany|yourname|mycompany|company|test)\.|^com\.github\.electron$|^com\.electron\.app$", re.I)
TEXT = {"repo": SLUG, "status": re.compile(r"[A-Za-z: ]{1,60}"), "tag": re.compile(r"[^\s\"'<>]{1,100}"),
        "checked": re.compile(r"\d{4}-\d\d-\d\d"), "id": re.compile(r"[^\x00-\x1f]{0,200}"),
        "app": re.compile(r"[^\x00-\x1f/]{0,120}"), "version": re.compile(r"[^\x00-\x1f]{0,60}"), "team": re.compile(r"([A-Z0-9]{10})?")}


def clean(r):
    """The known fields of one finding, or None if any is not what it should be."""
    if not isinstance(r, dict) or not isinstance(r.get("stars"), int):
        return None
    out = {"stars": r["stars"]}
    for key, pattern in TEXT.items():
        if key not in r:
            continue
        if not isinstance(r[key], str) or not pattern.fullmatch(r[key]):
            return None
        out[key] = r[key]
    out.update({k: True for k in ("feed", "prerelease") if r.get(k) is True})
    return out if all(k in out for k in ("repo", "status", "tag", "checked")) else None


def tokens(version):
    """Version parts without trailing zeros, so 2.0 equals 2.0.0."""
    parts = [int(p) if p.isdigit() else p.lower() for p in re.findall(r"\d+|[A-Za-z]+", version)]
    while parts and parts[-1] == 0:
        parts.pop()
    return parts


def same_version(tag, version):
    # Uptick reads a tag from its first digit on (GitHubRelease.version).
    return bool(tokens(version)) and tokens(re.sub(r"^\D+", "", tag)) == tokens(version)


def why_not(r, cask_ids, cask_repos, written):
    if r["status"] != "ok":
        return r["status"]
    if not BUNDLE_ID.fullmatch(r.get("id", "")) or PLACEHOLDER.search(r["id"]):
        return "unusable bundle ID"
    if r.get("feed"):
        return "has its own feed"
    if r["id"] in written:
        return "hand-written recipe"
    if r["repo"].lower() in cask_repos or r["id"] in cask_ids:
        return "in Homebrew"
    if not same_version(r["tag"], r.get("version", "")):
        return "tag is not the app's version"
    if not r.get("team") and r["stars"] < 20:
        return "unsigned and little known"
    return None


def main():
    state = json.loads(STATE.read_text(encoding="utf-8")) if STATE.exists() else {}
    before = {r["id"]: r["github"] for r in json.loads(OUT.read_text(encoding="utf-8"))} if OUT.exists() else {}
    bad = 0
    for r in json.loads(Path(sys.argv[1]).read_text(encoding="utf-8")):
        r = clean(r)
        if not r:
            bad += 1
            continue
        old = state.get(r["repo"])
        # One failed download does not undo a good result.
        if old and old["status"] == "ok" and r["status"] in ("download failed", "cannot open") or \
                old and old["status"] == "ok" and r["status"].startswith("error"):
            continue
        state[r["repo"]] = {k: v for k, v in r.items() if k != "repo"}

    request = urllib.request.Request(CASKS, headers={"User-Agent": "Uptick"})
    casks = [c for c in json.load(urllib.request.urlopen(request, timeout=120)) if not c.get("disabled")]
    cask_text = "\n".join(json.dumps(c.get("artifacts", [])) for c in casks)
    cask_ids = set(re.findall(r"[A-Za-z0-9][A-Za-z0-9-]*(?:\.[A-Za-z0-9_-]+)+", cask_text))
    cask_ids |= {re.sub(r"\.(plist|savedState|binarycookies)$", "", i) for i in cask_ids}
    cask_repos = {"/".join(m).lower() for c in casks
                  for m in re.findall(r"github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)", c.get("url") or "")}
    written = {p.stem for p in (ROOT / "recipes").glob("*.yml")}

    reasons, by_id = {}, {}
    for repo, r in sorted(state.items()):
        why = why_not({**r, "repo": repo}, cask_ids, cask_repos, written)
        if why:
            reasons[why] = reasons.get(why, 0) + 1
        else:
            by_id.setdefault(r["id"], []).append(repo)
    recipes = []
    for app_id, repos in sorted(by_id.items()):
        # A bundle ID shipped by several repositories stays where it was, or is left out.
        repo = repos[0] if len(repos) == 1 and before.get(app_id, repos[0]) == repos[0] else before.get(app_id)
        if repo not in repos:
            reasons["bundle ID claimed by another repository"] = reasons.get("bundle ID claimed by another repository", 0) + len(repos)
            continue
        r = state[repo]
        recipe = {"id": app_id, "name": r["app"].removesuffix(".app"), "github": repo}
        # Uptick skips the recipe when the installed copy is signed by another team.
        if r.get("team"):
            recipe["team"] = r["team"]
        if r.get("prerelease"):
            recipe["prerelease"] = True
        recipes.append(recipe)

    STATE.write_text(json.dumps(dict(sorted(state.items())), ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    OUT.write_text(json.dumps(recipes, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    print(f"{len(state)} repositories known, {len(recipes)} recipes in {OUT.relative_to(ROOT)}" + (f", {bad} bad rows" if bad else ""))
    for why, n in sorted(reasons.items(), key=lambda x: -x[1]):
        print(f"  skipped {n}: {why}")


if __name__ == "__main__":
    main()
