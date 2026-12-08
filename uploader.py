#!/usr/bin/env python3
"""Queue-job wrapper around u2c.py with rclone auth and JSON progress output."""

import argparse
import collections
import configparser
import datetime
import json
import os
import posixpath
import re
import shutil
import signal
import stat
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

PLUGIN_DIR = os.path.dirname(os.path.abspath(__file__))
if PLUGIN_DIR not in sys.path:
    sys.path.insert(0, PLUGIN_DIR)

import u2c  # noqa: E402

ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
MAX_LS_BYTES = 8 * 1024 * 1024
MAX_LS_ENTRIES = 50000
VERIFY_TIMEOUT_SEC = 10
TRASH_TIMEOUT_SEC = 60


def emit(event: dict) -> None:
    try:
        sys.stdout.write(json.dumps(event, ensure_ascii=False) + "\n")
        sys.stdout.flush()
    except BrokenPipeError:
        pass


def strip_ansi(text: str) -> str:
    return ANSI_RE.sub("", text).replace("\r", " ").strip()


def reveal_rclone_password(remote_name: str) -> str:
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
        return subprocess.check_output(
            ["rclone", "reveal", obscured],
            text=True,
            timeout=5,
        ).strip()
    except Exception:
        return ""


def _walk_dir_files(root_dir: str, root_name: str) -> list[tuple[str, str, int, str]]:
    """Collect (rel_dir_posix, filename, size, abs_path) matching u2c.walkdir."""
    items: list[tuple[str, str, int, str]] = []
    seen_dirs: set[tuple[int, int]] = set()

    def visit(cur_dir: str, rel_dir: str) -> None:
        try:
            dir_st = os.stat(cur_dir)
        except OSError as exc:
            raise OSError(f"Cannot access folder {cur_dir}: {exc}") from exc
        dev_ino = (dir_st.st_dev, dir_st.st_ino)
        if dev_ino in seen_dirs:
            return
        seen_dirs.add(dev_ino)

        with os.scandir(cur_dir) as it:
            entries = sorted(it, key=lambda e: e.name)
        for entry in entries:
            fp = entry.path
            try:
                st = os.stat(fp)
            except OSError as exc:
                raise OSError(f"Cannot access file {fp}: {exc}") from exc
            if stat.S_ISDIR(st.st_mode):
                sub_rel = posixpath.join(rel_dir, entry.name) if rel_dir else entry.name
                visit(fp, sub_rel)
            elif stat.S_ISREG(st.st_mode):
                items.append((rel_dir, entry.name, int(st.st_size), fp))
            else:
                raise ValueError(f"Unsupported irregular file type: {fp}")

    visit(root_dir, root_name)
    return items


def normalize_paths(raw_paths: list[str]) -> tuple[list[str], int, int, list[tuple[str, str, int, str]]]:
    cleaned: list[str] = []
    total_files = 0
    total_bytes = 0
    expected_files: list[tuple[str, str, int, str]] = []

    for raw in raw_paths:
        p = os.path.abspath(os.path.expanduser(raw))
        # Ensure folders do NOT keep a trailing slash, so u2c.py preserves
        # the selected folder name at the destination instead of flattening it.
        if len(p) > 1:
            p = p.rstrip("/")
        if not os.path.exists(p):
            raise FileNotFoundError(f"Path not found: {p}")
        cleaned.append(p)

        if os.path.isfile(p):
            st = os.stat(p)
            fname = os.path.basename(os.path.realpath(p))
            sz = int(st.st_size)
            total_files += 1
            total_bytes += sz
            expected_files.append(("", fname, sz, p))
        elif os.path.isdir(p):
            dir_name = os.path.basename(os.path.realpath(p))
            dir_items = _walk_dir_files(p, dir_name)
            for rel_dir, fname, sz, fp in dir_items:
                total_files += 1
                total_bytes += sz
                expected_files.append((rel_dir, fname, sz, fp))
        else:
            raise ValueError(f"Unsupported path type: {p}")

    return cleaned, total_files, total_bytes, expected_files


