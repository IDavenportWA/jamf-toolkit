"""Tests for tools/ash-update-jamf.py against a fake GitHub and a fake Jamf Pro.

  python3 -m unittest discover -s Scripts/AgentSelfHeal/tests -v

No network, no credentials: the module's http() is replaced.
"""
import argparse
import hashlib
import importlib.util
import json
import os
import pathlib
import tempfile
import unittest
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("ash_update_jamf", HERE.parent / "tools" / "ash-update-jamf.py")
upd = importlib.util.module_from_spec(spec)
spec.loader.exec_module(upd)

JAMF = "https://contoso.jamfcloud.com"


def script(v, extra=""):
    return f'#!/bin/zsh\n# A.S.H.\nASH_VERSION="{v}"\necho run\n{extra}'


def asset(name, body, digest=True):
    a = {"name": name, "browser_download_url": f"https://github.com/dl/{name}"}
    if digest is True:
        a["digest"] = "sha256:" + hashlib.sha256(body.encode()).hexdigest()
    elif digest:
        a["digest"] = digest
    return a


class Fake:
    """GitHub releases plus a Jamf Pro with one script, recording every call."""

    def __init__(self, releases, files, jamf_scripts):
        self.releases, self.files, self.scripts = releases, files, jamf_scripts
        self.calls = []

    def __call__(self, method, url, headers=None, data=None, timeout=60):
        self.calls.append((method, url, data))
        if url.startswith("https://api.github.com/repos/"):
            return 200, json.dumps(self.releases).encode()
        if url.startswith("https://github.com/dl/"):
            return 200, self.files[url.rsplit("/", 1)[1]].encode()
        if url == f"{JAMF}/api/oauth/token":
            return 200, b'{"access_token": "t", "expires_in": 1200}'
        if url.startswith(f"{JAMF}/api/v1/scripts?"):
            return 200, json.dumps({"totalCount": len(self.scripts),
                                    "results": [{"id": s["id"], "name": s["name"]} for s in self.scripts]}).encode()
        if url.startswith(f"{JAMF}/api/v1/scripts/"):
            sid = url.rsplit("/", 1)[1]
            s = next(s for s in self.scripts if s["id"] == sid)
            if method == "PUT":
                s.update(json.loads(data))
                return 200, b"{}"
            return 200, json.dumps(s).encode()
        return 404, b""

    def puts(self):
        return [c for c in self.calls if c[0] == "PUT"]


def release(v, body, **kw):
    return {"tag_name": f"ash-v{v}", "html_url": f"https://github.com/r/ash-v{v}",
            "assets": [asset(f"AgentSelfHeal-{v}.sh", body, **kw)]}


def args(**kw):
    base = dict(apply=False, version=None, script_id=None, script_name=None, diff=False,
                download_only=None, backup_dir=".", allow_downgrade=False, allow_no_digest=False,
                repo=upd.REPO)
    base.update(kw)
    return argparse.Namespace(**base)


class UpdaterTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        env = {"JAMF_URL": JAMF, "JAMF_CLIENT_ID": "id", "JAMF_CLIENT_SECRET": "secret"}
        p = mock.patch.dict(os.environ, env)
        p.start()
        self.addCleanup(p.stop)
        self.new = script("1.6.0")
        self.fake = Fake(
            releases=[release("1.6.0", self.new), release("1.5.0", script("1.5.0")),
                      {"tag_name": "v1.0.0", "assets": []},                       # not A.S.H.
                      {"tag_name": "ash-v1.7.0", "draft": True, "assets": []}],   # not published
            files={"AgentSelfHeal-1.6.0.sh": self.new, "AgentSelfHeal-1.5.0.sh": script("1.5.0")},
            jamf_scripts=[{"id": "7", "name": "AgentSelfHeal 1.5.0", "priority": "AFTER",
                           "scriptContents": script("1.5.0")}])
        p = mock.patch.object(upd, "http", self.fake)
        p.start()
        self.addCleanup(p.stop)
        self.out = []

    def run_update(self, **kw):
        kw.setdefault("backup_dir", self.tmp.name)
        return upd.update(args(**kw), out=self.out.append)

    def test_dry_run_changes_nothing(self):
        self.assertEqual(self.run_update(), 0)
        self.assertEqual(self.fake.puts(), [])
        self.assertIn("Change: 1.5.0 -> 1.6.0", "\n".join(self.out))
        self.assertIn("Dry run", self.out[-1])

    def test_apply_updates_contents_and_version_in_name(self):
        self.assertEqual(self.run_update(apply=True), 0)
        self.assertEqual(len(self.fake.puts()), 1)
        s = self.fake.scripts[0]
        self.assertEqual(s["scriptContents"], self.new)
        self.assertEqual(s["name"], "AgentSelfHeal 1.6.0")
        self.assertEqual(s["priority"], "AFTER")          # the rest of the script kept

    def test_apply_saves_a_root_only_backup_first(self):
        self.run_update(apply=True)
        backups = list(pathlib.Path(self.tmp.name).glob("ash-backup-1.5.0-*.sh"))
        self.assertEqual(len(backups), 1)
        self.assertEqual(backups[0].read_text(), script("1.5.0"))
        self.assertEqual(backups[0].stat().st_mode & 0o777, 0o600)

    def test_newest_published_release_wins(self):
        v, _ = upd.find_release(upd.REPO)
        self.assertEqual(v, "1.6.0")                      # not the 1.7.0 draft, not v1.0.0

    def test_checksum_mismatch_is_refused(self):
        self.fake.releases[0] = release("1.6.0", self.new, digest="sha256:" + "0" * 64)
        with self.assertRaisesRegex(upd.UpdateError, "doesn't match"):
            self.run_update(apply=True)
        self.assertEqual(self.fake.puts(), [])

    def test_no_checksum_needs_a_flag(self):
        self.fake.releases[0] = release("1.6.0", self.new, digest=False)
        with self.assertRaisesRegex(upd.UpdateError, "no checksum"):
            self.run_update()
        self.assertEqual(self.run_update(allow_no_digest=True), 0)

    def test_version_inside_must_match_the_tag(self):
        bad = script("1.5.9")
        self.fake.releases[0] = release("1.6.0", bad)
        self.fake.files["AgentSelfHeal-1.6.0.sh"] = bad
        with self.assertRaisesRegex(upd.UpdateError, "says ASH_VERSION 1.5.9"):
            self.run_update()

    def test_downgrade_needs_a_flag(self):
        with self.assertRaisesRegex(upd.UpdateError, "newer than 1.5.0"):
            self.fake.scripts[0]["scriptContents"] = script("1.6.0")
            self.run_update(version="1.5.0", apply=True)
        self.assertEqual(self.fake.puts(), [])
        self.assertEqual(self.run_update(version="1.5.0", apply=True, allow_downgrade=True), 0)

    def test_already_up_to_date(self):
        self.fake.scripts[0]["scriptContents"] = self.new
        self.assertEqual(self.run_update(apply=True), 0)
        self.assertEqual(self.fake.puts(), [])
        self.assertIn("Already up to date", self.out[-1])

    def test_two_matching_scripts_need_an_id(self):
        self.fake.scripts.append({"id": "9", "name": "AgentSelfHeal test", "scriptContents": ""})
        with self.assertRaisesRegex(upd.UpdateError, "found 2"):
            self.run_update()
        self.assertEqual(self.run_update(script_id=7), 0)

    def test_download_only_needs_no_jamf(self):
        os.environ.pop("JAMF_URL")
        self.assertEqual(self.run_update(download_only=self.tmp.name), 0)
        self.assertEqual((pathlib.Path(self.tmp.name) / "AgentSelfHeal-1.6.0.sh").read_text(), self.new)

    def test_jamf_url_must_be_https(self):
        os.environ["JAMF_URL"] = "http://contoso.jamfcloud.com"
        with self.assertRaisesRegex(upd.UpdateError, "https"):
            self.run_update()


if __name__ == "__main__":
    unittest.main()
