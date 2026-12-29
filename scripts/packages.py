#!/usr/bin/env python3
"""Every package Marquee is built from: its version, the newest one, and known security problems.

    scripts/packages.py            # what's behind (exit code 1 if anything is)
    scripts/packages.py --update   # updates it, then says what's left to do by hand
    scripts/packages.py --security # only the known security problems (what GitHub runs weekly)

Run it before every release (see README, Development). Afterwards run the tests, and compare
Soundprint's results when its packages changed: different ones would mean analysing libraries again.

Needs Go, npm, Swift (on a Mac; skipped elsewhere) and the internet. Only the names and versions of
public packages are sent, to their registries and to osv.dev.
"""
import concurrent.futures as cf
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
UPDATE = "--update" in sys.argv[1:]
SECURITY = "--security" in sys.argv[1:]

# Packages kept below their newest version, and why. Check now and then whether the reason still holds.
HOLD = {
    "typescript": ("5", "openapi-typescript, which writes the API client, needs TypeScript 5"),
    "numpy": ("2.5", "numba, which librosa uses, doesn't support NumPy 2.6 yet"),
}
NODE = "https://nodejs.org/dist/index.json"
MAVEN = ("https://dl.google.com/dl/android/maven2/", "https://repo1.maven.org/maven2/")
GRADLE_FILES = ("android/build.gradle.kts", "android/app/build.gradle.kts", "android/api/build.gradle.kts")
DEP = re.compile(r'"([\w.-]+\.[\w.-]+):([\w.-]+):(\d[\w.]*)"')
PLUGIN = re.compile(r'id\("([\w.]+)"\) version "(\d[\w.]*)"')
WORKFLOWS = (".github/workflows/images.yml", ".github/workflows/packages.yml")

rows, problems, failed = [], [], []


def path(p):
    return os.path.join(ROOT, p)


def read(p):
    with open(path(p), encoding="utf-8") as f:
        return f.read()


def write(p, s):
    with open(path(p), "w", encoding="utf-8") as f:
        f.write(s)


def get(url, data=None):
    req = urllib.request.Request(url, data=json.dumps(data).encode() if data else None,
                                 headers={"Content-Type": "application/json", "User-Agent": "package-check"})
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                return r.read().decode()
        except urllib.error.HTTPError as e:
            if e.code == 404 or attempt == 2:
                raise
        except OSError:
            if attempt == 2:
                raise


def run(*cmd, cwd=".", check=True):
    r = subprocess.run(cmd, cwd=path(cwd), capture_output=True, text=True)
    if check and r.returncode:
        raise RuntimeError(f"{' '.join(cmd)}: {(r.stderr or r.stdout).strip()[-400:]}")
    return r.stdout


def key(v):
    return [int(x) for x in re.findall(r"\d+", v)]


def newest(versions):
    plain = [v for v in versions if re.fullmatch(r"v?\d+(\.\d+)*", v)]
    return max(plain, key=key) if plain else ""


def note(area, name, now, latest, hand=""):
    """Records a package; hand says how to update it when --update doesn't."""
    if now and latest and key(now) < key(latest):
        rows.append((area, name, now, latest, hand))


def git_tags(url):
    out = run("git", "ls-remote", "--tags", "--refs", url)
    return [line.rsplit("/", 1)[1] for line in out.splitlines()]


