"""Simulate the Mac release script with no Git, GitHub or network access."""
from contextlib import ExitStack
from copy import deepcopy
from dataclasses import replace
from itertools import product
import os
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import release as rel
from package import checksum, digest

VERSION, BUILD, COMMIT = "4.5.6", "88", "a" * 40


class Releases(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        directory = stack.enter_context(tempfile.TemporaryDirectory())
        stack.callback(os.chdir, Path.cwd())
        os.chdir(directory)
        stack.enter_context(patch("package.sign", side_effect=lambda line: line))
        stack.enter_context(patch.object(rel, "signed_manifest",
                                         side_effect=lambda a, h: h.read_bytes() == checksum(a).encode()))
        self.targets = rel.targets_for(VERSION, "Notes macOS et Windows")
        self.records, self.downloads, self.tags, self.events = {}, {}, {}, []
        for target in self.targets.values():
            archive, hashes = target.files
            archive.parent.mkdir(parents=True)
            self.write_bundle(archive, hashes)
        for name, effect in (("check_git", None), ("api", lambda *args: [deepcopy(list(self.records.values()))]),
                             ("output", self.output), ("run", self.run_command), ("verify_windows", None)):
            stack.enter_context(patch.object(rel, name, side_effect=effect))
        self.workflow = stack.enter_context(patch.object(rel, "windows_test", side_effect=self.windows_test))
        stack.enter_context(patch("builtins.print"))
        stack.enter_context(patch("subprocess.run", side_effect=AssertionError("Commande réelle interdite")))

    @staticmethod
    def write_bundle(archive, hashes, executable=b"binary", declared="TP85Tool", corrupt=False):
        with zipfile.ZipFile(archive, "w") as data:
            data.writestr("TP85 Tool.app/Contents/Info.plist", plistlib.dumps({
                "CFBundleShortVersionString": VERSION, "CFBundleVersion": BUILD,
                "CFBundleExecutable": declared}))
            if executable is not None:
                data.writestr("TP85 Tool.app/Contents/MacOS/TP85Tool", executable)
            data.writestr("TP85 Tool.app/Contents/Resources/test", b"resource-content")
        if corrupt:
            archive.write_bytes(archive.read_bytes().replace(b"resource-content", b"resource-CONTENT"))
        hashes.write_text(checksum(archive))

    def output(self, *args):
        if args == ("git", "rev-parse", "HEAD"):
            return COMMIT
        if args == ("git", "tag", "--list"):
            return "\n".join(self.tags)
        self.assertEqual(args[:4], ("git", "ls-remote", "--refs", "origin"))
        return self.tags[args[-1].split("/")[-1]] + " " + args[-1]

    def record(self, key, state):
        if state is None:
            return
        target = self.targets[key]
        item = self.records[key] = dict(id=key, tag_name=target.tag, name=target.title, body=target.notes,
                                         target_commitish=COMMIT, draft=state == "draft", prerelease=False,
                                         assets=[], html_url=f"https://github.com/{rel.REPO}/releases/tag/{target.tag}")
        if not item["draft"]:
            self.tags[target.tag] = COMMIT
        for path in target.files:
            url = f"https://github.com/{rel.REPO}/releases/download/{target.tag}/{path.name}"
            self.downloads[url] = path.read_bytes()
            item["assets"].append(dict(id=key + path.name, name=path.name, digest="sha256:" + digest(path),
                                       size=path.stat().st_size, browser_download_url=url, state="uploaded"))

    def run_command(self, *args, **kwargs):
        if args[0] == "curl":
            Path(args[-1]).write_bytes(self.downloads[args[-3]])
            return
        self.assertEqual(args[:2], ("gh", "release"))
        verb, tag = args[2:4]
        key = tag.split("-")[-1]
        target = self.targets[key]
        self.assertEqual(tag, target.tag)
        self.assertNotIn(tag, self.tags, "Mutation d’une release publique")
        self.events.append((verb, key))
        if verb == "create":
            self.assertNotIn(key, self.records)
            self.assertEqual(args[args.index("--target") + 1], COMMIT)
            self.assertEqual(kwargs["input"], target.notes)
            self.record(key, "draft")
            self.records[key]["assets"] = []
        elif verb == "upload":
            existing = {a["name"] for a in self.records[key]["assets"]}
            self.assertEqual(args[6:], tuple(path for path in target.files if path.name not in existing))
            self.record(key, "draft")
        else:
            self.assertEqual(verb, "edit")
            self.assertIn("--draft=false", args)
            self.assertIn("--latest" if key == "macos" else "--latest=false", args)
            self.records[key]["draft"] = False
            self.tags[tag] = COMMIT

    def windows_test(self, asset, commit):
        self.assertEqual(commit, COMMIT)
        self.assertTrue(self.records["windows"]["draft"])
        self.assertEqual(asset["name"], self.targets["windows"].files[0].name)
        self.assertTrue(all(len(item["assets"]) == 2 for item in self.records.values()))
        self.events.append(("test", "windows"))

    def publish(self):
        rel.publish(self.targets, VERSION, BUILD, COMMIT)

    def test_preflight_rejects_missing_public_assets_only(self):
        for state in ("draft", "public"):
            self.record("windows", state)
            item = self.records["windows"]
            both = item["assets"]
            for assets in (both, both[:1], both[1:], []):
                with self.subTest(state=state, count=len(assets)):
                    item["assets"] = assets
                    if state == "public" and len(assets) < 2:
                        with self.assertRaisesRegex(SystemExit, "incomplète"):
                            rel.inspect_targets(self.targets, VERSION, BUILD, COMMIT)
                    else:
                        found = rel.inspect_targets(self.targets, VERSION, BUILD, COMMIT)
                        self.assertEqual(found["windows"], item)
        self.assertFalse(self.events)

    def test_only_upload_missing_files(self):
        for index in (0, 1):
            with self.subTest(missing=index):
                self.tags.clear()
                self.events.clear()
                self.record("windows", "draft")
                self.record("macos", "draft")
                self.records["windows"]["assets"].pop(index)
                self.publish()
                self.assertEqual([event for event in self.events if event[0] == "upload"], [("upload", "windows")])

    def test_resume_rebuilds_apps_and_rechecks_original_archives(self):
        for key in self.targets:
            self.record(key, "draft")
        original = {p: p.read_bytes() for target in self.targets.values() for p in target.files}
        with patch.object(rel.platform, "system", return_value="Darwin"), \
                patch.object(rel, "application_version", return_value=(VERSION, BUILD)), \
                patch.object(rel, "notes_for", return_value="Notes macOS et Windows"), \
                patch.object(rel, "run") as run, patch.object(rel, "publish"), \
                patch("package.verify_mac") as mac, patch("package.verify_windows") as win, \
                patch.object(sys, "argv", ["release.py"]):
            rel.main()
        self.assertEqual([c.args for c in run.call_args_list], [
            ("./build.sh", "--universal"), ("./build-windows.sh",), ("./scripts/test-all.sh",)])
        mac.assert_called_once_with(self.targets["macos"].files[0], VERSION, BUILD)
        win.assert_called_once_with(self.targets["windows"].files[0], VERSION, BUILD)
        self.assertEqual(original, {p: p.read_bytes() for p in original})

    def test_refuse_draft_mismatch(self):
        for reason in ("digest", "missing", "corrupt"):
            with self.subTest(reason=reason):
                self.record("macos", "draft")
                archive, sums = self.targets["macos"].files
                if reason == "digest":
                    self.records["macos"]["assets"][0]["digest"] = "sha256:incorrect"
                elif reason == "missing":
                    sums.unlink()
                else:
                    archive.write_bytes(b"corrupt")
                with self.assertRaisesRegex(SystemExit, "v4.5.6-macos"):
                    self.publish()
                self.assertFalse(self.events)
                sums.write_text(checksum(archive))

    def test_concurrent_publication_during_upload(self):
        self.record("windows", "draft")
        self.records["windows"]["assets"].pop()
        def publish_elsewhere(*args, **kwargs):
            self.run_command(*args, **kwargs)
            self.records["windows"]["draft"] = False
            self.tags[self.targets["windows"].tag] = COMMIT

        with patch.object(rel, "run", side_effect=publish_elsewhere):
            with self.assertRaisesRegex(SystemExit, "Brouillon modifié"):
                self.publish()
        self.assertEqual(self.events, [("upload", "windows")])
        self.workflow.assert_not_called()

    def test_second_draft_changes_during_first_upload(self):
        for empty, change in product((False, True), ({"digest": "incorrect"}, {"state": "starter"})):
            with self.subTest(empty=empty, change=change):
                self.records.clear()
                self.events.clear()
                if empty:
                    self.record("macos", "draft")
                    self.records["macos"]["assets"].clear()

                def concurrent(*args, **kwargs):
                    self.run_command(*args, **kwargs)
                    if self.events[-1] == ("upload", "windows"):
                        self.record("macos", "draft")
                        self.records["macos"]["assets"].pop()
                        self.records["macos"]["assets"][0].update(change)

                with patch.object(rel, "run", side_effect=concurrent):
                    with self.assertRaisesRegex(SystemExit, "La release macos a changé"):
                        self.publish()
                self.assertEqual(self.events, [("create", "windows"), ("upload", "windows")])
        self.workflow.assert_not_called()

    def test_local_checksum_changes_during_first_upload(self):
        self.record("macos", "draft")
        self.records["macos"]["assets"].pop()

        def concurrent(*args, **kwargs):
            self.run_command(*args, **kwargs)
            if self.events[-1] == ("upload", "windows"):
                self.targets["macos"].files[1].write_bytes(b"changed")

        with patch.object(rel, "run", side_effect=concurrent):
            with self.assertRaisesRegex(SystemExit, "Vérifiez le brouillon v4.5.6-macos"):
                self.publish()
        self.assertNotIn(("upload", "macos"), self.events)
        self.workflow.assert_not_called()

    def test_resume_matrix(self):
        for win, mac in product((None, "draft", "public"), repeat=2):
            with self.subTest(windows=win, macos=mac):
                self.records.clear()
                self.tags.clear()
                self.events.clear()
                self.record("windows", win)
                self.record("macos", mac)
                self.publish()
                edits = [key for verb, key in self.events if verb == "edit"]
                self.assertEqual(edits, [k for k, s in (("windows", win), ("macos", mac)) if s != "public"])
                self.assertEqual(("test", "windows") in self.events, win != "public")
                self.assertEqual(len(self.tags), 2)

    def test_distinct_pairs_and_crosslinks(self):
        for key, target in self.targets.items():
            archive, hashes = target.files
            self.assertEqual(archive.parent, Path("dist/v4.5.6") / key)
            self.assertEqual(hashes.parent, archive.parent)
            self.assertEqual(hashes.read_text(), checksum(archive))
            other = "macos" if key == "windows" else "windows"
            self.assertIn("/releases/tag/" + self.targets[other].tag, target.notes.splitlines()[0])
            self.assertTrue(target.notes.endswith("Notes macOS et Windows"))

    def test_public_archive_can_differ_from_rebuild(self):
        self.record("windows", "public")
        self.targets["windows"].files[0].write_bytes(b"another build")
        self.publish()
        self.workflow.assert_not_called()

    def test_conflicts_before_upload(self):
        for field in ("target_commitish", "name", "body", "assets"):
            with self.subTest(field=field):
                self.record("macos", "public")
                self.records["macos"][field] = [] if field == "assets" else "unexpected"
                with self.assertRaises(SystemExit):
                    self.publish()
        self.record("macos", "public")
        self.tags[self.targets["macos"].tag] = "incorrect"
        with self.assertRaises(SystemExit):
            self.publish()
        self.records.clear()
        with self.assertRaises(SystemExit):
            self.publish()
        self.assertFalse(self.events)

    def test_verify_without_build_folder(self):
        before = set(Path.cwd().iterdir())
        self.record("macos", "public")
        rel.verify_public(self.targets["macos"], self.records["macos"], VERSION, BUILD)
        self.assertEqual(set(Path.cwd().iterdir()), before)
        self.assertFalse(Path(".build").exists())

    def test_verify_public_requires_exact_page_before_download(self):
        self.record("macos", "public")
        target = self.targets["macos"]
        item = self.records["macos"].copy()
        item.pop("html_url")
        with patch("builtins.print") as display:
            for url in (None, f"https://github.com/{rel.REPO}/releases/untagged/draft"):
                with self.subTest(url=url):
                    if url:
                        item["html_url"] = url
                    with self.assertRaisesRegex(SystemExit, "Page publique incorrecte"):
                        rel.verify_public(target, item, VERSION, BUILD)
            rel.run.assert_not_called()
            display.assert_not_called()
            rel.verify_public(target, self.records["macos"], VERSION, BUILD)
            display.assert_called_with(self.records["macos"]["html_url"], flush=True)

    def test_invalid_mac_manifest(self):
        archive = self.targets["macos"].files[0]
        for manifest in (plistlib.dumps([]), plistlib.dumps({})[:-15]):
            with self.subTest(manifest=manifest):
                with zipfile.ZipFile(archive, "w") as bundle:
                    bundle.writestr("TP85 Tool.app/Contents/Info.plist", manifest)
                with self.assertRaisesRegex(SystemExit, "Archive macOS publiée incomplète ou corrompue"):
                    rel.verify_mac_download(archive, VERSION, BUILD)

    def test_invalid_mac_compression(self):
        archive = self.targets["macos"].files[0]
        with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as bundle:
            bundle.writestr("entry", b"compressed content")
        # First DEFLATE block, just after the fixed ZIP header and ASCII name.
        data = bytearray(archive.read_bytes())
        data[30 + len("entry")] = 0x07  # reserved block type
        archive.write_bytes(data)
        with self.assertRaisesRegex(SystemExit, "Archive macOS publiée incomplète ou corrompue"):
            rel.verify_mac_download(archive, VERSION, BUILD)
        for error in (EOFError, RuntimeError, NotImplementedError):
            with self.subTest(error=error), patch.object(zipfile.ZipFile, "testzip", side_effect=error):
                with self.assertRaisesRegex(SystemExit, "Archive macOS publiée incomplète ou corrompue"):
                    rel.verify_mac_download(archive, VERSION, BUILD)

    def test_reject_invalid_public_bundle(self):
        target = self.targets["macos"]
        for options in ({"executable": None}, {"executable": b""}, {"declared": "Other"}, {"corrupt": True}):
            with self.subTest(options=options):
                self.write_bundle(*target.files, **options)
                self.record("macos", "public")
                with self.assertRaises(SystemExit):
                    rel.verify_public(target, self.records["macos"], VERSION, BUILD)

    def test_unknown_platform(self):
        self.record("macos", "public")
        target = replace(self.targets["macos"], tag=f"v{VERSION}-other")
        with self.assertRaisesRegex(SystemExit, "plateforme"):
            rel.verify_public(target, self.records["macos"], VERSION, BUILD)
        rel.run.assert_not_called()

    def test_public_links_and_counters(self):
        self.record("macos", "public")
        item = self.records["macos"]
        before = rel.fingerprint(item)
        item["assets"][0]["download_count"] = 100
        self.assertEqual(before, rel.fingerprint(item))
        page = item["html_url"]
        item["html_url"] = "https://example.invalid"
        with self.assertRaises(SystemExit):
            self.publish()
        item["html_url"] = page
        item["assets"][0]["browser_download_url"] = "https://example.invalid"
        with self.assertRaises(SystemExit):
            self.publish()
        self.assertFalse(self.events)

    def test_public_https_and_deadlines(self):
        self.record("windows", "public")
        rel.verify_public(self.targets["windows"], self.records["windows"], VERSION, BUILD)
        self.assertEqual(rel.run.call_count, 2)
        for call in rel.run.call_args_list:
            args = call.args
            self.assertEqual(args[0], "curl")
            for flag in ("--proto", "--proto-redir"):
                self.assertEqual(args[args.index(flag) + 1], "=https")
            for flag in ("--connect-timeout", "--max-time"):
                self.assertGreater(int(args[args.index(flag) + 1]), 0)

    def test_bad_public_hash(self):
        self.record("windows", "public")
        self.downloads[self.records["windows"]["assets"][1]["browser_download_url"]] = b"bad"
        with self.assertRaises(SystemExit):
            self.publish()
        self.assertFalse(self.events)

    def test_workflow_failure_and_replaced_asset(self):
        self.workflow.side_effect = SystemExit("test failed")
        with self.assertRaises(SystemExit):
            self.publish()
        self.assertTrue(all(item["draft"] for item in self.records.values()))
        self.workflow.side_effect = lambda *_: self.records["macos"]["assets"][0].update(id="changed")
        with self.assertRaises(SystemExit):
            self.publish()
        self.assertFalse(self.tags)

    def test_version_and_build(self):
        with patch("subprocess.check_output", return_value=plistlib.dumps({"CFBundleVersion": BUILD})):
            for tag in ("v4.5.5", "v4.5.5-windows", "v4.5.5-macos"):
                with self.assertRaises(SystemExit):
                    rel.check_version(VERSION, BUILD, [tag], set())
                rel.check_version(VERSION, "89", [tag], set())
            with self.assertRaises(SystemExit):
                rel.check_version(VERSION, "89", ["v4.5.6"], set())


if __name__ == "__main__":
    unittest.main()
