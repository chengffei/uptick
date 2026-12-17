#!/usr/bin/env python3
"""Finds Mac apps on GitHub and reads what their latest release contains.

    python3 scripts/github-apps/inspect.py OUT.json [--limit N] [--minutes N]

Runs in GitHub Actions on macOS, with a read-only token. It downloads each app's latest
release, opens the archive and reads Info.plist and the signature; nothing in it is run.
merge.py then decides which apps become recipes. Repositories already in state.json are
looked at again only when due (see `due`), so the weekly run mostly sees new apps.

Candidates: the open-source-mac-os-apps list, GitHub topic searches, and seeds.txt.
"""
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import date, timedelta
from pathlib import Path

HERE = Path(__file__).resolve().parent
LIST = "https://raw.githubusercontent.com/serhii-londar/open-source-mac-os-apps/master/applications.json"
TOPICS = ["macos-app", "macos", "mac-app", "menubar", "menubar-app", "menu-bar", "macos-application", "osx"]
SLUG = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
MAX_BYTES = 400_000_000
TODAY = date.today()


def arg(name, default):
    return int(sys.argv[sys.argv.index(name) + 1]) if name in sys.argv else default


def api(path, body=None):
    req = urllib.request.Request("https://api.github.com/" + path, data=json.dumps(body).encode() if body else None)
    req.add_header("Authorization", "Bearer " + os.environ["GH_TOKEN"])
    req.add_header("User-Agent", "Uptick")
    for attempt in range(4):
        try:
            return json.load(urllib.request.urlopen(req, timeout=60))
        except OSError as e:
            if attempt == 3:
                raise
            print(f"retry {path[:60]}: {e}", file=sys.stderr)
            time.sleep(20 * (attempt + 1))


def candidates():
    found = {}

    def add(slug):
        slug = slug.strip("/").removesuffix(".git")
        if SLUG.fullmatch(slug):
            found.setdefault(slug.lower(), slug)

    for line in (HERE / "seeds.txt").read_text(encoding="utf-8").splitlines():
        if line.strip() and not line.startswith("#"):
            add(line.strip())
    for app in json.load(urllib.request.urlopen(LIST, timeout=60))["applications"]:
        url = urllib.parse.urlparse(app.get("repo_url", ""))
        if url.netloc.lower() in ("github.com", "www.github.com"):
            add("/".join(url.path.strip("/").split("/")[:2]))
    since = (TODAY - timedelta(days=365)).isoformat()
    for topic in TOPICS:
        q = urllib.parse.quote(f"topic:{topic} stars:>=100 pushed:>={since} archived:false")
        for page in range(1, 6):
            items = api(f"search/repositories?q={q}&sort=stars&per_page=100&page={page}")["items"]
            for r in items:
                add(r["full_name"])
            time.sleep(2.5)  # 30 searches a minute
            if len(items) < 100:
                break
    return list(found.values())


RELEASE = "tagName publishedAt releaseAssets(first:100){nodes{name size}}"


def cask_repos():
    """Repositories Homebrew downloads from: already covered, so not worth a download here."""
    req = urllib.request.Request("https://formulae.brew.sh/api/cask.json", headers={"User-Agent": "Uptick"})
    return {"/".join(m).lower() for c in json.load(urllib.request.urlopen(req, timeout=120)) if not c.get("disabled")
            for m in re.findall(r"github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)", c.get("url") or "")}


def releases(slugs):
    """Latest release of each repository; the newest pre-release when there is no full one."""
    for i in range(0, len(slugs), 40):
        chunk = slugs[i:i + 40]
        parts = []
        for j, s in enumerate(chunk):
            owner, name = s.split("/")
            parts.append(f"r{j}:repository(owner:{json.dumps(owner)},name:{json.dumps(name)}){{nameWithOwner stargazerCount "
                         f"isArchived isFork latestRelease{{{RELEASE}}} "
                         f"releases(first:1,orderBy:{{field:CREATED_AT,direction:DESC}}){{nodes{{isDraft {RELEASE}}}}}}}")
        data = api("graphql", {"query": "{" + " ".join(parts) + "}"}).get("data") or {}
        for repo in data.values():
            if repo:
                yield repo


# The next two mirror GitHubRelease.pickAsset in Recipes.swift: inspect the file Uptick will download.
OTHER = ["windows", "win32", "win64", "-win-", "_win_", "linux", "android", "portable", "source"]
ARM = ["arm64", "aarch64", "apple-silicon", "applesilicon", "m1"]
INTEL = ["x86_64", "x86-64", "amd64", "x64", "intel"]


def rank(name):
    low = name.lower()
    arm, intel = any(w in low for w in ARM), any(w in low for w in INTEL)
    arch = 0 if arm else (1 if not intel else 2)
    return arch * 100 + (0 if re.search(r"\d", name) else 10) + (0 if low.endswith(".zip") else 1)


def pick(assets):
    ok = [a for a in assets if a["name"].lower().endswith((".dmg", ".zip")) and not any(w in a["name"].lower() for w in OTHER)]
    return min(ok, key=lambda a: rank(a["name"])) if ok else None