def go():
    fmt = "{{if and (not .Main) .Update}}{{.Path}} {{.Version}} {{.Update.Version}}{{end}}"
    # Only modules compiled into the server or its code generator count, not those of their tests.
    used = set(run("go", "list", "-deps", "-f", "{{with .Module}}{{.Path}}{{end}}", "./...", cwd="server").split())
    for line in run("go", "list", "-m", "-u", "-f", fmt, *sorted(used), cwd="server").splitlines():
        if line:
            note("Server (Go)", *line.split())
    releases = [r["version"][2:] for r in json.loads(get("https://go.dev/dl/?mode=json"))]
    mod, docker = read("server/go.mod"), read("deploy/Dockerfile")
    note("Server (Go)", "Go", re.search(r"toolchain go([\d.]+)", mod)[1], newest(releases))
    note("Server image", "golang image", re.search(r"FROM golang:([\d.]+)", docker)[1], ".".join(newest(releases).split(".")[:2]))
    if UPDATE:
        run("go", "mod", "edit", f"-toolchain=go{newest(releases)}", cwd="server")
        run("go", "get", "-u", "./...", "tool", cwd="server")
        run("go", "mod", "tidy", cwd="server")
        run("go", "generate", "./internal/api", cwd="server")
        write("deploy/Dockerfile", re.sub(r"FROM golang:[\d.]+", "FROM golang:" + ".".join(newest(releases).split(".")[:2]), docker))


def image():
    docker = read("deploy/Dockerfile")
    lts = newest([r["version"][1:] for r in json.loads(get(NODE)) if r["lts"]]).split(".")[0]
    note("Server image", "node image (LTS)", re.search(r"FROM node:(\d+)", docker)[1], lts, "deploy/Dockerfile, README")
    ff = newest(re.findall(r"ffmpeg-(\d[\d.]*)\.tar\.xz<", get("https://ffmpeg.org/releases/")))
    note("Server image", "FFmpeg for Comskip", re.search(r"FFMPEG_VERSION=([\d.]+)", docker)[1], ff,
         "deploy/Dockerfile: check the download's signature, set its SHA-256, compare a recording's breaks")
    pinned = re.search(r"COMSKIP_COMMIT=(\w+)", docker)[1]
    head = run("git", "ls-remote", "https://github.com/erikkaashoek/Comskip", "HEAD").split()[0]
    if head != pinned:
        rows.append(("Server image", "Comskip", pinned[:8], head[:8], "deploy/Dockerfile: compare a recording's breaks"))


def web():
    pkg = json.loads(read("web/package.json"))
    lock = json.loads(read("web/package-lock.json"))["packages"]
    want = []
    for group in ("dependencies", "devDependencies"):
        for name in pkg[group]:
            latest = json.loads(get(f"https://registry.npmjs.org/{name.replace('/', '%2F')}/latest"))["version"]
            now = lock[f"node_modules/{name}"]["version"]
            if name in HOLD:
                major, why = HOLD[name]
                versions = json.loads(run("npm", "view", f"{name}@{major}", "version", "--json", cwd="web"))
                latest = newest(versions if isinstance(versions, list) else [versions])
                want.append((group, f"{name}@~{'.'.join(latest.split('.')[:2])}"))
            else:
                want.append((group, f"{name}@latest"))
            note("Web", name, now, latest)
    if UPDATE:
        for group, flag in (("dependencies", "--save"), ("devDependencies", "--save-dev")):
            run("npm", "install", flag, "--no-audit", "--no-fund", *[w for g, w in want if g == group], cwd="web")
        run("npm", "update", "--no-audit", "--no-fund", cwd="web")
    npm_audit()


def npm_audit():
    audit = json.loads(run("npm", "audit", "--package-lock-only", "--json", cwd="web", check=False) or "{}")
    for name, v in audit.get("vulnerabilities", {}).items():
        for via in v["via"]:
            if isinstance(via, dict):
                problems.append(("Web", name, via["severity"], via["title"]))


