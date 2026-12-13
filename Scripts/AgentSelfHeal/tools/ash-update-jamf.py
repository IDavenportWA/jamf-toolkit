#!/usr/bin/env python3
"""ash-update-jamf: update the A.S.H. script in Jamf Pro to the latest release.

Run on an admin's Mac, not on the fleet. It finds the newest A.S.H. release on
GitHub, downloads the script and checks it against the SHA-256 GitHub records
for the release file, compares it with the copy in Jamf Pro, and with --apply
replaces the script in Jamf. Jamf then delivers it to every Mac the policy is
scoped to. Without --apply nothing in Jamf changes.

  ash-update-jamf.py                         # dry run: what would change
  ash-update-jamf.py --apply                 # update the script in Jamf Pro
  ash-update-jamf.py --version 1.6.0         # a specific release, not the newest
  ash-update-jamf.py --download-only DIR     # just fetch and verify, no Jamf

Jamf Pro: an API Role and Client with Read Scripts and Update Scripts, in
JAMF_URL, JAMF_CLIENT_ID and JAMF_CLIENT_SECRET (the environment or a .env
file in the working directory). The script in Jamf is found by --script-id,
or by --script-name (default: the one whose name starts with AgentSelfHeal).
A version in its name ("AgentSelfHeal 1.5.0") is updated too.

Before an update the current script is saved next to you as
ash-backup-<old version>-<time>.sh, so it can be pasted back. Python 3.8+,
standard library only.
"""
import argparse
import datetime
import difflib
import hashlib
import json
import os
import pathlib
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

REPO = "IDavenportWA/jamf-toolkit"
VERSION_RE = re.compile(r'^ASH_VERSION="([0-9]+\.[0-9]+\.[0-9]+)"$', re.M)
NAME_VERSION_RE = re.compile(r"\b[0-9]+\.[0-9]+\.[0-9]+\b")


class UpdateError(Exception):
    """Something we won't do, or couldn't: printed without a traceback."""


def http(method, url, headers=None, data=None, timeout=60):
    """One HTTP request; returns (status, body bytes). Tests replace this."""
    req = urllib.request.Request(url, data=data, method=method, headers=headers or {})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as err:
        return err.code, err.read()


def get_json(url, headers=None):
    status, body = http("GET", url, headers)
    if status != 200:
        raise UpdateError(f"GET {url} returned HTTP {status}")
    return json.loads(body)


def version_key(v):
    return tuple(int(x) for x in v.split("."))


# --- GitHub ------------------------------------------------------------------

def find_release(repo, version=None):
    """The newest published A.S.H. release (ash-v* tag), or the one asked for."""
    gh = {"Accept": "application/vnd.github+json", "User-Agent": "ash-update-jamf"}
    releases = get_json(f"https://api.github.com/repos/{repo}/releases?per_page=50", gh)
    found = []
    for rel in releases:
        tag = rel.get("tag_name", "")
        if not tag.startswith("ash-v") or rel.get("draft") or rel.get("prerelease"):
            continue
        v = tag[len("ash-v"):]
        if re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", v):
            found.append((version_key(v), v, rel))
    if version:
        found = [f for f in found if f[1] == version]
        if not found:
            raise UpdateError(f"no published A.S.H. release {version} in {repo}")
    if not found:
        raise UpdateError(f"no published A.S.H. releases in {repo}")
    _, v, rel = max(found)
    return v, rel


def download_script(v, rel, allow_no_digest=False):
    """The release's script, checked against GitHub's SHA-256 for that file."""
    names = [f"AgentSelfHeal-{v}.sh", "AgentSelfHeal.sh"]   # 1.5.0 and older: no version in the name
    assets = {a.get("name"): a for a in rel.get("assets", [])}
    asset = next((assets[n] for n in names if n in assets), None)
    if not asset:
        raise UpdateError(f"release ash-v{v} has no {names[0]}")
    status, body = http("GET", asset["browser_download_url"], {"User-Agent": "ash-update-jamf"})
    if status != 200:
        raise UpdateError(f"download of {asset['name']} returned HTTP {status}")
    sha = hashlib.sha256(body).hexdigest()
    digest = asset.get("digest") or ""
    if digest:
        if digest != f"sha256:{sha}":
            raise UpdateError(f"{asset['name']} doesn't match GitHub's checksum "
                              f"({digest}, downloaded sha256:{sha}). Not using it.")
    elif not allow_no_digest:
        raise UpdateError(f"GitHub lists no checksum for {asset['name']}; "
                          f"its sha256 is {sha}. Check it, then use --allow-no-digest.")
    text = body.decode("utf-8")
    if not text.startswith("#!/bin/zsh"):
        raise UpdateError(f"{asset['name']} isn't a zsh script")
    m = VERSION_RE.search(text)
    if not m or m.group(1) != v:
        raise UpdateError(f"{asset['name']} says ASH_VERSION {m.group(1) if m else '(none)'}, "
                          f"not {v}")
    return asset["name"], text, sha


# --- Jamf Pro ----------------------------------------------------------------

