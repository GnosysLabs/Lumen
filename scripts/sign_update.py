#!/usr/bin/env python3
"""Sign a Lumen release for the built-in updater (design: src/lumen/update.py).

    scripts/sign_update.py keygen     make the update key once: private half into
                                      the login Keychain, public half printed for
                                      src/lumen/update_keys.json
    scripts/sign_update.py sign       after scripts/build_dmg.sh: write
                                      dist/lumen-update.json and its .sig

The private key never goes into the repo or onto GitHub: a hijacked GitHub
account alone cannot ship an update. It lives in the login Keychain as the
generic password "Lumen update signing key" (account "lumen"), or in a file
named by LUMEN_UPDATE_KEY_FILE (base64 of the raw 32-byte Ed25519 key).
Lose it and no installed Lumen can verify a new release: keep a backup.

`sign` checks its own output the way the app will: the signature against
src/lumen/update_keys.json, and the manifest with the app's own parser.
Run with the repo's .venv python (it has cryptography).
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from lumen import update  # noqa: E402

SERVICE = "Lumen update signing key"
ACCOUNT = "lumen"
REPO = update.FEED_REPO
MAC_ASSET = "Lumen-macOS.dmg"


def _private_key() -> bytes:
    path = os.environ.get("LUMEN_UPDATE_KEY_FILE")
    if path:
        text = Path(path).read_text()
    else:
        r = subprocess.run(
            ["/usr/bin/security", "find-generic-password", "-a", ACCOUNT, "-s", SERVICE, "-w"],
            capture_output=True,
            text=True,
        )
        if r.returncode != 0:
            sys.exit(f'error: no "{SERVICE}" in the login Keychain (scripts/sign_update.py keygen makes one)')
        text = r.stdout
    raw = base64.b64decode(text.strip(), validate=True)
    if len(raw) != 32:
        sys.exit("error: the update key is not a raw 32-byte Ed25519 private key")
    return raw


def cmd_keygen(args) -> int:
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

    exists = subprocess.run(
        ["/usr/bin/security", "find-generic-password", "-a", ACCOUNT, "-s", SERVICE], capture_output=True
    )
    if exists.returncode == 0:
        sys.exit(f'error: "{SERVICE}" already exists in the login Keychain; not replacing it')
    k = Ed25519PrivateKey.generate()
    raw = serialization.Encoding.Raw
    priv = base64.b64encode(k.private_bytes(raw, serialization.PrivateFormat.Raw, serialization.NoEncryption()))
    pub = base64.b64encode(k.public_key().public_bytes(raw, serialization.PublicFormat.Raw)).decode()
    # Through `security -i` on stdin, so the key is never in a process's arguments.
    cmd = f'add-generic-password -a {ACCOUNT} -s "{SERVICE}" -D "Ed25519 key" -w {priv.decode()}\n'
    r = subprocess.run(["/usr/bin/security", "-i"], input=cmd, text=True, capture_output=True)
    if r.returncode != 0 or "error" in (r.stdout + r.stderr).lower():
        sys.exit("error: could not store the key in the login Keychain")
    print(json.dumps({"schema": 1, "keys": [{"id": args.id, "ed25519": pub}]}, indent=2))
    return 0


def _plist_version() -> str:
    with open(ROOT / "app/Resources/Lumen-Info.plist", "rb") as fh:
        return plistlib.load(fh)["CFBundleShortVersionString"]


def _team_id(dmg: Path) -> str:
    r = subprocess.run(["/usr/bin/codesign", "-dv", str(dmg)], capture_output=True, text=True)
    m = re.search(r"^TeamIdentifier=([A-Z0-9]{10})$", r.stderr, re.M)
    if not m:
        sys.exit(f"error: {dmg} is not Developer ID signed (no TeamIdentifier); build it with LUMEN_SIGN_ID")
    return m.group(1)


def cmd_sign(args) -> int:
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

    dmg = Path(args.dmg)
    version = args.version or _plist_version()
    data = dmg.read_bytes()
    manifest = {
        "schema": 1,
        "version": version,
        "tag": f"v{version}",
        "published": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "notes_url": f"https://github.com/{REPO}/releases/tag/v{version}",
        "assets": {
            "macos-arm64": {
                "name": MAC_ASSET,
                "sha256": hashlib.sha256(data).hexdigest(),
                "size": len(data),
                "team_id": _team_id(dmg),
            }
        },
    }
    body = (json.dumps(manifest, indent=2) + "\n").encode()
    sig = base64.b64encode(Ed25519PrivateKey.from_private_bytes(_private_key()).sign(body)) + b"\n"

    # Check it as the app will, with the public key this build ships.
    keys = update.load_keys()
    if not keys:
        sys.exit("error: src/lumen/update_keys.json has no key, so no installed Lumen could verify this")
    update.verify_signature(body, sig, keys)
    m = update.parse_manifest(body)

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    (out / update.MANIFEST_NAME).write_bytes(body)
    (out / update.SIGNATURE_NAME).write_bytes(sig)
    a = m.assets["macos-arm64"]
    print(f"signed {update.MANIFEST_NAME} for Lumen {m.version}: {a.name}, {a.size} bytes, team {a.team_id}")
    print(f"  {out / update.MANIFEST_NAME}\n  {out / update.SIGNATURE_NAME}")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    k = sub.add_parser("keygen", help="make the update key (once)")
    k.add_argument("--id", default=datetime.now(timezone.utc).strftime("%Y-%m"), help="key id in update_keys.json")
    k.set_defaults(func=cmd_keygen)
    s = sub.add_parser("sign", help="sign dist/Lumen.dmg's manifest")
    s.add_argument("--dmg", default=str(ROOT / "dist/Lumen.dmg"))
    s.add_argument("--version", help="default: CFBundleShortVersionString of app/Resources/Lumen-Info.plist")
    s.add_argument("--out", default=str(ROOT / "dist"))
    s.set_defaults(func=cmd_sign)
    args = ap.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
