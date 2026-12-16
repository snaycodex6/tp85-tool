"""Compiler les deux applications sur le Mac, les contrôler puis publier la release GitHub."""
import argparse
from datetime import date
import json
from pathlib import Path
import platform
import plistlib
import re
import subprocess
import tempfile

from package import application_version, digest, package, require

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


def check_version(version, build, tags):
    previous = []
    for tag in tags:
        if re.fullmatch(r"v\d+\.\d+\.\d+", tag):
            previous.append((tuple(map(int, tag[1:].split("."))), tag))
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


def find_release(tag):
    pages = api("releases?per_page=100", "--paginate", "--slurp")
    return next((release for page in pages for release in page if release["tag_name"] == tag), None)


def check_assets(release, files):
    assets = {asset["name"]: asset for asset in release["assets"]}
    require(set(assets) == {path.name for path in files}, "Pièces jointes incomplètes ou inattendues.")
    for path in files:
        asset = assets[path.name]
        require(asset["state"] == "uploaded" and asset["size"] == path.stat().st_size
                and asset["digest"] == "sha256:" + digest(path), f"Contrôle distant en échec pour {path.name}.")
    return assets


def stage(tag, commit, notes, files):
    release = find_release(tag)
    title = f"TP85 Tool {tag} · macOS et Windows"
    if release:
        require(release["draft"] and release["name"] == title, "Cette version existe déjà. Vérifiez le brouillon.")
        require({a["name"] for a in release["assets"]} <= {p.name for p in files}, "Brouillon modifié extérieurement.")
    verb = "edit" if release else "create"
    run("gh", "release", verb, tag, "-R", REPO, "--draft", "--target", commit, "--title", title,
        "--notes-file", "-", input=notes, text=True)
    # A previous interrupted upload can be replaced only on this unpublished draft.
    run("gh", "release", "upload", tag, "-R", REPO, *files, *(["--clobber"] if release else []))
    release = find_release(tag)
    require(release and release["draft"] and release["target_commitish"] == commit, "Brouillon incorrect.")
    return release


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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--local", action="store_true", help="Construire et tester sans publier sur GitHub.")
    args = parser.parse_args()
    require(platform.system() == "Darwin", "Lancez les deux compilations sur un Mac.")
    version, build = application_version()
    tag = "v" + version
    notes = notes_for(version)
    if not args.local:
        commit = output("git", "rev-parse", "HEAD")
        check_git(commit)
        check_version(version, build, output("git", "tag", "--list").splitlines())
        require(api("branches/main")["commit"]["sha"] == commit, "La branche distante a changé.")
    run("./build.sh", "--universal")
    run("./build-windows.sh")
    run("./scripts/test-all.sh")
    files = package(version, build)
    if args.local:
        return
    check_git(commit)
    release = stage(tag, commit, notes, files)
    assets = check_assets(release, files)
    windows_test(assets[files[1].name], commit)
    check_git(commit)
    check_version(version, build, output("git", "tag", "--list").splitlines())
    current = api(f"releases/{release['id']}")
    require(current["draft"] and current["tag_name"] == tag and current["target_commitish"] == commit
            and current["body"].strip().replace("\r\n", "\n") == notes, "Le brouillon a changé.")
    check_assets(current, files)
    run("gh", "release", "edit", tag, "-R", REPO, "--draft=false", "--latest")
    run("git", "fetch", "origin", "tag", tag)
    require(output("git", "rev-list", "-n1", tag) == commit, "Tag distant incorrect.")
    published = api(f"releases/tags/{tag}")
    require(not published["draft"] and not published["prerelease"], "Publication incomplète.")
    check_assets(published, files)
    print(published["html_url"], flush=True)
    with tempfile.TemporaryDirectory(dir=".build") as directory:
        for asset in published["assets"]:
            url = asset["browser_download_url"]
            path = Path(directory) / asset["name"]
            run("curl", "--retry", "4", "--retry-all-errors", "-fsSL", url, "-o", path)
            require(asset["digest"] == "sha256:" + digest(path), f"Téléchargement incorrect pour {path.name}.")
            print(url, flush=True)


if __name__ == "__main__":
    main()