class _SameOriginRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Disallow redirects across scheme or host so PW credentials never leak."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        old_p = urllib.parse.urlsplit(req.full_url)
        new_p = urllib.parse.urlsplit(urllib.parse.urljoin(req.full_url, newurl))
        if new_p.scheme != old_p.scheme or new_p.netloc != old_p.netloc:
            raise urllib.error.HTTPError(
                newurl, code, f"Blocked cross-origin redirect to {new_p.netloc}", headers, fp
            )
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _fetch_ls_json(url: str, password: str, opener=None) -> dict:
    headers = {"Accept": "application/json"}
    if password:
        headers["PW"] = password
    req = urllib.request.Request(url, headers=headers)
    if opener is None:
        opener = urllib.request.build_opener(_SameOriginRedirectHandler())
    with opener.open(req, timeout=VERIFY_TIMEOUT_SEC) as resp:
        status = getattr(resp, "status", 200)
        if status >= 400:
            raise RuntimeError(f"Server returned HTTP {status} during verification")
        raw = resp.read(MAX_LS_BYTES + 1)
        if len(raw) > MAX_LS_BYTES:
            raise RuntimeError("Server listing exceeded size limit during verification")
    data = json.loads(raw.decode("utf-8", errors="replace"))
    if not isinstance(data, dict):
        raise RuntimeError("Invalid JSON response during verification")
    return data


def _build_ls_url(dest_url: str, rel_dir: str) -> str:
    base = dest_url.rstrip("/")
    if not base.startswith("https://"):
        raise ValueError("Server verification requires HTTPS")
    if rel_dir:
        segs = "/".join(urllib.parse.quote(part, safe="") for part in rel_dir.split("/") if part)
        return f"{base}/{segs}/?ls&lt&dots"
    return f"{base}/?ls&lt&dots"


def verify_remote_files(
    dest_url: str,
    expected_files: list[tuple[str, str, int, str]],
    password: str,
    fetch_fn=None,
) -> None:
    """Verify every expected file exists on Copyparty with an exact byte-size match."""
    if not expected_files:
        raise ValueError("No expected files to verify")

    by_dir: dict[str, list[tuple[str, int]]] = collections.defaultdict(list)
    seen_targets: set[tuple[str, str]] = set()
    for rel_dir, fname, size, _ in expected_files:
        key = (rel_dir, fname)
        if key in seen_targets:
            raise ValueError(f"Duplicate destination filename in batch: {posixpath.join(rel_dir, fname)}")
        seen_targets.add(key)
        by_dir[rel_dir].append((fname, size))

    fetcher = fetch_fn or _fetch_ls_json

    for rel_dir, entries in by_dir.items():
        ls_url = _build_ls_url(dest_url, rel_dir)
        data = fetcher(ls_url, password)
        files_raw = data.get("files") if isinstance(data, dict) else None
        if not isinstance(files_raw, list):
            raise RuntimeError(f"Server listing missing files array for {rel_dir or '/'}")
        if len(files_raw) > MAX_LS_ENTRIES:
            raise RuntimeError(f"Server listing exceeded {MAX_LS_ENTRIES} entries")

        remote_sizes: dict[str, int] = {}
        for item in files_raw:
            if not isinstance(item, dict):
                continue
            href = str(item.get("href", "")).split("?")[0].rstrip("/")
            rname = urllib.parse.unquote(href)
            rsz = item.get("sz")
            if rname and isinstance(rsz, int) and not isinstance(rsz, bool) and rsz >= 0:
                remote_sizes[rname] = rsz

        for fname, expected_sz in entries:
            if fname not in remote_sizes:
                raise RuntimeError(f"Missing on server: {posixpath.join(rel_dir, fname)}")
            if remote_sizes[fname] != expected_sz:
                raise RuntimeError(
                    f"Size mismatch on server for {fname} ({remote_sizes[fname]} != {expected_sz})"
                )


