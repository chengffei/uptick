#!/usr/bin/env python3
"""Builds the "how to update X on a Mac" pages: docs/apps/<cask>/ and docs/<lang>/apps/<cask>/,
plus the list at docs/apps/ and docs/<lang>/apps/.

These pages are for search engines, like the "alternative to X" pages (see alternatives.py). They are
listed in docs/sitemap.xml and in one line of docs/llms.txt; the home page does not link to them.

    scripts/site/apps/data.json        the apps: name, version, site and so on, with the date they were read
    scripts/site/apps/page.html        layout of one app's page
    scripts/site/apps/index.html       layout of the list
    scripts/site/apps/i18n/<lang>.json the other six languages, keyed by the English text

Every fact on a page comes from Homebrew's public cask catalog (formulae.brew.sh), read on the date in
data.json. The apps are the most installed casks of the last 365 days that install an app.

    python3 scripts/site/apps.py            build the pages from data.json
    python3 scripts/site/apps.py --refresh  read the catalog again, rewrite data.json, then build
    python3 scripts/site/apps.py --indexnow tell IndexNow (Bing and others) that the pages changed; builds nothing

build.py calls build() at the end. The pages carry no Uptick version, so a release changes nothing here;
only --refresh does. .github/workflows/app-pages.yml runs --refresh every Wednesday, commits the result
and, once the site is live, runs --indexnow. A missing translation stops the build; nothing falls back to English.
"""
import datetime
import html
import json
import re
import sys
import urllib.request
from pathlib import Path
from urllib.parse import urlparse

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).parent))
from alternatives import LANGS, local_date  # same languages, folders and date wording

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).parent / "apps"
DOCS = ROOT / "docs"
SITE = "https://chengffei.github.io/uptick/"
GITHUB = "https://github.com/chengffei/uptick"
APP = "Uptick"
COUNT = 100
CASKS = "https://formulae.brew.sh/api/cask.json"
INSTALLS = "https://formulae.brew.sh/api/analytics/cask-install/365d.json"
# Steam.app is a launcher whose version never changes; the cask version says nothing about the client.
SKIP = {"steam"}
INDEXNOW_KEY = "8a9eb2dd8a485d8cdcbfc43f4ec9dafc"

