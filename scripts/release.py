"""Compiler les deux applications sur le Mac, les contrôler puis publier les deux releases GitHub."""
import argparse
from dataclasses import dataclass
from datetime import date
import json
from pathlib import Path
import platform
import plistlib
import re
import subprocess
import tempfile
from xml.parsers.expat import ExpatError
import zipfile
import zlib

from package import application_version, artifacts, checksum, digest, package, require, verify_windows

REPO = "snaycodex6/tp85-tool"
API = f"repos/{REPO}"
BRANCH = "main"


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def api(endpoint, *args):
    return json.loads(output("gh", "api", f"{API}/{endpoint}", *args))


def notes_for(version):
    log = Path("CHANGELOG.md").read_text(encoding="utf-8")
    sections = re.split(r"^## ", log, maxsplit=2, flags=re.MULTILINE)
    require(len(sections) > 1, "Ajoutez les changements dans CHANGELOG.md.")
    title, _, notes = sections[1].partition("\n")
    prefix = f"{version} — "
    require(title.startswith(prefix) and notes.strip(), f"Section manquante pour {version} dans CHANGELOG.md.")
    date.fromisoformat(title[len(prefix):])
    require(all(word in notes for word in ("macOS", "Windows")), "Détaillez les changements des deux plateformes.")
    return notes.strip()


def check_version(version, build, tags, published):
    previous = []
    for tag in tags:
        match = re.fullmatch(r"v(\d+\.\d+\.\d+)(?:-windows|-macos)?", tag)
        if match and tag not in published:
            previous.append((tuple(map(int, match[1].split("."))), tag))
    if not previous:
        return
    numbers, tag = max(previous)
    require(tuple(map(int, version.split("."))) > numbers, f"Incrémentez la version après {tag}.")
    old = plistlib.loads(subprocess.check_output(["git", "show", f"{tag}:Sources/Info.plist"]))
    require(int(build) > int(old["CFBundleVersion"]), "Incrémentez CFBundleVersion.")


def check_git(commit):
    require(output("git", "branch", "--show-current") == BRANCH and not output("git", "status", "--porcelain"),
            "La publication exige un dépôt propre sur main.")
    require(output("git", "rev-parse", "HEAD") == commit, "Le commit a changé pendant les contrôles.")
    origin = output("git", "remote", "get-url", "origin").removesuffix(".git")
    require(origin in {f"https://github.com/{REPO}", f"git@github.com:{REPO}"}, "Vérifiez le dépôt origin.")
    run("git", "fetch", "--tags", "origin", BRANCH)
    require(output("git", "rev-parse", f"origin/{BRANCH}") == commit, "Publiez d’abord ce commit sur main.")


@dataclass(frozen=True)
class Target:
    tag: str
    title: str
    notes: str
    files: tuple


def targets_for(version, notes):
    names = {"windows": "Windows", "macos": "macOS"}
    targets = {}
    for platform_id, files in artifacts(version).items():
        other = "macos" if platform_id == "windows" else "windows"
        link = f"https://github.com/{REPO}/releases/tag/v{version}-{other}"
        targets[platform_id] = Target(
            f"v{version}-{platform_id}", f"TP85 Tool {version} · {names[platform_id]}",
            f"[Télécharger la version {names[other]}]({link})\n\n{notes}", files)
    return targets


def check_public_page(target, release):
    page = f"https://github.com/{REPO}/releases/tag/{target.tag}"
    require(release.get("html_url") == page, f"Page publique incorrecte pour {target.tag}.")
    return page