class Jamf:
    def __init__(self, url, client_id, client_secret):
        self.url = url.rstrip("/")
        if not self.url.startswith("https://"):
            raise UpdateError("JAMF_URL must start with https://")
        form = urllib.parse.urlencode({"grant_type": "client_credentials", "client_id": client_id,
                                       "client_secret": client_secret}).encode()
        status, body = http("POST", f"{self.url}/api/oauth/token",
                            {"Content-Type": "application/x-www-form-urlencoded"}, form)
        if status != 200:
            raise UpdateError(f"Jamf Pro sign-in failed (HTTP {status}): check the API client")
        self.headers = {"Authorization": f"Bearer {json.loads(body)['access_token']}",
                        "Accept": "application/json"}

    def find_script(self, script_id=None, name=None):
        if script_id:
            return get_json(f"{self.url}/api/v1/scripts/{int(script_id)}", self.headers)
        rsql = f'name=="{name}"' if name else 'name=="AgentSelfHeal*"'
        q = urllib.parse.urlencode({"page": 0, "page-size": 100, "filter": rsql})
        results = get_json(f"{self.url}/api/v1/scripts?{q}", self.headers).get("results", [])
        if len(results) != 1:
            names = ", ".join(f"{r.get('id')}: {r.get('name')}" for r in results) or "none"
            raise UpdateError(f"expected one A.S.H. script in Jamf Pro, found {len(results)} "
                              f"({names}). Use --script-id.")
        return get_json(f"{self.url}/api/v1/scripts/{int(results[0]['id'])}", self.headers)

    def put_script(self, script):
        status, body = http("PUT", f"{self.url}/api/v1/scripts/{int(script['id'])}",
                            {**self.headers, "Content-Type": "application/json"},
                            json.dumps(script).encode())
        if status not in (200, 201):
            raise UpdateError(f"Jamf Pro refused the update (HTTP {status}): {body[:200]!r}")


def load_env(path=".env"):
    """KEY=value lines from .env, without overriding the real environment."""
    p = pathlib.Path(path)
    if p.is_file():
        for line in p.read_text().splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                os.environ.setdefault(k.strip(), v.strip().strip('"').strip("'"))


# --- main ----------------------------------------------------------------------

def update(args, out=print):
    v, rel = find_release(args.repo, args.version)
    asset, text, sha = download_script(v, rel, args.allow_no_digest)
    out(f"Latest A.S.H.: {v} ({asset}, sha256 {sha[:16]}..., checksum OK)")

    if args.download_only:
        dest = pathlib.Path(args.download_only) / f"AgentSelfHeal-{v}.sh"
        dest.write_text(text)
        out(f"Saved {dest}")
        return 0

    for k in ("JAMF_URL", "JAMF_CLIENT_ID", "JAMF_CLIENT_SECRET"):
        if not os.environ.get(k):
            raise UpdateError(f"{k} is not set (environment or .env)")
    jamf = Jamf(os.environ["JAMF_URL"], os.environ["JAMF_CLIENT_ID"], os.environ["JAMF_CLIENT_SECRET"])
    script = jamf.find_script(args.script_id, args.script_name)
    current = script.get("scriptContents") or ""
    m = VERSION_RE.search(current)
    have = m.group(1) if m else None
    out(f"In Jamf Pro: \"{script.get('name')}\" (id {script.get('id')}), "
        f"A.S.H. {have or 'version unknown'}")

    if current == text:
        out("Already up to date. Nothing to do.")
        return 0
    if have and version_key(have) > version_key(v) and not args.allow_downgrade:
        raise UpdateError(f"Jamf has {have}, newer than {v}. Use --allow-downgrade to go back.")

    diff = list(difflib.unified_diff(current.splitlines(), text.splitlines(),
                                     f"jamf/{have or 'current'}", f"github/{v}", lineterm="", n=1))
    added = sum(1 for d in diff if d.startswith("+") and not d.startswith("+++"))
    removed = sum(1 for d in diff if d.startswith("-") and not d.startswith("---"))
    out(f"Change: {have or 'unknown'} -> {v}, +{added} / -{removed} lines")
    if args.diff:
        out("\n".join(diff))
    out(f"Release notes: {rel.get('html_url', '')}")

    new = dict(script)
    new["scriptContents"] = text
    name = script.get("name") or ""
    if NAME_VERSION_RE.search(name):
        new["name"] = NAME_VERSION_RE.sub(v, name, count=1)
        out(f"Name: \"{name}\" -> \"{new['name']}\"")

    if not args.apply:
        out("Dry run: nothing in Jamf Pro changed. Re-run with --apply to update it.")
        return 0

    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    backup = pathlib.Path(args.backup_dir) / f"ash-backup-{have or 'unknown'}-{stamp}.sh"
    backup.write_text(current)
    os.chmod(backup, 0o600)
    out(f"Saved the current script to {backup}")
    jamf.put_script(new)
    out(f"Updated \"{new.get('name')}\" in Jamf Pro to A.S.H. {v}. "
        f"Macs get it the next time the policy runs.")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--apply", action="store_true", help="update the script in Jamf Pro (default: dry run)")
    ap.add_argument("--version", metavar="X.Y.Z", help="this release instead of the newest")
    ap.add_argument("--script-id", type=int, help="the script's id in Jamf Pro")
    ap.add_argument("--script-name", help="the script's exact name in Jamf Pro")
    ap.add_argument("--diff", action="store_true", help="print the full diff")
    ap.add_argument("--download-only", metavar="DIR", help="fetch and verify only; no Jamf Pro")
    ap.add_argument("--backup-dir", default=".", metavar="DIR", help="where the backup goes (default: here)")
    ap.add_argument("--allow-downgrade", action="store_true", help="allow an older version than Jamf has")
    ap.add_argument("--allow-no-digest", action="store_true", help="accept a release file with no GitHub checksum")
    ap.add_argument("--repo", default=REPO, help=f"GitHub repo with the releases (default {REPO})")
    args = ap.parse_args(argv)
    load_env()
    try:
        return update(args)
    except UpdateError as err:
        print(f"ash-update-jamf: {err}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