# [English, Chinese]. {x} is the app, {v} its version, {date} the day the catalog was read.
T = {
    "meta_title": ["How to Update {x} on Mac (Latest Version {v})", "Mac 上怎么更新 {x}（最新版本 {v}）"],
    "description": ["The latest {x} for Mac is {v}, checked on {date}. Three ways to update it: in the app, with Homebrew, or with Uptick, a free open-source app updater.",
                    "{x} 的 Mac 最新版本是 {v}（{date}核对）。三种更新办法：在 app 里更新、用 Homebrew，或者用免费开源的 Uptick。"],
    "eyebrow": ["Mac app updates", "Mac 应用更新"],
    "title": ["How to update {x} on a Mac", "在 Mac 上更新 {x}"],
    "lead": ["The latest version of {x} for Mac is {v}, checked on {date}. Below: how to see which version you have, and three ways to get the new one.",
             "{x} 的 Mac 最新版本是 {v}，{date}核对。下面是查看当前版本的办法，和三种更新办法。"],
    "download": ["Download Uptick", "下载 Uptick"],
    "all_apps": ["Other apps", "其他 app"],
    "home": ["Uptick home page", "Uptick 主页"],
    "facts": ["{x} at a glance", "{x} 概览"],
    "f_version": ["Latest version", "最新版本"],
    "f_checked": ["Checked on", "核对日期"],
    "f_site": ["Publisher’s site", "官方网站"],
    "f_format": ["Download format", "安装包格式"],
    "f_self": ["Updates itself", "自带更新"],
    "f_macos": ["Requires", "系统要求"],
    "f_cask": ["Homebrew cask", "Homebrew cask"],
    "dmg": ["Disk image (.dmg)", "磁盘映像（.dmg）"],
    "pkg": ["Installer package (.pkg)", "安装器包（.pkg）"],
    "zip": ["Zip archive (.zip)", "压缩包（.zip）"],
    "self_yes": ["Yes, according to Homebrew’s catalog", "是，依据 Homebrew 清单"],
    "self_no": ["Not marked as self-updating in Homebrew’s catalog", "Homebrew 清单里没有标为自带更新"],
    "macos": ["macOS {n} or later", "macOS {n} 或更高版本"],
    "source": ["Version, download format and requirements are read from <a href=\"{url}\" rel=\"nofollow\">Homebrew’s public cask catalog</a>.",
               "版本、安装包格式和系统要求取自 <a href=\"{url}\" rel=\"nofollow\">Homebrew 公开的 cask 清单</a>。"],
    "which": ["See which version you have", "查看当前版本"],
    "which_p": ["Open {x}, click the app’s name in the menu bar next to the Apple menu, and choose About. The window that opens shows the version. Or select the app in the Applications folder and press ⌘I.",
                "打开 {x}，点菜单栏里苹果菜单旁边的 app 名称，选「关于」，弹出的窗口里有版本号。也可以在「应用程序」文件夹里选中它，按 ⌘I。"],
    "ways": ["Three ways to update {x}", "更新 {x} 的三种办法"],
    "w1": ["In the app", "在 app 里更新"],
    "w1_yes": ["{x} can update itself. Open it and look for Check for Updates in the app’s menu, or wait for its own prompt.",
               "{x} 能自己更新。打开它，在 app 菜单里找「检查更新」，或者等它自己提示。"],
    "w1_no": ["Homebrew’s catalog does not mark {x} as self-updating. If the app’s menu has no Check for Updates command, download the new version from {site} and replace the copy in your Applications folder.",
              "Homebrew 清单里没有把 {x} 标为自带更新。如果 app 菜单里没有「检查更新」，就从 {site} 下载新版，替换「应用程序」文件夹里的那一份。"],
    "w2": ["With Homebrew", "用 Homebrew"],
    "w2_p": ["If you installed {x} with Homebrew, run this in Terminal:", "如果 {x} 是用 Homebrew 装的，在终端里运行："],
    "w2_greedy": ["Homebrew skips apps that update themselves unless you add --greedy.", "对自带更新的 app，Homebrew 默认跳过，要加 --greedy。"],
    "w3": ["With Uptick", "用 Uptick"],
    "w3_app": ["Uptick lists every app on your Mac that has a newer version, {x} included. Press Update: Uptick downloads the new version, checks that it is the same app, signed by the same developer with a valid signature, moves the old copy to the Trash and puts the new one in its place.",
               "Uptick 列出 Mac 上所有有新版本的 app，包括 {x}。按「更新」：Uptick 下载新版，核对它是同一个 app、由同一个开发者签名且签名有效，把旧版移到废纸篓，再放入新版。"],
    "w3_pkg": ["Uptick lists every app on your Mac that has a newer version, {x} included. {x} ships as an installer package, so Uptick saves the package to Downloads and opens it in Installer.",
               "Uptick 列出 Mac 上所有有新版本的 app，包括 {x}。{x} 用安装器包发布，所以 Uptick 把包存到「下载」并用「安装器」打开。"],
    "w3_free": ["Uptick is free and open source, with no account and no telemetry.", "Uptick 免费开源，不用账号，不收集数据。"],
    "faq": ["Questions", "常见问题"],
    "q1": ["What is the latest version of {x} for Mac?", "{x} 的 Mac 最新版本是多少？"],
    "a1": ["{v}, as of {date}. This page is built from Homebrew’s public catalog; the publisher’s site at {site} has anything newer.",
           "{date}核对时是 {v}。本页由 Homebrew 公开清单生成，之后的版本以官方网站 {site} 为准。"],
    "q2": ["Is Uptick made by the publisher of {x}?", "Uptick 是 {x} 的官方工具吗？"],
    "a2": ["No. Uptick is an independent, free and open-source app updater for Mac. It is not affiliated with {x} or its publisher.",
           "不是。Uptick 是独立的免费开源 Mac 应用更新工具，与 {x} 及其发行方没有关联。"],
    "q3": ["Do I need Homebrew to update {x} with Uptick?", "用 Uptick 更新 {x} 需要装 Homebrew 吗？"],
    "a3": ["No. Uptick reads the app’s own update feed when it has one and Homebrew’s public catalog over the internet otherwise. Homebrew does not have to be installed.",
           "不需要。app 有自己的更新源时 Uptick 读它的更新源，没有时联网读 Homebrew 的公开清单，本机不用安装 Homebrew。"],
    "cta": ["Update every app at once", "一次更新所有 app"],
    "cta_lead": ["Uptick checks all the apps on your Mac in one pass. The home page has screenshots, install steps and the full feature list.",
                 "Uptick 一次检查 Mac 上的所有 app。主页有截图、安装步骤和完整功能。"],
    "trademark": ["{x} is a trademark of its owner. Uptick is an independent project and is not affiliated with it.",
                  "{x} 是其所有者的商标。Uptick 是独立项目，与其没有关联。"],
    "footer": ["Uptick is open source under the GPL-3.0", "Uptick 以 GPL-3.0 协议开源"],
    "made": ["Made by", "作者"],
    "i_meta_title": ["How to Update Mac Apps: {n} Popular Apps and Their Latest Versions", "Mac 应用怎么更新：{n} 个常用 app 与最新版本"],
    "i_description": ["Latest versions of {n} popular Mac apps, checked on {date}, with steps to update each one in the app, with Homebrew, or with Uptick.",
                      "{n} 个常用 Mac app 的最新版本（{date}核对），以及每个 app 在 app 内、用 Homebrew、用 Uptick 更新的步骤。"],
    "i_title": ["How to update Mac apps", "Mac 应用怎么更新"],
    "i_lead": ["Latest versions of {n} popular Mac apps, checked on {date}. Pick an app for the steps to update it.",
               "{n} 个常用 Mac app 的最新版本，{date}核对。点一个 app 看更新步骤。"],
    "i_note": ["These are the {n} apps installed most often through Homebrew in the past year. Uptick is not limited to them: it checks every app on your Mac against the App Store, the app’s own update feed, GitHub releases and Homebrew’s catalog.",
               "这是过去一年通过 Homebrew 安装次数最多的 {n} 个 app。Uptick 不限于这些：它会对照 App Store、app 自己的更新源、GitHub 发布和 Homebrew 清单，检查 Mac 上的每一个 app。"],
    "i_trademark": ["The app names on this page belong to their owners. Uptick is an independent project and is not affiliated with them.",
                    "本页提到的 app 名称归各自所有者所有。Uptick 是独立项目，与它们没有关联。"],
    "crumb": ["Mac app updates", "Mac 应用更新"],
}
# Keys whose text holds markup or goes into JSON-LD unescaped are handled where they are used.