def _is_same_or_ancestor(candidate: str, protected: str) -> bool:
    try:
        common = os.path.commonpath([candidate, protected])
    except ValueError:
        return False
    return common == candidate


def _is_inside_or_equal(candidate: str, parent: str) -> bool:
    try:
        common = os.path.commonpath([candidate, parent])
    except ValueError:
        return False
    return common == parent


def validate_paths_for_removal(paths: list[str], mount_root: str = "~/Media/copyparty") -> list[str]:
    """Validate local paths are safe to trash/delete before touching disk."""
    if not paths:
        raise ValueError("No local paths to remove")

    home = os.path.realpath(os.path.expanduser("~"))
    downloads = os.path.realpath(os.path.expanduser("~/Downloads"))
    plugin_real = os.path.realpath(PLUGIN_DIR)
    protected_roots = ["/", home, downloads, plugin_real]

    mount_real = ""
    if mount_root and str(mount_root).strip():
        mount_real = os.path.realpath(os.path.expanduser(str(mount_root).strip()))

    validated: list[str] = []
    for raw in paths:
        p = str(raw or "").rstrip("/")
        if not p or not os.path.isabs(p):
            raise ValueError(f"Refusing non-absolute path: {raw}")
        if not os.path.lexists(p):
            raise ValueError(f"Path disappeared before cleanup: {p}")
        if os.path.islink(p):
            raise ValueError(f"Refusing to remove symlink: {p}")

        real = os.path.realpath(p)
        for prot in protected_roots:
            if _is_same_or_ancestor(real, prot):
                raise ValueError(f"Refusing to remove protected location: {real}")

        if mount_real and (_is_same_or_ancestor(real, mount_real) or _is_inside_or_equal(real, mount_real)):
            raise ValueError(f"Refusing to remove mounted media path: {real}")

        if os.path.ismount(real):
            raise ValueError(f"Refusing to remove mountpoint: {real}")

        if os.path.isdir(real):
            for dirpath, _, _ in os.walk(real, followlinks=False):
                if os.path.ismount(dirpath):
                    raise ValueError(f"Refusing to remove folder containing mountpoint: {dirpath}")

        validated.append(real)

    return validated


def remove_local_paths(paths: list[str], delete_mode: str = "trash") -> None:
    """Move paths to Trash via gio or delete them permanently."""
    mode = "permanent" if delete_mode == "permanent" else "trash"
    for p in paths:
        if mode == "trash":
            proc = subprocess.run(
                ["gio", "trash", "-f", "--", p],
                capture_output=True,
                text=True,
                timeout=TRASH_TIMEOUT_SEC,
            )
            if proc.returncode != 0:
                detail = (proc.stderr or proc.stdout or f"exit {proc.returncode}").strip()
                raise RuntimeError(f"gio trash failed for {os.path.basename(p)}: {detail}")
            if os.path.lexists(p):
                raise RuntimeError(f"File still exists after gio trash: {os.path.basename(p)}")
        else:
            if os.path.isdir(p):
                shutil.rmtree(p)
            else:
                os.unlink(p)


