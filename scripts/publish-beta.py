#!/usr/bin/env python3
"""Build and publish a BlackWine beta from a clean, pushed checkout and pinned BW_HOME."""
import argparse
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REPO = "JoseHuertasDev/blackwine"
BASE = f"https://github.com/{REPO}/releases"
FEED = f"{BASE}/latest/download/latest.json"
TELEMETRY = "https://blackwine-telemetry.blackwine.workers.dev"


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def read(*args):
    return subprocess.check_output(args, text=True).strip()


def run(*args):
    print("+", *args, flush=True)
    subprocess.run(args, check=True)


def api(resource):
    return json.loads(read("gh", "api", f"repos/{REPO}/{resource}"))


def next_beta(tag):
    match = re.fullmatch(r"v(\d+\.\d+\.\d+)-beta\.(\d+)", tag)
    require(match, f"Expected a beta as the previous release, found {tag}")
    return f"{match[1]}-beta.{int(match[2]) + 1}"


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def check_assets(assets, files):
    expected = {p.name: (p.stat().st_size, "sha256:" + digest(p)) for p in files}
    actual = {a["name"]: (a["size"], a["digest"]) for a in assets if a["state"] == "uploaded"}
    require(len(assets) == len(files) and actual == expected, "Remote assets differ from the signed build")