def soundprint():
    req = read("soundprint/requirements.txt")

    def pypi(name):
        d = json.loads(get(f"https://pypi.org/pypi/{name}/json"))
        if name in HOLD:
            return newest([v for v in d["releases"] if v.startswith(HOLD[name][0] + ".")])
        return d["info"]["version"]

    out = []
    for line in req.splitlines():
        m = re.fullmatch(r"([\w-]+)(\[[\w,]+\])?==([\d.]+)\.\*", line.strip())
        if not m:
            out.append(line)
            continue
        latest = ".".join(pypi(m[1]).split(".")[:2])
        note("Soundprint", m[1], m[3], latest, "compare results")
        out.append(f"{m[1]}{m[2] or ''}=={latest}.*")
    if UPDATE:
        write("soundprint/requirements.txt", "\n".join(out) + "\n")
    torch = pypi("torch")
    for f in ("soundprint/Dockerfile", "soundprint/Dockerfile.rocm", "soundprint/Dockerfile.intel"):
        note("Soundprint", f"PyTorch ({f.split('/')[1]})", re.search(r"ARG TORCH=([\d.]+)", read(f))[1], torch,
             f"{f}: also pick a CUDA or ROCm it's built for (download.pytorch.org/whl/torch)")
    intel = read("soundprint/Dockerfile.intel")
    for repo in ("intel/compute-runtime", "oneapi-src/level-zero"):
        now = re.search(rf"{repo}/releases/download/v?([\d.]+)/", intel)[1]
        latest = json.loads(get(f"https://api.github.com/repos/{repo}/releases/latest"))["tag_name"].lstrip("v")
        note("Soundprint", f"Intel GPU driver ({repo.split('/')[1]})", now, latest,
             "soundprint/Dockerfile.intel: with its checksum, and the compiler (IGC) the runtime's release notes name")


def maven(group, name):
    for base in MAVEN:
        try:
            xml = get(f"{base}{group.replace('.', '/')}/{name}/maven-metadata.xml")
        except urllib.error.HTTPError:
            continue
        return newest(re.findall(r"<version>([^<]+)</version>", xml))
    return ""


def android():
    for f in GRADLE_FILES:
        s = read(f)
        for group, name, now in DEP.findall(s):
            latest = maven(group, name)
            note("Android", name, now, latest, "build the release app and run its on-device tests")
            if UPDATE and latest and key(now) < key(latest):
                s = s.replace(f'"{group}:{name}:{now}"', f'"{group}:{name}:{latest}"')
        for plugin, now in PLUGIN.findall(s):
            latest = maven(plugin, plugin + ".gradle.plugin")
            note("Android", plugin, now, latest, "build the release app and run its on-device tests")
            if UPDATE and latest and key(now) < key(latest):
                s = s.replace(f'id("{plugin}") version "{now}"', f'id("{plugin}") version "{latest}"')
        if UPDATE:
            write(f, s)
    wrapper = "android/gradle/wrapper/gradle-wrapper.properties"
    now, latest = re.search(r"gradle-([\d.]+)-bin", read(wrapper))[1], json.loads(get("https://services.gradle.org/versions/current"))["version"]
    note("Android", "Gradle", now, latest)
    if UPDATE:
        write(wrapper, read(wrapper).replace(f"gradle-{now}-bin", f"gradle-{latest}-bin"))


def apple():
    for d in ("MarqueeKit", "Tools"):
        before = json.loads(read(f"apple/{d}/Package.resolved"))["pins"]
        for p in before:
            # Another package may keep one below its newest version; "swift package update" decides.
            latest = newest(git_tags(p["location"]))
            if p["location"].rstrip("/").endswith("OpenAPIKit"):
                continue  # the generator chooses its version
            note("Apple", p["identity"], p["state"]["version"], latest)
        if UPDATE and shutil.which("swift"):
            run("swift", "package", "--package-path", f"apple/{d}", "update")
    if UPDATE and shutil.which("swift"):
        run("sh", "apple/scripts/gen-api.sh")


def actions():
    text = {f: read(f) for f in WORKFLOWS}
    for repo, now in sorted(set(re.findall(r"uses: ([\w-]+/[\w-]+)@v(\d+)", "".join(text.values())))):
        latest = newest(git_tags(f"https://github.com/{repo}")).lstrip("v").split(".")[0]
        note("Release build", repo, now, latest)
        if UPDATE and int(now) < int(latest):
            text = {f: s.replace(f"{repo}@v{now}", f"{repo}@v{latest}") for f, s in text.items()}
    if UPDATE:
        for f, s in text.items():
            write(f, s)


