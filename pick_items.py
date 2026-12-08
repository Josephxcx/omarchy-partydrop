#!/usr/bin/env python3
"""Native GTK4 portal file/folder picker for joseph.copyparty."""

import argparse
import json
import os
import sys

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import Gio, GLib, Gtk


def pick_items(mode: str, initial_dir: str) -> dict:
    result = {"ok": True, "cancelled": True, "paths": []}

    app = Gtk.Application(flags=Gio.ApplicationFlags.NON_UNIQUE)

    def on_finish(dialog, async_result):
        try:
            if mode == "folders":
                files = dialog.select_multiple_folders_finish(async_result)
            else:
                files = dialog.open_multiple_finish(async_result)

            paths = []
            if files is not None:
                for i in range(files.get_n_items()):
                    gfile = files.get_item(i)
                    if gfile is not None:
                        path = gfile.get_path()
                        if path:
                            paths.append(path)

            result["cancelled"] = len(paths) == 0
            result["paths"] = paths
        except GLib.Error as err:
            # Gtk.DialogError.DISMISSED (code 2) is normal user cancellation
            if err.code == 2 or "dismissed" in err.message.lower() or "cancel" in err.message.lower():
                result["cancelled"] = True
                result["paths"] = []
            else:
                result["ok"] = False
                result["cancelled"] = False
                result["error"] = err.message
        except Exception as exc:
            result["ok"] = False
            result["cancelled"] = False
            result["error"] = str(exc)
        finally:
            app.release()

    def on_activate(application):
        application.hold()
        try:
            dialog = Gtk.FileDialog()
            if mode == "folders":
                dialog.set_title("Select Movie or Show Folders")
                dialog.set_accept_label("Upload Folders")
            else:
                dialog.set_title("Select Episode or Video Files")
                dialog.set_accept_label("Upload Files")

            start_dir = initial_dir or os.path.expanduser("~/Downloads")
            if not os.path.isdir(start_dir):
                start_dir = os.path.expanduser("~")
            if os.path.isdir(start_dir):
                dialog.set_initial_folder(Gio.File.new_for_path(start_dir))

            if mode == "folders":
                dialog.select_multiple_folders(None, None, on_finish)
            else:
                dialog.open_multiple(None, None, on_finish)
        except Exception as exc:
            result["ok"] = False
            result["cancelled"] = False
            result["error"] = str(exc)
            application.release()

    app.connect("activate", on_activate)
    app.run([])
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description="Pick files or folders via GTK4 portal")
    parser.add_argument("--mode", choices=["folders", "files"], default="folders")
    parser.add_argument("--initial-dir", default="")
    args = parser.parse_args()

    out = pick_items(args.mode, args.initial_dir)
    sys.stdout.write(json.dumps(out) + "\n")
    sys.stdout.flush()
    return 0 if out.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main())
