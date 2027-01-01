#!/usr/bin/env python3
"""Checks that the vendor downloads behind recipes/*.yml still hold the app they are for.

    python3 scripts/check-downloads.py [BUNDLE_ID...]

A vendor can swap the full app for an online installer, or rename the file, without notice
(Quark did both). For each recipe with `page` or `link` this finds the download as Uptick
does, opens it and reads Info.plist; nothing in it is run. Needs macOS.

Exits 1 when a recipe needs fixing. A vendor that cannot be reached is only a warning: some
block servers abroad.
"""
import importlib.util
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import unquote, urljoin, urlparse

SCRIPTS = Path(__file__).resolve().parent


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


recipes = load("build_recipes", SCRIPTS / "build-recipes.py")
packages = load("github_inspect", SCRIPTS / "github-apps/inspect.py")


class Broken(Exception):
    """The recipe no longer fits what the vendor publishes."""


class Unreachable(Exception):
    pass


def curl(url, *args):
    done = subprocess.run(["curl", "-sfL", "--proto", "=https", "--retry", "2", "--connect-timeout", "20", "-A", "Uptick",
                           *args, url], capture_output=True)
    if done.returncode:
        raise Unreachable(f"curl error {done.returncode} for {urlparse(url).netloc}")
    return done.stdout.decode("utf-8", "replace")


def version_key(text):
    return [int(n) for n in re.findall(r"\d+", text)]


def find_download(r):
    if "link" in r:
        # Headers only: the address after redirects names the file.
        final = curl(r["link"], "-m", "60", "-I", "-o", "/dev/null", "-w", "%{url_effective}")
        if not re.search(r["match"], unquote(urlparse(final).path.rsplit("/", 1)[-1])):
            raise Broken(f"match does not fit the file name any more: {final}")
        return final
    headers = [h.strip().replace("{arch}", "arm64") for h in r.get("headers", "").split(",") if h.strip()]
    text = curl(r["page"], "-m", "60", *[a for h in headers for a in ("-H", h)])
    found = list(re.finditer(r["match"], text))
    if not found:
        raise Broken("match finds nothing on the page any more")
    if r.get("follow") == "electron":
        folder = found[0][1].rstrip("/") + "/"
        manifest = curl(folder + "latest-mac.yml", "-m", "60")
        files = re.findall(r"^\s*(?:- )?(?:url|path):\s*['\"]?(.+?)['\"]?\s*$", manifest, re.M)
        files = [f for f in files if f.lower().endswith((".zip", ".dmg"))]
        if not files:
            raise Broken("latest-mac.yml lists no zip or dmg")
        return urljoin(folder, min(files, key=packages.rank).replace(" ", "%20"))
    newest = max(found, key=lambda m: version_key(m[1]))
    link = re.search(r"[^\"'\s<>]*$", text[:newest.start()])[0] + newest[0] + re.match(r"[^\"'\s<>]*", text[newest.end():])[0]
    return urljoin(r["page"], link)


def look_inside(url, r):
    work = Path(tempfile.mkdtemp(prefix="uptick-check-"))
    out = work / "out"
    out.mkdir()
    suffix = Path(urlparse(url).path).suffix.lower()
    try:
        if suffix not in (".zip", ".dmg"):
            raise Broken(f"not a zip or dmg: {url}")
        file = work / ("package" + suffix)
        curl(url, "-m", "900", "-o", str(file))
        if suffix == ".zip":
            command = ["ditto", "-x", "-k", str(file), str(out)]
        else:
            command = ["hdiutil", "attach", "-quiet", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", str(out), str(file)]
        if subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, timeout=300).returncode:
            raise Broken(f"cannot open {url}")
        apps = packages.find_app(out)
        if not apps:
            raise Broken(f"no app in {url}")
        found = {}
        for app in apps:
            with open(app / "Contents/Info.plist", "rb") as f:
                found[app.name] = str(plistlib.load(f).get("CFBundleIdentifier", ""))
        if r["id"] in found.values():
            return "holds the app"
        if r.get("installer") in found:
            return f"holds the installer {r['installer']}, as declared"
        raise Broken("holds " + ", ".join(f"{name} ({id})" for name, id in found.items()) + f", not {r['id']}: {url}")
    finally:
        if suffix == ".dmg" and os.path.ismount(out):
            subprocess.run(["hdiutil", "detach", "-quiet", "-force", str(out)], capture_output=True)
        # Never delete through a disk image that is still mounted.
        if not os.path.ismount(out):
            shutil.rmtree(work, ignore_errors=True)


def check(r):
    try:
        return "ok", look_inside(find_download(r), r)
    except Broken as e:
        return "error", str(e)
    except Unreachable as e:
        return "warning", str(e)
    except Exception as e:  # one odd package must not hide the others
        return "error", f"{type(e).__name__}: {e}"


def main():
    wanted = sys.argv[1:]
    todo = [recipes.parse(p) for p in sorted(recipes.RECIPES.glob("*.yml"))]
    todo = [r for r in todo if ("page" in r or "link" in r) and (not wanted or r["id"] in wanted)]
    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(check, todo))
    for r, (level, message) in zip(todo, results):
        line = f"{r.get('name', r['id'])} ({r['id']}): {message}"
        # GitHub shows ::error:: and ::warning:: lines on the run's page.
        print(line if level == "ok" or "GITHUB_ACTIONS" not in os.environ else f"::{level}::{line}")
    print(", ".join(f"{sum(l == level for l, _ in results)} {level}" for level in ("ok", "warning", "error")))
    sys.exit(any(level == "error" for level, _ in results))


if __name__ == "__main__":
    main()