def fetch(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "uptick-site-build"}), timeout=120) as r:
        return json.load(r)


def refresh():
    """The COUNT most installed casks that install an app, with the facts the pages show."""
    casks = {c["token"]: c for c in fetch(CASKS)}
    apps = []
    for item in fetch(INSTALLS)["items"]:
        c = casks.get(item["cask"])
        if not c or c["token"] in SKIP or c.get("deprecated") or c.get("disabled") or not c.get("homepage") or not c.get("name"):
            continue
        kinds = {key for artifact in c["artifacts"] for key in artifact}
        if "app" not in kinds:  # command-line tools, fonts and drivers are not apps
            continue
        version = c["version"].split(",")[0]
        if version in ("latest", "") or not re.match(r"^[0-9][0-9A-Za-z.\-_+]*$", version):
            continue
        path = urlparse(c["url"]).path.lower()
        fmt = next((f for f in ("dmg", "pkg", "zip") if path.endswith("." + f)), "")
        macos = (c.get("depends_on") or {}).get("macos") or {}
        need = macos.get(">=", [""])[0] if isinstance(macos, dict) else ""
        apps.append(dict(token=c["token"], name=c["name"][0], version=version, homepage=c["homepage"], format=fmt,
                         self_updates=bool(c.get("auto_updates")), macos=need if re.match(r"^[0-9.]+$", need or "") else ""))
        if len(apps) == COUNT:
            break
    assert len(apps) == COUNT, len(apps)
    data = dict(checked=datetime.date.today().isoformat(), source="https://formulae.brew.sh/cask/", apps=apps)
    (HERE / "data.json").write_text(json.dumps(data, ensure_ascii=False, indent=1) + "\n")
    print(f"data.json: {len(apps)} apps, checked {data['checked']}")