def verify_and_cleanup_local(
    *,
    paths: list[str],
    expected_files: list[tuple[str, str, int, str]],
    dest_url: str,
    password: str,
    delete_mode: str,
    mount_root: str,
    ctl,
    handshaked_files: dict[str, object],
    fetch_fn=None,
    remove_fn=None,
    emit_fn=None,
) -> tuple[str, str]:
    """Run all upload, server, and path checks before removing local paths.

    Returns (cleanup_status, cleanup_error) where cleanup_status is one of:
    'trashed', 'deleted', 'skipped', or 'error'.
    """
    if emit_fn:
        emit_fn({
            "type": "progress",
            "phase": "verifying",
            "pct": 100.0,
            "hash_pct": 100.0,
            "speed_bps": 0,
            "eta": "",
            "bytes_done": sum(x[2] for x in expected_files),
            "bytes_total": sum(x[2] for x in expected_files),
            "files_done": len(expected_files),
            "files_total": len(expected_files),
            "current_file": "",
        })

    try:
        if ctl is None:
            raise RuntimeError("Missing upload controller state")
        if not getattr(ctl, "ok", False) or int(getattr(ctl, "errs", 0) or 0) != 0:
            raise RuntimeError("Upload reported internal errors")
        if int(getattr(ctl, "panik", 0) or 0) != 0:
            raise RuntimeError("Upload encountered a fatal interruption")
        ctl_nfiles = int(getattr(ctl, "nfiles", 0) or 0)
        ctl_upf = int(getattr(ctl, "up_f", 0) or 0)
        if ctl_nfiles < len(expected_files) or ctl_upf != ctl_nfiles:
            raise RuntimeError(f"Uploaded file count mismatch ({ctl_upf}/{ctl_nfiles}, expected {len(expected_files)})")
        if len(handshaked_files) < len(expected_files):
            raise RuntimeError(f"Not all files completed server handshake ({len(handshaked_files)}/{len(expected_files)})")

        for f_obj in handshaked_files.values():
            if getattr(f_obj, "_up_rejected_409", False) or not getattr(f_obj, "_up_wark", ""):
                name = getattr(f_obj, "_up_server_name", "") or "file"
                raise RuntimeError(f"Upload was skipped or rejected on server ({name})")
            local_name = os.path.basename(getattr(f_obj, "_up_abs", ""))
            srv_name = getattr(f_obj, "_up_server_name", "")
            if local_name and srv_name and local_name != srv_name:
                raise RuntimeError(f"Server renamed {local_name} to {srv_name}")

        # Ensure nothing inside the selected folders was added, deleted, or modified mid-upload.
        _, _, _, current_expected = normalize_paths(paths)
        orig_sig = sorted((d, f, sz) for d, f, sz, _ in expected_files)
        curr_sig = sorted((d, f, sz) for d, f, sz, _ in current_expected)
        if orig_sig != curr_sig:
            raise RuntimeError("Local folder contents changed while uploading")

        verify_remote_files(dest_url, expected_files, password, fetch_fn=fetch_fn)
        validated_paths = validate_paths_for_removal(paths, mount_root=mount_root)
    except Exception as exc:
        return "skipped", str(exc)[:200]

    if emit_fn:
        emit_fn({
            "type": "progress",
            "phase": "cleaning",
            "pct": 100.0,
            "hash_pct": 100.0,
            "speed_bps": 0,
            "eta": "",
            "bytes_done": sum(x[2] for x in expected_files),
            "bytes_total": sum(x[2] for x in expected_files),
            "files_done": len(expected_files),
            "files_total": len(expected_files),
            "current_file": "",
        })

    try:
        remover = remove_fn or remove_local_paths
        remover(validated_paths, delete_mode)
    except Exception as exc:
        return "error", str(exc)[:200]

    return ("deleted" if delete_mode == "permanent" else "trashed"), ""