def inspect_targets(targets, version, build, commit):
    check_git(commit)
    pages = api("releases?per_page=100", "--paginate", "--slurp")
    releases = [item for page in pages for item in page]
    require(not any(item["tag_name"] == f"v{version}" for item in releases), "Une release commune existe déjà.")
    current = {}
    published = set()
    for key, target in targets.items():
        matches = [item for item in releases if item["tag_name"] == target.tag]
        require(len(matches) <= 1, f"Plusieurs releases pour {target.tag}.")
        if not matches:
            continue
        item = matches[0]
        require(item["target_commitish"] == commit and item["name"] == target.title and not item["prerelease"]
                and (item["body"] or "").strip().replace("\r\n", "\n") == target.notes,
                f"Commit, titre ou notes inattendus pour {target.tag}.")
        names = [a["name"] for a in item["assets"]]
        expected = {path.name for path in target.files}
        require(len(set(names)) == len(names) and set(names) <= expected,
                f"Pièces jointes inattendues pour {target.tag}.")
        if not item["draft"]:
            require(set(names) == expected, f"Publication incomplète pour {target.tag}.")
            check_public_page(target, item)
            ref = f"refs/tags/{target.tag}"
            require(output("git", "ls-remote", "--refs", "origin", ref).split() == [commit, ref],
                    f"Tag distant incorrect pour {target.tag}.")
            published.add(target.tag)
        current[key] = item
    check_version(version, build, output("git", "tag", "--list").splitlines(), published)
    return current


def matching_asset(asset, path):
    return (asset["state"] == "uploaded" and asset["size"] == path.stat().st_size
            and asset.get("digest") == "sha256:" + digest(path))


def check_draft_files(target, item):
    archive, sums = target.files
    local = {path.name: path for path in target.files}
    require(archive.is_file() and sums.is_file() and sums.read_bytes() == checksum(archive).encode()
            and all(matching_asset(asset, local[asset["name"]]) for asset in item["assets"]),
            f"Vérifiez le brouillon {target.tag} et ses fichiers locaux avant de reprendre. "
            "Paire locale absente ou empreinte différente, aucun remplacement autorisé.")


def reusable_drafts(targets, current):
    # Rebuilding a zip changes timestamps. Keep only the original local pair
    # authenticated by every file already uploaded to this exact draft.
    reuse = set()
    for key, item in current.items():
        if not item["draft"] or not item["assets"]:
            continue
        check_draft_files(targets[key], item)
        reuse.add(key)
    return reuse


def check_assets(release, files):
    assets = {asset["name"]: asset for asset in release["assets"]}
    require(set(assets) == {path.name for path in files}, "Pièces jointes incomplètes ou inattendues.")
    for path in files:
        asset = assets[path.name]
        require(matching_asset(asset, path), f"Contrôle distant en échec pour {path.name}.")
    return assets


def windows_test(asset, commit):
    # Manual workflow runs the *already built* executable. It never compiles code.
    result = output("gh", "workflow", "run", "test-windows.yml", "-R", REPO, "--ref", BRANCH,
                    "-f", f"asset={asset['id']}", "-f", f"sha256={asset['digest'][7:]}")
    print(result, flush=True)
    match = re.search(r"/actions/runs/(\d+)", result)
    require(match, "Vérifiez le lancement du contrôle Windows sur GitHub.")
    run_id = match.group(1)
    run("gh", "run", "watch", run_id, "-R", REPO, "--compact", "--exit-status", "--interval", "8")
    report = api(f"actions/runs/{run_id}")
    require(report["head_sha"] == commit and report["conclusion"] == "success", "Contrôle Windows non confirmé.")


def verify_mac_download(archive, version, build):
    root = "TP85 Tool.app/Contents/"
    invalid = "Archive macOS publiée incomplète ou corrompue."
    try:
        with zipfile.ZipFile(archive) as bundle:
            require(bundle.testzip() is None, invalid)
            info = plistlib.loads(bundle.read(root + "Info.plist"))
            require(isinstance(info, dict), invalid)
            require((info["CFBundleShortVersionString"], info["CFBundleVersion"]) == (version, build),
                    "Version macOS publiée incorrecte.")
            require(info.get("CFBundleExecutable") == "TP85Tool" and
                    bundle.getinfo(root + "MacOS/TP85Tool").file_size > 0,
                    "Exécutable macOS absent ou invalide.")
    except (zipfile.BadZipFile, zlib.error, EOFError, RuntimeError, ExpatError, ValueError, KeyError) as error:
        raise SystemExit(invalid) from error