def inspect_artifacts(version, build, notes, dist):
    dmg, archive = [dist / f"BlackWine-{version}-arm64.{ext}" for ext in ("dmg", "zip")]
    sums, feed = dist / "SHA256SUMS.txt", dist / "latest.json"
    require(sums.read_text() == "".join(f"{digest(p)}  {p.name}\n" for p in (dmg, archive)), "Bad checksums")
    data = json.loads(feed.read_text())
    require(data == dict(version=version, build=build, url=f"{BASE}/download/v{version}/{archive.name}",
                         sha256=digest(archive), size=archive.stat().st_size, notes=notes,
                         minimumSystemVersion="27.0"), "Incorrect update manifest")
    run("hdiutil", "verify", dmg)
    run("codesign", "--verify", "--strict", dmg)
    run("xcrun", "stapler", "validate", dmg)
    run("spctl", "--assess", "--type", "open", "--context", "context:primary-signature", dmg)
    with tempfile.TemporaryDirectory() as tmp:
        run("ditto", "-x", "-k", archive, tmp)
        app = Path(tmp) / "BlackWine.app"
        run("codesign", "--verify", "--deep", "--strict", app)
        run("xcrun", "stapler", "validate", app)
        run("spctl", "--assess", "--type", "execute", app)
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        expected = dict(CFBundleIdentifier="io.blackwine.app", CFBundleVersion=build,
                        CFBundleShortVersionString=version, BlackWineUpdateFeedURL=FEED,
                        BlackWineTelemetryURL=TELEMETRY)
        require(all(info.get(k) == v for k, v in expected.items()), "Wrong app metadata")
        runtime = app / "Contents/Resources/runtime"
        sources = (runtime / "SOURCES.md").read_text()
        pins = re.findall(r'^\w+_COMMIT="([0-9a-f]{40})"$', Path("sources.lock").read_text(), re.M)
        require(len(pins) >= 4 and all(pin in sources for pin in pins), "Runtime source manifest mismatch")
        require((runtime / "lib/wine/aarch64-windows/d3d12core.dll").is_file(), "Missing D3D12")
        run("env", f"BLACKWINE_RUNTIME={runtime}", app / "Contents/MacOS/blackwinectl", "status")
    return [dmg, archive, feed, sums]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", help="Exact next version, e.g. 0.1.0-beta.5")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--build", action="store_true", help="Build, notarize and verify locally")
    mode.add_argument("--publish", action="store_true", help="Build and publish after verifying all four assets")
    args = parser.parse_args()
    os.chdir(ROOT)
    version = args.version
    previous = api("releases/latest")["tag_name"]
    expected = next_beta(previous)
    require(expected == version, f"Expected {expected}, got {version}")
    tag = f"v{version}"
    head = read("git", "rev-parse", "HEAD")
    require(read("git", "rev-parse", "--is-shallow-repository") == "false", "Fetch full history and tags")
    require(not read("git", "status", "--porcelain"), "Commit or remove local changes first")
    run("git", "merge-base", "--is-ancestor", previous, head)
    require(not read("git", "ls-remote", "--tags", f"https://github.com/{REPO}.git", f"refs/tags/{tag}"),
            f"{tag} already exists")
    build = read("git", "rev-list", "--count", "HEAD")
    prior = json.loads(read("gh", "release", "download", previous, "-R", REPO, "-p", "latest.json", "-O", "-"))
    require(int(build) > int(prior["build"]), "Build number must increase")
    notes_file = ROOT / "docs/estado" / f"{tag}.md"
    notes = notes_file.read_text().strip().split("\n\n")[0].strip()
    require(notes and "\n" not in notes and not notes.startswith("#"), "Start the notes with one update summary")
    print(f"{previous} -> {tag} | {head} | build {build}\n{notes}", flush=True)
    home = Path(os.environ.get("BW_HOME", "~/.blackwine")).expanduser().resolve()
    profile = os.environ.get("BLACKWINE_NOTARY_PROFILE") or "blackwine-notary"
    loader = Path(os.environ.get("BLACKWINE_LOADER_PROFILE") or Path.home()/".blackwine/signing/blackwine-loader.provisionprofile")
    require(loader.is_file() and os.environ.get("BLACKWINE_ADHOC_SIGN") != "1", "Developer ID and loader profile required")
    require("Developer ID Application:" in read("security", "find-identity", "-v", "-p", "codesigning"),
            "Developer ID Application identity missing")
    read("xcrun", "notarytool", "history", "--keychain-profile", profile, "--output-format", "json")
    os.environ.update(BW_HOME=str(home), BW_SRC=str(home/"src"), BLACKWINE_RUNTIME=str(home/"runtime"),
                      BLACKWINE_LOADER_PROFILE=str(loader), BLACKWINE_NOTARY_PROFILE=profile,
                      BLACKWINE_UPDATE_FEED_URL=FEED, BLACKWINE_TELEMETRY_URL=TELEMETRY,
                      BLACKWINE_RELEASE_BASE_URL=f"{BASE}/download/{tag}", BLACKWINE_RELEASE_NOTES=notes)
    run("zsh", "scripts/bootstrap.sh", "--check")
    run("zsh", "tools/cleanroom/check.sh", "--strict-sources")
    run(sys.executable, "tools/docs/links.py", "--map")
    run(sys.executable, "tools/docs/links.py")
    if not (args.publish or args.build):
        print("Preflight passed. Use --build or --publish to continue.")
        return
    if args.publish:
        require(api(f"commits/{head}")["sha"] == head, "Push the release commit before publishing")
    run(sys.executable, "scripts/test_publish_beta.py")
    run("node", "--test", "server/telemetry/worker.test.mjs")
    run("swift", "test", "--package-path", "app")
    run("zsh", "scripts/build-dx12.sh", "all")
    run("zsh", "scripts/build-dx12.sh", "framegen")
    run("zsh", "tools/cleanroom/check.sh", "--strict-sources")
    run("zsh", "scripts/release.sh", version)
    files = inspect_artifacts(version, build, notes, ROOT / "dist")
    if not args.publish:
        return
    require(head == read("git", "rev-parse", "HEAD") and not read("git", "status", "--porcelain"),
            "Checkout changed during the build")
    require(api("releases/latest")["tag_name"] == previous, "Another release appeared during this build")
    run("gh", "release", "create", tag, "-R", REPO, "--draft", "--target", head, "--title",
        f"BlackWine {version}", "--notes-file", notes_file, *files)
    release_id = read("gh", "release", "view", tag, "-R", REPO, "--json", "apiUrl", "-q", ".apiUrl").split("/")[-1]
    draft = api(f"releases/{release_id}")
    require(draft["draft"] and draft["target_commitish"] == head and draft["tag_name"] == tag, "Wrong draft")
    check_assets(draft["assets"], files)
    require(api("releases/latest")["tag_name"] == previous, "Latest release changed. Review the draft.")
    require(not read("git", "ls-remote", "--tags", f"https://github.com/{REPO}.git", f"refs/tags/{tag}"),
            "Tag appeared during upload. Review the draft.")
    run("gh", "release", "edit", tag, "-R", REPO, "--draft=false", "--latest")
    published = api(f"releases/{release_id}")
    require(not published["draft"] and api(f"commits/{tag}")["sha"] == head, "Verify the published tag")
    check_assets(published["assets"], files)
    require(api("releases/latest")["tag_name"] == tag, "Check GitHub latest release routing")
    print(published["html_url"])


if __name__ == "__main__":
    main()