class Site:
    def __init__(self):
        self.data = json.loads((HERE / "data.json").read_text())
        self.page = (HERE / "page.html").read_text()
        self.index = (HERE / "index.html").read_text()
        self.extra_css = (HERE / "apps.css").read_text()
        self.homes = {lang: (DOCS / p["dir"] / "index.html").read_text() for lang, p in LANGS.items()}
        self.tables = {}
        for lang in LANGS:
            if lang in ("en", "zh"):
                continue
            table = json.loads((HERE / "i18n" / f"{lang}.json").read_text())
            missing = [pair[0] for pair in T.values() if pair[0] not in table]
            assert not missing, f"{lang}: {len(missing)} untranslated, first: {missing[0][:80]!r}"
            self.tables[lang] = table

    def t(self, key, lang, **values):
        pair = T[key]
        text = pair[0] if lang == "en" else pair[1] if lang == "zh" else self.tables[lang][pair[0]]
        for name, value in values.items():
            text = text.replace("{" + name + "}", str(value))
        return text

    def url(self, lang, token=""):
        return f"{SITE}{LANGS[lang]['dir']}apps/" + (f"{token}/" if token else "")

    def css(self, lang):
        """The home page's own CSS plus what these pages add, one file per language folder."""
        return "\n".join(re.findall(r"<style>(.*?)</style>", self.homes[lang], re.S)) + "\n" + self.extra_css

    def menu(self, lang, token):
        summary = re.search(r'<summary class="lang-toggle".*?</summary>', self.homes[lang], re.S).group(0)
        links = []
        for other, p in LANGS.items():
            mark = ' aria-current="page"' if other == lang else ""
            links.append(f'<a href="{self.url(other, token)}" hreflang="{p["html"]}" lang="{p["html"]}"{mark}>{p["name"]}</a>')
        return f'<details class="langs">{summary}<div class="langs-menu">' + "".join(links) + "</div></details>"

    def head(self, lang, token, title, description, base, blocks):
        esc = lambda s: html.escape(s, quote=True)
        og = re.search(r'<meta property="og:image" content="([^"]+)"', self.homes[lang]).group(1)
        url = self.url(lang, token)
        ld = lambda d: '<script type="application/ld+json">' + json.dumps(d, ensure_ascii=False, separators=(",", ":")) + "</script>"
        return "\n".join([
            f"<title>{esc(title)}</title>",
            f'<meta name="description" content="{esc(description)}">',
            f'<link rel="canonical" href="{url}">',
            *[f'<link rel="alternate" hreflang="{p["html"]}" href="{self.url(l, token)}">' for l, p in LANGS.items()],
            f'<link rel="alternate" hreflang="x-default" href="{self.url("en", token)}">',
            '<meta property="og:type" content="article">',
            f'<meta property="og:site_name" content="{APP}">',
            f'<meta property="og:url" content="{url}">',
            f'<meta property="og:title" content="{esc(title)}">',
            f'<meta property="og:description" content="{esc(description)}">',
            f'<meta property="og:image" content="{og}">',
            f'<meta property="og:locale" content="{LANGS[lang]["og"]}">',
            '<meta name="twitter:card" content="summary_large_image">',
            f'<link rel="icon" type="image/png" sizes="64x64" href="{base}images/favicon.png">',
            f'<link rel="apple-touch-icon" href="{base}images/apple-touch-icon.png">',
            f'<link rel="stylesheet" href="{base}{LANGS[lang]["dir"]}apps/apps.css">',
            *[ld(block) for block in blocks],
        ])

    def common(self, lang, base):
        home = base + LANGS[lang]["dir"]
        download = re.search(r'<a class="btn btn-primary" href="([^"]+)"', self.homes[lang]).group(1)
        return {
            "HTML_LANG": LANGS[lang]["html"], "BASE": base, "HOME": home, "GITHUB": GITHUB, "APP": APP,
            "DOWNLOAD": download if download.startswith("http") else home + download,
            "LIST": home + "apps/",
            **{"UI_" + key.upper(): html.escape(self.t(key, lang), quote=False)
               for key in ("eyebrow", "download", "all_apps", "home", "f_version", "f_checked", "f_site", "f_format", "f_self",
                           "f_macos", "f_cask", "which", "w1", "w2", "w3", "w3_free", "faq", "cta", "cta_lead", "footer", "made")},
        }

    def render(self, lang, app):
        esc = lambda s: html.escape(str(s), quote=False)
        x, v, token = app["name"], app["version"], app["token"]
        date = local_date(self.data["checked"], lang)
        site = urlparse(app["homepage"]).netloc.removeprefix("www.")
        t = lambda key, **more: self.t(key, lang, x=x, v=v, date=date, site=site, **more)
        base = ("../" if LANGS[lang]["dir"] else "") + "../../"
        rows = [(t("f_version"), esc(v)), (t("f_checked"), f'<time datetime="{self.data["checked"]}">{esc(date)}</time>'),
                (t("f_site"), f'<a href="{html.escape(app["homepage"], quote=True)}" rel="nofollow">{esc(site)}</a>')]
        if app["format"]:
            rows.append((t("f_format"), esc(t(app["format"]))))
        rows.append((t("f_self"), esc(t("self_yes" if app["self_updates"] else "self_no"))))
        if app["macos"]:
            rows.append((t("f_macos"), esc(t("macos", n=app["macos"]))))
        rows.append((t("f_cask"), f"<code>{esc(token)}</code>"))
        command = f"brew upgrade --cask {'--greedy ' if app['self_updates'] else ''}{token}"
        faq = [(t("q1"), t("a1")), (t("q2"), t("a2")), (t("q3"), t("a3"))]
        w3 = t("w3_pkg" if app["format"] == "pkg" else "w3_app")
        steps = [(t("w1"), t("w1_yes" if app["self_updates"] else "w1_no")), (t("w2"), t("w2_p") + " " + command), (t("w3"), w3)]
        blocks = [
            {"@context": "https://schema.org", "@type": "HowTo", "inLanguage": LANGS[lang]["html"], "name": t("title"),
             "description": t("description"), "dateModified": self.data["checked"],
             "step": [{"@type": "HowToStep", "name": name, "text": text} for name, text in steps]},
            {"@context": "https://schema.org", "@type": "FAQPage", "inLanguage": LANGS[lang]["html"],
             "mainEntity": [{"@type": "Question", "name": q, "acceptedAnswer": {"@type": "Answer", "text": a}} for q, a in faq]},
            {"@context": "https://schema.org", "@type": "BreadcrumbList", "itemListElement": [
                {"@type": "ListItem", "position": 1, "name": APP, "item": SITE + LANGS[lang]["dir"]},
                {"@type": "ListItem", "position": 2, "name": t("crumb"), "item": self.url(lang)},
                {"@type": "ListItem", "position": 3, "name": x, "item": self.url(lang, token)}]},
        ]
        fields = {
            **self.common(lang, base),
            "HEAD": self.head(lang, token, t("meta_title"), t("description"), base, blocks),
            "LANG_MENU": self.menu(lang, token),
            "TITLE": esc(t("title")), "LEAD": esc(t("lead")), "FACTS": esc(t("facts")), "WAYS": esc(t("ways")),
            "ROWS": "".join(f"<tr><td>{esc(label)}</td><td>{value}</td></tr>" for label, value in rows),
            "SOURCE": self.t("source", lang, url=self.data["source"] + token),
            "WHICH_P": esc(t("which_p")),
            "W1_P": esc(steps[0][1]), "W2_P": esc(t("w2_p")), "COMMAND": esc(command),
            "W2_NOTE": f"<p>{esc(t('w2_greedy'))}</p>" if app["self_updates"] else "",
            "W3_P": esc(w3),
            "FAQ": "".join(f"<details><summary>{esc(q)}</summary><p>{esc(a)}</p></details>" for q, a in faq),
            "TRADEMARK": esc(t("trademark")),
        }
        return self.fill(self.page, fields)

    def render_index(self, lang):
        esc = lambda s: html.escape(str(s), quote=False)
        apps = sorted(self.data["apps"], key=lambda a: a["name"].lower())
        date = local_date(self.data["checked"], lang)
        t = lambda key: self.t(key, lang, n=len(apps), date=date)
        base = ("../" if LANGS[lang]["dir"] else "") + "../"
        blocks = [{"@context": "https://schema.org", "@type": "ItemList", "inLanguage": LANGS[lang]["html"], "name": t("i_title"),
                   "numberOfItems": len(apps),
                   "itemListElement": [{"@type": "ListItem", "position": i + 1, "name": a["name"], "url": self.url(lang, a["token"])}
                                       for i, a in enumerate(apps)]}]
        fields = {
            **self.common(lang, base),
            "HEAD": self.head(lang, "", t("i_meta_title"), t("i_description"), base, blocks),
            "LANG_MENU": self.menu(lang, ""),
            "TITLE": esc(t("i_title")), "LEAD": esc(t("i_lead")), "NOTE": esc(t("i_note")), "TRADEMARK": esc(t("i_trademark")),
            "ITEMS": "".join(f'<a class="card app-link" href="{a["token"]}/"><strong>{esc(a["name"])}</strong><span>{esc(a["version"])}</span></a>'
                             for a in apps),
        }
        return self.fill(self.index, fields)

    @staticmethod
    def fill(template, fields):
        out = template
        for key, value in fields.items():
            out = out.replace("{{" + key + "}}", value)
        left = re.search(r"\{\{[A-Z0-9_]+\}\}", out)
        assert not left, left.group(0)
        return out

    def sitemap_entries(self):
        out = []
        for token in [""] + [a["token"] for a in self.data["apps"]]:
            links = "".join(f'\n    <xhtml:link rel="alternate" hreflang="{p["html"]}" href="{self.url(l, token)}"/>' for l, p in LANGS.items())
            links += f'\n    <xhtml:link rel="alternate" hreflang="x-default" href="{self.url("en", token)}"/>'
            out += [f"\n  <url>\n    <loc>{self.url(l, token)}</loc>\n    <lastmod>{self.data['checked']}</lastmod>{links}\n  </url>" for l in LANGS]
        return "".join(out)

    def build(self):
        tokens = {a["token"] for a in self.data["apps"]}
        for lang, p in LANGS.items():
            folder = DOCS / p["dir"] / "apps"
            folder.mkdir(parents=True, exist_ok=True)
            for old in folder.iterdir():  # an app that left the list takes its page with it
                if old.is_dir() and old.name not in tokens:
                    (old / "index.html").unlink(missing_ok=True)
                    old.rmdir()
            (folder / "apps.css").write_text(self.css(lang))
            (folder / "index.html").write_text(self.render_index(lang))
            for app in self.data["apps"]:
                out = folder / app["token"] / "index.html"
                out.parent.mkdir(exist_ok=True)
                out.write_text(self.render(lang, app))
        print(f"apps: {len(tokens)} apps and the list, {len(LANGS)} languages")
        sitemap = DOCS / "sitemap.xml"
        text = re.sub(r"\n  <url>\n    <loc>[^<]*/apps/[^<]*</loc>.*?</url>", "", sitemap.read_text(), flags=re.S)
        sitemap.write_text(text.replace("\n</urlset>", self.sitemap_entries() + "\n</urlset>"))
        llms = DOCS / "llms.txt"
        line = f"- How to update popular Mac apps, with their latest versions: {self.url('en')}"
        text = re.sub(r"\n- How to update popular Mac apps[^\n]*", "", llms.read_text()).rstrip("\n")
        llms.write_text(text + "\n" + line + "\n")
        print(f"sitemap and llms.txt: {(len(tokens) + 1) * len(LANGS)} URLs")


def build():
    Site().build()


def indexnow():
    """Run this once GitHub Pages serves the new pages. The key is public: the site hosts it at KEY_URL."""
    site = Site()
    urls = [site.url(lang, token) for token in [""] + [a["token"] for a in site.data["apps"]] for lang in LANGS]
    body = json.dumps(dict(host="chengffei.github.io", key=INDEXNOW_KEY, keyLocation=f"https://chengffei.github.io/{INDEXNOW_KEY}.txt",
                           urlList=urls)).encode()
    request = urllib.request.Request("https://api.indexnow.org/indexnow", data=body,
                                     headers={"Content-Type": "application/json; charset=utf-8"})
    with urllib.request.urlopen(request, timeout=60) as r:  # anything but 2xx raises
        print(f"IndexNow: {len(urls)} URLs, HTTP {r.status}")


if __name__ == "__main__":
    if "--indexnow" in sys.argv:
        indexnow()
        sys.exit()
    if "--refresh" in sys.argv:
        refresh()
    build()
