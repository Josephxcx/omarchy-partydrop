#!/usr/bin/env python3
"""List existing movie and show subfolders for joseph.copyparty."""

import argparse
import configparser
import json
import os
import subprocess
import sys
import urllib.parse
import urllib.request

MAX_DIRS = 500
MAX_NAME_LEN = 200
MAX_HTTP_BYTES = 1024 * 1024


def sanitize_dir_name(raw: str) -> str:
    name = str(raw or "").strip().rstrip("/")
    if not name or name in (".", "..", "lost+found") or name.startswith("."):
        return ""
    if "/" in name or "\\" in name or len(name) > MAX_NAME_LEN:
        return ""
    return name


def list_from_mount(mount_root: str, subpath: str) -> list[str] | None:
    base = os.path.expanduser(mount_root)
    target = os.path.join(base, subpath.strip("/")) if subpath.strip("/") else base
    if not os.path.isdir(target):
        return None
    names = []
    try:
        with os.scandir(target) as it:
            for entry in it:
                if len(names) >= MAX_DIRS:
                    break
                if entry.is_dir(follow_symlinks=False):
                    clean = sanitize_dir_name(entry.name)
                    if clean:
                        names.append(clean)
    except OSError:
        return None
    names.sort(key=str.lower)
    return names


def reveal_password(remote_name: str) -> str:
    if os.environ.get("U2C_PW"):
        return os.environ["U2C_PW"]
    if not remote_name:
        return ""
    conf_path = os.path.expanduser("~/.config/rclone/rclone.conf")
    if not os.path.isfile(conf_path):
        return ""
    cp = configparser.ConfigParser()
    cp.read(conf_path, encoding="utf-8")
    if remote_name not in cp:
        return ""
    obscured = cp[remote_name].get("pass", "").strip()
    if not obscured:
        return ""
    try:
        return subprocess.check_output(["rclone", "reveal", obscured], text=True, timeout=4).strip()
    except Exception:
        return ""


def list_from_copyparty(server_url: str, subpath: str, password: str) -> list[str]:
    base = server_url.rstrip("/")
    if not base.startswith("https://"):
        return []
    seg = "/".join(urllib.parse.quote(p, safe="") for p in subpath.strip("/").split("/") if p)
    url = f"{base}/{seg}/?ls" if seg else f"{base}/?ls"
    headers = {"Accept": "application/json"}
    if password:
        headers["PW"] = password
    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=5) as resp:
            if resp.status >= 400:
                return []
            raw = resp.read(MAX_HTTP_BYTES + 1)
            if len(raw) > MAX_HTTP_BYTES:
                return []
            data = json.loads(raw.decode("utf-8", errors="replace"))
    except Exception:
        return []

    dirs_raw = data.get("dirs") if isinstance(data, dict) else None
    if not isinstance(dirs_raw, list):
        return []

    names = []
    for item in dirs_raw:
        if len(names) >= MAX_DIRS:
            break
        if not isinstance(item, dict):
            continue
        href = str(item.get("href", "")).split("?")[0].rstrip("/")
        decoded = urllib.parse.unquote(href)
        clean = sanitize_dir_name(decoded)
        if clean:
            names.append(clean)
    names.sort(key=str.lower)
    return names


def main() -> int:
    parser = argparse.ArgumentParser(description="List copyparty movies and shows folders")
    parser.add_argument("--mount-root", default="~/Media/copyparty")
    parser.add_argument("--server-url", default="https://files.josephxcx.duckdns.org")
    parser.add_argument("--movies-path", default="movies")
    parser.add_argument("--shows-path", default="shows")
    parser.add_argument("--rclone-remote", default="OCIMedia-dav")
    args = parser.parse_args()

    pw = None
    out = {"ok": True, "movies": [], "shows": []}
    for key, sub in (("movies", args.movies_path), ("shows", args.shows_path)):
        dirs = list_from_mount(args.mount_root, sub)
        if dirs is None:
            if pw is None:
                pw = reveal_password(args.rclone_remote)
            dirs = list_from_copyparty(args.server_url, sub, pw)
        out[key] = dirs

    sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
    sys.stdout.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