def main() -> int:
    parser = argparse.ArgumentParser(description="Run a u2c upload job with JSON progress")
    parser.add_argument("--url", required=True, help="Destination copyparty folder URL")
    parser.add_argument("--threads", type=int, default=4, help="Parallel connections (-j)")
    parser.add_argument("--cores", type=int, default=3, help="Hashing cores (-J)")
    parser.add_argument("--rclone-remote", default="OCIMedia-dav", help="rclone remote name for password lookup")
    parser.add_argument("--delete-after", action="store_true", help="Remove local paths after verified upload")
    parser.add_argument("--delete-mode", choices=["trash", "permanent"], default="trash", help="How to remove local paths")
    parser.add_argument("--mount-root", default="~/Media/copyparty", help="Mounted server path to protect from deletion")
    parser.add_argument("paths", nargs="+", help="Local files or folders to upload")
    args = parser.parse_args()

    threads = max(1, min(16, args.threads))
    cores = max(1, min(16, args.cores))

    try:
        paths, pre_files, pre_bytes, expected_files = normalize_paths(args.paths)
    except Exception as exc:
        emit({"type": "error", "message": str(exc)})
        return 1

    if pre_files == 0:
        emit({"type": "error", "message": "Selected folder contains no files."})
        return 1

    pw = reveal_rclone_password(args.rclone_remote)
    if pw:
        os.environ["U2C_PW"] = pw

    def handle_sigterm(_signum, _frame):
        emit({"type": "stopped", "message": "Stopped"})
        os._exit(143)

    signal.signal(signal.SIGTERM, handle_sigterm)
    signal.signal(signal.SIGINT, handle_sigterm)

    log_ring: collections.deque[str] = collections.deque(maxlen=40)
    err_lines: list[str] = []

    def capture_line(*a, **_ka):
        msg = strip_ansi(" ".join(str(x) for x in a))
        if not msg:
            return
        # Ignore u2c status ticker lines
        if " eta @ " in msg or msg == "now hashing...":
            return
        log_ring.append(msg)
        if msg.startswith("ERROR:") or "ERROR:" in msg:
            err_lines.append(msg)

    u2c.print = capture_line
    u2c.eprint = capture_line

    resumed_lock = threading.Lock()
    resumed_bytes = [0]
    handshaked_files: dict[str, object] = {}

    orig_handshake = u2c.handshake

    def wrapped_handshake(ar, file, search):
        hs, sprs = orig_handshake(ar, file, search)
        if not search:
            abs_s = file.abs.decode("utf-8", "replace")
            file._up_abs = abs_s
            file._up_wark = getattr(file, "wark", "")
            file._up_server_name = getattr(file, "name", "")
            file._up_rejected_409 = (not hs) and (not file._up_wark) and (not getattr(file, "recheck", False))
            with resumed_lock:
                handshaked_files[abs_s] = file
                if not getattr(file, "_up_resumed_tracked", False):
                    file._up_resumed_tracked = True
                    if hs:
                        chunksz = u2c.up2k_chunksize(file.size)
                        already_chunks = max(0, len(file.kchunks) - len(hs))
                        already_b = min(file.size, chunksz * already_chunks)
                        if already_b > 0:
                            resumed_bytes[0] += already_b
        return hs, sprs

    u2c.handshake = wrapped_handshake

    ctl_holder: list[object] = []
    orig_fancy = u2c.Ctl._fancy

    def monitor_loop(ctl, stop_evt: threading.Event):
        while not stop_evt.is_set():
            with ctl.mutex:
                nfiles = int(getattr(ctl, "nfiles", pre_files) or pre_files)
                nbytes = int(getattr(ctl, "nbytes", pre_bytes) or pre_bytes)
                up_f = int(getattr(ctl, "up_f", 0) or 0)
                up_b = int(getattr(ctl, "up_b", 0) or 0)
                up_br = int(getattr(ctl, "up_br", 0) or 0)
                hash_b = int(getattr(ctl, "hash_b", 0) or 0)
                t0 = getattr(ctl, "t0", time.time())
                t0_up = getattr(ctl, "t0_up", None)
                spd_ema = getattr(ctl, "spd", None)
                st_hash = list(getattr(ctl, "st_hash", [None, ""]))
                st_up = list(getattr(ctl, "st_up", [None, ""]))

            with resumed_lock:
                res_b = resumed_bytes[0]

            bytes_done = min(nbytes, max(0, up_b + res_b))

            cur_file = ""
            if st_up[0] is not None:
                cur_file = getattr(st_up[0], "name", "") or ""
            elif st_hash[0] is not None:
                cur_file = getattr(st_hash[0], "name", "") or ""

            if up_br > 0 and t0_up:
                elapsed = max(0.2, time.time() - t0_up)
                speed_bps = float(spd_ema if spd_ema else (up_br / elapsed))
                phase = "uploading"
            elif st_up[0] is not None:
                speed_bps = 0.0
                phase = "uploading"
            elif hash_b < nbytes:
                elapsed = max(0.2, time.time() - t0)
                speed_bps = float(hash_b / elapsed) if hash_b > 0 else 0.0
                phase = "hashing"
            else:
                speed_bps = 0.0
                phase = "finalizing"

            if nbytes > 0:
                if phase == "hashing" and bytes_done == 0:
                    # Show hashing progress smoothly as up to 5% or wait? Keep upload pct real, report hash_pct too.
                    pct = 0.0
                    hash_pct = min(100.0, (hash_b * 100.0) / nbytes)
                else:
                    pct = min(100.0, (bytes_done * 100.0) / nbytes)
                    hash_pct = min(100.0, (hash_b * 100.0) / nbytes)
            else:
                pct = 0.0
                hash_pct = 0.0

            remaining = max(0, nbytes - bytes_done)
            if speed_bps > 1 and phase == "uploading":
                eta_sec = int(remaining / speed_bps)
                eta = str(datetime.timedelta(seconds=eta_sec))
            else:
                eta = ""

            emit({
                "type": "progress",
                "phase": phase,
                "pct": round(pct, 1),
                "hash_pct": round(hash_pct, 1),
                "speed_bps": int(speed_bps) if phase == "uploading" else 0,
                "eta": eta,
                "bytes_done": bytes_done,
                "bytes_total": nbytes,
                "files_done": up_f,
                "files_total": nfiles,
                "current_file": cur_file,
            })
            stop_evt.wait(0.25)

    def wrapped_fancy(self):
        ctl_holder.append(self)
        stop_evt = threading.Event()
        mon = threading.Thread(target=monitor_loop, args=(self, stop_evt), daemon=True)
        mon.start()
        try:
            return orig_fancy(self)
        finally:
            stop_evt.set()
            mon.join(timeout=0.5)

    u2c.Ctl._fancy = wrapped_fancy

    emit({
        "type": "started",
        "phase": "scanning",
        "files_total": pre_files,
        "bytes_total": pre_bytes,
    })

    dest_url = args.url.rstrip("/") + "/"
    sys.argv = [
        "u2c.py",
        "-ns",
        "-j",
        str(threads),
        "-J",
        str(cores),
        dest_url,
        *paths,
    ]

    exit_code = 0
    try:
        u2c.main()
    except SystemExit as sysexit:
        code = sysexit.code
        exit_code = int(code) if isinstance(code, int) else (0 if code is None else 1)
    except Exception as exc:
        err_lines.append(str(exc))
        exit_code = 1

    if exit_code == 0:
        cleanup_status = "none"
        cleanup_error = ""
        if args.delete_after:
            ctl = ctl_holder[-1] if ctl_holder else None
            cleanup_status, cleanup_error = verify_and_cleanup_local(
                paths=paths,
                expected_files=expected_files,
                dest_url=dest_url,
                password=pw,
                delete_mode=args.delete_mode,
                mount_root=args.mount_root,
                ctl=ctl,
                handshaked_files=handshaked_files,
                emit_fn=emit,
            )
        emit({
            "type": "done",
            "pct": 100.0,
            "bytes_done": pre_bytes,
            "bytes_total": pre_bytes,
            "files_done": pre_files,
            "files_total": pre_files,
            "cleanup_status": cleanup_status,
            "cleanup_error": cleanup_error,
        })
    else:
        msg = err_lines[-1] if err_lines else (log_ring[-1] if log_ring else f"Upload failed (exit {exit_code})")
        emit({"type": "error", "message": msg[:200]})

    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
