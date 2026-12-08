# omarchy-partydrop (`joseph.copyparty`)

An [Omarchy](https://omarchy.org/) shell bar widget plugin for uploading movie and TV show folders or episode files to a [Copyparty](https://github.com/9001/copyparty) server using `u2c.py` (up2k resumable chunked uploads).

## Demo

![omarchy-partydrop live demo](assets/demo.gif)

> Full-quality recording: [demo.mp4](assets/demo.mp4)

## Screenshots

| Ready (Full Desktop) | Shows, Connections & New Folder |
| --- | --- |
| ![Panel ready](assets/screenshot-panel-ready.png) | ![Shows and new folder options](assets/screenshot-shows-options.png) |

| Active Upload & Queue | Paused Transfer |
| --- | --- |
| ![Active upload at 83%](assets/screenshot-uploading.png) | ![Paused transfer](assets/screenshot-paused.png) |

### Completed & Desktop Notification

![Completed queue and notification](assets/screenshot-completed.png)

## Features

- **Bar widget & upload panel (`Panel.qml`, `CloudUploadIcon.qml`)**: Displays live upload/hashing progress in the Omarchy bar with an expandable transfer panel.
- **Parallel & resumable uploads (`uploader.py`, `u2c.py`)**: Wraps Copyparty's `u2c.py` with configurable parallel connections (`2`, `4`, `6`, `8` presets in the panel; `1`–`12` default in settings), multi-core chunk hashing, pause/resume, cancel, and retry support.
- **Native file & folder picker (`pick_items.py`)**: GTK4 file/folder dialog for queuing one or more folders or video files.
- **Destination browser (`list_folders.py`)**: Lists existing `movies` and `shows` subfolders from a local mount or Copyparty's `?ls` JSON endpoint, with support for creating a new destination subfolder.
- **Post-upload verification & optional cleanup**: Verifies uploaded files against Copyparty before optionally moving local files to Trash (`gio`) or permanently deleting them.
- **rclone auth integration**: Reads the Copyparty password from `U2C_PW` or reveals it at runtime from `~/.config/rclone/rclone.conf` via `rclone reveal`.
- **Multi-monitor state sync (`Store.js`)**: Coordinates queue state and active transfer processes across bar instances.

## Requirements

- Omarchy shell (`omarchy-shell` / Quickshell)
- Python 3
- GTK 4 Python bindings (`python-gobject` / `gi` with `Gtk 4.0`) for `pick_items.py`
- `rclone` (optional, if revealing the server password from `rclone.conf` instead of setting `U2C_PW`)
- `gio` (GLib/GVfs, when `deleteMode` is `Trash`)

## Installation

Clone into your Omarchy plugins directory as `joseph.copyparty`:

```bash
git clone https://github.com/Josephxcx/omarchy-partydrop.git ~/.config/omarchy/plugins/joseph.copyparty
omarchy plugin validate ~/.config/omarchy/plugins/joseph.copyparty
omarchy bar put joseph.copyparty --section right
```

## Configuration

Settings defined in `manifest.json` can be adjusted in Omarchy plugin settings or `shell.json`:

| Key | Description | Default |
| --- | --- | --- |
| `serverUrl` | Copyparty server base URL | `https://files.josephxcx.duckdns.org` |
| `moviesPath` | Movies subpath on server | `movies` |
| `showsPath` | Shows subpath on server | `shows` |
| `defaultThreads` | Default parallel connections (`-j`, `1`–`12`) | `4` |
| `hashCores` | Hashing CPU cores (`-J`, `1`–`16`) | `3` |
| `rcloneRemote` | `rclone` remote name for password lookup | `OCIMedia-dav` |
| `notifyOnFinish` | Send desktop notification on completion | `true` |
| `defaultDeleteAfterUpload` | Initial state of post-upload local removal toggle | `false` |
| `rememberDeleteToggle` | Persist cleanup toggle state across shell restarts | `false` |
| `deleteMode` | Local removal method (`Trash` or `Permanent`) | `Trash` |

## License

MIT — see [LICENSE](LICENSE). Includes `u2c.py` from [9001/copyparty](https://github.com/9001/copyparty/blob/hovudstraum/bin/u2c.py) (MIT-Licensed).