def security():
    """Known problems (osv.dev) in the server's Go packages, Soundprint's and Android's. npm audit does the web's."""
    q = []
    fmt = "{{with .Module}}{{if .Version}}{{.Path}} {{.Version}}{{end}}{{end}}"
    imports = set(run("go", "list", "-deps", "./cmd/marquee", cwd="server").split())
    for line in sorted(set(run("go", "list", "-deps", "-f", fmt, "./cmd/marquee", cwd="server").splitlines())):
        if line:
            q.append(("Server (Go)", "Go", *line.split()))
    q.append(("Server (Go)", "Go", "stdlib", "v" + re.search(r"toolchain go([\d.]+)", read("server/go.mod"))[1]))
    for name, now in re.findall(r"^([\w-]+)(?:\[.*?\])?==([\d.]+)\.\*", read("soundprint/requirements.txt"), re.M):
        info = json.loads(get(f"https://pypi.org/pypi/{name}/json"))
        q.append(("Soundprint", "PyPI", name, newest([v for v in info["releases"] if v.startswith(now + ".")] or [now])))
    q.append(("Soundprint", "PyPI", "torch", re.search(r"ARG TORCH=([\d.]+)", read("soundprint/Dockerfile"))[1]))
    for f in GRADLE_FILES:
        q += [("Android", "Maven", f"{g}:{n}", v) for g, n, v in DEP.findall(read(f))]
    found = json.loads(get("https://api.osv.dev/v1/querybatch", {"queries": [
        {"package": {"ecosystem": e, "name": n}, "version": v.lstrip("v") if e == "Go" else v} for _, e, n, v in q]}))["results"]
    seen = set()
    for (area, eco, name, _), r in zip(q, found):
        for v in r.get("vulns", []):
            d = json.loads(get("https://api.osv.dev/v1/vulns/" + v["id"]))
            ids = {d["id"], *d.get("aliases", [])}
            if d.get("withdrawn") or seen & {(name, i) for i in ids}:
                continue
            affected = [a for a in d["affected"] if a["package"]["name"] == name]
            parts = {i["path"] for a in affected for i in (a.get("ecosystem_specific") or {}).get("imports", [])}
            if eco == "Go" and parts and not parts & imports:
                continue  # in a part of the module Marquee doesn't use
            seen |= {(name, i) for i in ids}
            sev = (d.get("database_specific") or {}).get("severity", "unrated").lower()
            problems.append((area, name, sev, f"{(d.get('summary') or d.get('details', '')).splitlines()[0][:110]} ({d['id']})"))


def guarded(f):
    try:
        f()
    except Exception as e:  # noqa: BLE001: one registry being down shouldn't hide the rest
        failed.append(f"{f.__name__}: {e}")


def main():
    with cf.ThreadPoolExecutor(8) as pool:
        list(pool.map(guarded, (npm_audit,) if SECURITY else (go, image, web, soundprint, android, apple, actions)))
    guarded(security)
    area = None
    for a, name, now, latest, hand in sorted(rows):
        if a != area:
            print(f"\n{a}")
            area = a
        by_hand = hand and (not UPDATE or a in ("Server image", "Soundprint", "Android"))
        print(f"  {name}: {now} -> {latest}" + (f"   [{hand}]" if by_hand else ""))
    if not rows and not SECURITY:
        print("Every package is at its newest version.")
    for name, (major, why) in () if SECURITY else HOLD.items():
        print(f"\nHeld back: {name} stays at {major}: {why}.")
    print("\nKnown security problems" + (":" if problems else ": none."))
    for p in sorted(set(problems)):
        print("  {} {} ({}): {}".format(*p))
    for f in failed:
        print(f"\nCouldn't check {f}")
    if UPDATE:
        print("\nUpdated. Look at the git diff and run the tests.")
    sys.exit(1 if failed or problems or (rows and not UPDATE) else 0)


if __name__ == "__main__":
    main()