def verify_public(target, release, version, build):
    # A rebuild can have different zip timestamps. Verify the public pair
    # against its own checksums and version, without executing downloaded code.
    checks = {f"v{version}-windows": verify_windows, f"v{version}-macos": verify_mac_download}
    require(target.tag in checks, f"Tag de plateforme inconnu pour cette version ({target.tag}).")
    page = check_public_page(target, release)
    assets = {asset["name"]: asset for asset in release["assets"]}
    require(set(assets) == {path.name for path in target.files}, f"Publication incomplète pour {target.tag}.")
    with tempfile.TemporaryDirectory() as directory:
        archive, hashes = [Path(directory) / path.name for path in target.files]
        for path in (archive, hashes):
            url = assets[path.name]["browser_download_url"]
            require(url == f"https://github.com/{REPO}/releases/download/{target.tag}/{path.name}",
                    f"Lien public incorrect pour {path.name}.")
            run("curl", "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "15",
                "--max-time", "180", "--retry", "4", "--retry-all-errors", "-fsSL", url, "-o", path)
            print(url, flush=True)
        check_assets(release, (archive, hashes))
        require(hashes.read_bytes() == checksum(archive).encode(), "Empreinte publique incorrecte.")
        checks[target.tag](archive, version, build)
    print(page, flush=True)


def fingerprint(release):
    # Ignore counters, which can change at any time on a public release.
    return (release["id"], release["draft"], sorted(
        (a["id"], a["name"], a["state"], a["size"], a.get("digest")) for a in release["assets"]))


def publish(targets, version, build, commit):
    def inspect():
        return inspect_targets(targets, version, build, commit)

    current = inspect()
    reusable_drafts(targets, current)
    for key, item in current.items():
        if not item["draft"]:
            verify_public(targets[key], item, version, build)

    def refresh(changed=None):
        updated = inspect()
        for key in targets:
            if key != changed:
                require((key in current) == (key in updated) and
                        (key not in current or fingerprint(current[key]) == fingerprint(updated[key])),
                        f"La release {key} a changé. Relancez la vérification.")
        return updated

    # Both archives must be ready before starting the Windows smoke test.
    for key, target in targets.items():
        if key in current and not current[key]["draft"]:
            continue
        current = refresh()
        if key not in current:
            run("gh", "release", "create", target.tag, "-R", REPO, "--draft", "--target", commit,
                "--title", target.title, "--notes-file", "-", input=target.notes, text=True)
            current = refresh(key)
            require(key in current and current[key]["draft"] and not current[key]["assets"],
                    f"Nouveau brouillon incorrect pour {target.tag}.")
        draft = current[key]
        existing = {asset["name"] for asset in draft["assets"]}
        missing = [path for path in target.files if path.name not in existing]
        if missing:
            check_draft_files(target, draft)
            # Never replace a file, even if a concurrent publisher wins the race.
            run("gh", "release", "upload", target.tag, "-R", REPO, *missing)
            current = refresh(key)
            require(key in current and current[key]["draft"] and current[key]["id"] == draft["id"],
                    f"Brouillon modifié pour {target.tag}.")
        check_assets(current[key], target.files)
    if current["windows"]["draft"]:
        assets = check_assets(current["windows"], targets["windows"].files)
        windows_test(assets[targets["windows"].files[0].name], commit)

    for key in ("windows", "macos"):
        if not current[key]["draft"]:
            continue
        current = refresh()
        target = targets[key]
        draft = current[key]
        run("gh", "release", "edit", target.tag, "-R", REPO, "--draft=false",
            "--latest" if key == "macos" else "--latest=false")
        current = refresh(key)
        item = current.get(key)
        require(item and not item["draft"] and item["id"] == draft["id"] and
                fingerprint(item)[2] == fingerprint(draft)[2], f"Publication incorrecte pour {target.tag}.")
        verify_public(target, item, version, build)
    refresh()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--local", action="store_true", help="Construire et tester sans publier sur GitHub.")
    args = parser.parse_args()
    require(platform.system() == "Darwin", "Lancez les deux compilations sur un Mac.")
    version, build = application_version()
    targets = targets_for(version, notes_for(version))
    reuse = set()
    if not args.local:
        commit = output("git", "rev-parse", "HEAD")
        reuse = reusable_drafts(targets, inspect_targets(targets, version, build, commit))
    run("./build.sh", "--universal")
    run("./build-windows.sh")
    run("./scripts/test-all.sh")
    package(version, build, reuse)
    if not args.local:
        publish(targets, version, build, commit)


if __name__ == "__main__":
    main()