def find_app(folder):
    """Shallowest .app, as PackageInspector.findApp does."""
    level = [folder]
    for _ in range(3):
        below = []
        for d in level:
            entries = sorted(d.iterdir())
            apps = [e for e in entries if e.suffix == ".app"]
            if apps:
                return apps
            below += [e for e in entries if e.is_dir() and not e.is_symlink()]
        level = below
    return []


def look_inside(repo, release, asset):
    work = Path(tempfile.mkdtemp(prefix="uptick-inspect-"))
    mount = None
    try:
        file = work / ("package" + Path(asset["name"]).suffix.lower())
        url = "https://github.com/{}/releases/download/{}/{}".format(
            repo, urllib.parse.quote(release["tagName"]), urllib.parse.quote(asset["name"]))
        subprocess.run(["curl", "-sfL", "--retry", "2", "-m", "300", "-o", str(file), url], check=True, timeout=700)
        out = work / "out"
        out.mkdir()
        if file.suffix == ".zip":
            subprocess.run(["ditto", "-x", "-k", str(file), str(out)], check=True, timeout=300, capture_output=True)
        else:
            mount = out
            subprocess.run(["hdiutil", "attach", "-quiet", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", str(out), str(file)],
                           check=True, timeout=180, stdin=subprocess.DEVNULL, capture_output=True)
        apps = find_app(out)
        if len(apps) != 1:
            return {"status": "no app" if not apps else "several apps"}
        app = apps[0]
        with open(app / "Contents/Info.plist", "rb") as f:
            info = plistlib.load(f)
        sign = subprocess.run(["codesign", "-dv", str(app)], capture_output=True, text=True, timeout=60).stderr
        team = re.search(r"^TeamIdentifier=([A-Z0-9]{10})$", sign, re.M)
        return {
            "status": "ok",
            "id": str(info.get("CFBundleIdentifier", "")),
            "app": app.name,
            "version": str(info.get("CFBundleShortVersionString", "")),
            "team": team[1] if team else "",
            # The app already names its update source, which Uptick reads by itself.
            "feed": str(info.get("SUFeedURL", "")).strip().startswith("http") or (app / "Contents/Resources/app-update.yml").exists(),
        }
    except subprocess.CalledProcessError as e:
        return {"status": "download failed" if e.cmd[0] == "curl" else "cannot open"}
    except Exception as e:  # one odd package must not stop the run
        return {"status": f"error: {type(e).__name__}"}
    finally:
        if mount:
            subprocess.run(["hdiutil", "detach", "-quiet", "-force", str(mount)], capture_output=True)
        shutil.rmtree(work, ignore_errors=True)


def due(old, tag):
    """New repositories always. Good ones every 60 days (the app may have gained a feed of its
    own); the rest when they publish a new release, at most once a month."""
    if not old:
        return True
    age = (TODAY - date.fromisoformat(old["checked"])).days
    return age >= 60 if old["status"] == "ok" else (old.get("tag") != tag and age >= 28) or age >= 120


def main():
    out, limit, minutes = Path(sys.argv[1]), arg("--limit", 5000), arg("--minutes", 300)
    stop = time.monotonic() + minutes * 60
    state = json.loads((HERE / "state.json").read_text(encoding="utf-8")) if (HERE / "state.json").exists() else {}
    covered = cask_repos()
    slugs = [s for s in candidates() if s.lower() not in covered]
    print(f"{len(slugs)} candidate repositories", flush=True)
    jobs = []
    year_ago = (TODAY - timedelta(days=365)).isoformat()
    for r in releases(slugs):
        pre = not r["latestRelease"]
        release = r["latestRelease"] or next((n for n in r["releases"]["nodes"] if not n["isDraft"]), None)
        # A fork keeps the original's bundle ID, and would hijack the original's users.
        if not release or r["isArchived"] or r["isFork"] or (release["publishedAt"] or "") < year_ago:
            continue
        asset = pick(release["releaseAssets"]["nodes"])
        if asset and asset["size"] <= MAX_BYTES and due(state.get(r["nameWithOwner"]), release["tagName"]):
            jobs.append((r, release, asset, pre))
    jobs.sort(key=lambda j: -j[0]["stargazerCount"])
    print(f"{len(jobs)} to inspect", flush=True)

    def work(job):
        r, release, asset, pre = job
        if time.monotonic() > stop:
            return None
        found = look_inside(r["nameWithOwner"], release, asset)
        found.update(repo=r["nameWithOwner"], stars=r["stargazerCount"], tag=release["tagName"], checked=TODAY.isoformat())
        if pre:
            found["prerelease"] = True
        return found

    results = []
    with ThreadPoolExecutor(6) as pool:
        for n, res in enumerate(pool.map(work, jobs[:limit]), 1):
            if res:
                results.append(res)
            if n % 50 == 0:
                print(f"{n}/{min(len(jobs), limit)}", flush=True)
                out.write_text(json.dumps(results, ensure_ascii=False, indent=1), encoding="utf-8")
    out.write_text(json.dumps(results, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"inspected {len(results)}")


if __name__ == "__main__":
    main()
