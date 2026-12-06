# Temp files on macOS, Python environments, and folders you choose

## Why

A long-running job filled the disk in about 12 hours and Headroom showed none of it:
about 45 GB of Python virtual environments in the macOS temp folder (`$TMPDIR/tmp.*`),
19 GB in a tool's private cache (`~/.surrogent/check-cache`), and several GB of repo copies in
`/private/tmp`. On macOS, Headroom looks in the temp folder only for Go leftovers, has no category for
Python environments (its project walk even skips `venv` and `.venv`), and watches no folder outside
`~/Library/Caches` and `~/.cache`. Success means that a runaway job like this shows up in Headroom
and, when space runs low, is removed by the low-space autopilot without the owner being there.

## Goals

1. **Old temp files on macOS** (`tempFiles`, Rebuilt automatically). It joins Quick clean and the low-space autopilot.
2. **Python environments** (`pythonEnvs`, Review first), on both platforms.
3. **Folders you choose** (`watchedFolders`, Review first), on both platforms, set in Settings.

## Non-goals and anti-goals

- No change to the daily automatic clean: it stays Go leftovers only.
- Never touch anything outside these folders, and never something in use. Wrongly removing a live temp
  folder, or a project's environment without confirmation, would be worse than missing space.
- No general "find big folders" scanner.

## Decisions

### `tempFiles` on macOS (owner chose: automatic)

- Roots: `NSTemporaryDirectory()` and `/private/tmp`. Items are direct children only.
- Each item must be at least 1 MB, owned by the current user (`/private/tmp` is shared), and on the same
  volume as its temp folder (never a mounted disk, image or share).
- Age: untouched for at least **24 hours** on macOS. macOS clears `$TMPDIR` items unused for about 3 days
  itself, so a 7-day rule would never fire. "Untouched" is the newest modification time anywhere in the
  item's tree (changed after review: a job writing deep inside a folder keeps it in use). The walk stops
  after 100,000 entries; an item that big, one that cannot be read in full, or one holding another volume
  counts as in use and is skipped. Owner and age are checked again just before removal.
  Windows keeps its 7 days (Windows does not clear `%TEMP%`, and its users have relied on that), with the
  same whole-tree rule and the same check before removal.
- Name rule (macOS): not Go leftovers (`go-build*`, `go-link-*`, which belong to `goTemp`), not hidden
  (`.` prefix), not `com.apple.*`, not `TemporaryItems`, not Headroom's own (`app.headroom.Headroom`).
- Tier: Rebuilt automatically, so Quick clean and the low-space autopilot include it.
  The summary reads "Temp files untouched for a day" (macOS) and "Temp files untouched for a week" (Windows).

### `pythonEnvs` (both platforms, Review first)

- A folder is a Python environment only if all of these hold, so detection does not depend on the folder's
  name and a project with a stray `pyvenv.cfg` is never offered or removed (changed after a security review):
  1. `pyvenv.cfg` is a regular file (not a link) in it, with a line whose key is `home` (`home = ...`,
     whitespace around `=` allowed).
  2. It has the interpreter layout: macOS `bin/python` or `bin/python3` (presence only, a link is never
     followed) plus a `lib/python*/site-packages` folder; Windows `Scripts\python.exe` plus `Lib\site-packages`.
  3. It holds no repository or project markers: no `.git`, `.hg`, `.svn`, `pyproject.toml`, `setup.py`,
     `setup.cfg`, `package.json`, `Cargo.toml`, `go.mod`.
  4. Its top level holds only `bin`, `lib`, `lib64`, `include`, `share`, `etc`, `Scripts`, `Lib`, `Include`,
     `pyvenv.cfg`, `.gitignore` and `CACHEDIR.TAG`; anything else (for example `requirements.txt` or `app.py`
     after `python -m venv .` in a project) means it is not an environment.
  One shared check (`SafetyGuard.isPythonEnvironment` / `IsPythonEnvironment`) is used by the scanner and by validation.
- Found while walking project folders (the same single walk as `.next` and `node_modules`, same depth
  limit 7). An environment becomes an item and its contents are not walked. Only folders the walk visits
  normally are checked: `.git`, `node_modules`, `target` and the other skipped folders stay skipped unchecked;
  `venv` and `.venv` change from "skip" to "check, then skip".
- Item name: the environment folder's name with its project, e.g. ".venv in myproject". Detail: the environment's full path.
  Last used: newest of the environment folder, `pyvenv.cfg`, and the project's `requirements*.txt`,
  `pyproject.toml`, `poetry.lock`, `uv.lock` and `Pipfile.lock`.
- Safety: the name rule accepts any name, and validation runs the same environment check on the item.
  If it fails, the item is rejected as "does not look like something this category cleans".
- Consequence text: "Create it again and reinstall its packages before working in that project."
- Loose environments in the temp folder are cleaned as old temp files, not here.

### `watchedFolders` (both platforms, Review first)

- A list of folders in Settings, "Folders to watch", empty by default, with Add and Remove like project folders.
- Each direct child of a watched folder that is at least 5 MB is one item (the existing child-folder scanner).
  Files count too, not only folders.
- Safety: the scope is the watched folders, direct children only. A watched folder itself is never removed,
  and a watched folder inside another is never listed as an item. Links are never followed or removed.
  Items that are a volume or sit on another volume are never listed or removed. Hidden names are allowed,
  because the owner chose the folder.
- The guard records each scope root's identity when it is built (just before a clean) and compares items
  against that record; a root that is, or since became, a link, or was replaced, refuses its items.
  Every item is validated again immediately before it is removed.
- Paths are never compared as text for safety (changed after review). macOS compares file identity
  (device and inode), so `/tmp` and `/private/tmp`, firmlinks such as `/System/Volumes/Data/Users/<me>`,
  linked parents, `..` and letter case all resolve to the same folder. Windows compares final paths from
  `GetFinalPathNameByHandle` (short names and junctions expanded), refuses `\\?\` and `\\.\` paths outright,
  and refuses an item with a link or junction anywhere between its root and itself.
- Settings refuses to add a folder that would be dangerous to empty child by child, and the same check runs
  in the core (`WatchedFolders.isAllowed`), so a value edited by hand in the preferences is ignored and shown
  as "Ignored" in Settings. On macOS a watched folder must also belong to the user and must not be, or be inside,
  a world-writable or sticky folder such as `/private/tmp` (Windows does not check ownership).
  Refused on both platforms: links, missing folders, volume and drive roots, the
  home or profile folder, any project folder, any folder already covered by a category, and any folder that
  contains one of those.
  - macOS also: `/System` and everything under it; `/Library`, `/Library/Caches`, `/Applications`, `/Users`,
    `/usr`, `/usr/local`, `/bin`, `/sbin`, `/private`, `/private/var`, `/private/var/folders`, `/etc`, `/var`,
    `/opt`, `/opt/homebrew`, `/Volumes`, `/cores`, `/dev`; `~/Documents`, `~/Desktop`, `~/Downloads`,
    `~/Pictures`, `~/Music`, `~/Movies`, `~/Public`; `~/Library` and everything under it except folders inside
    `~/Library/Caches`; and the category folders `$TMPDIR`, `/private/tmp`, `~/.cache` and `~/Library/Caches`.
  - Windows also: `C:\Windows`, `C:\Users`, `C:\ProgramData`, every `Program Files*` folder at a drive root,
    the profile's `Documents`, `Desktop`, `Downloads`, `Pictures`, `Music`, `Videos`, `AppData` (and its `Local`
    and `Roaming`), `OneDrive` and `OneDrive*` folders, `%APPDATA%`, `%LOCALAPPDATA%`, `%TEMP%` and
    `%USERPROFILE%\.cache`.
- Consequence text: "Removed for good. Only watch folders whose contents can be recreated."

## Shared spec

`spec/categories.md` gains the two new rows and the macOS `tempFiles` entry. `spec/README.md` gains
"Folders to watch" under shared behaviour. `spec/safety-cases.json` gains name cases:
- `tempFiles` on macOS: `tmp.yYN0WzyzD2` allowed; `go-build123`, `.hidden`, `com.apple.Safari` and `TemporaryItems` not.
- `pythonEnvs` on both: `venv` and `.venv` allowed by name (the `pyvenv.cfg` check is unit-tested separately).
- `watchedFolders` on both: `3f9a2b`, `.cache` allowed.

## Left to the builder

- Icons (SF Symbol / Segoe glyph), within the existing style.
- Settings layout of the new list, mirroring the project-folders list on each platform.
- Tests: core unit tests for each scanner (age, size, ownership, marker, skip rules), the safety guard
  (marker required, roots, refusal list) and the shared safety cases on both platforms. The README's
  "What it cleans" table is updated to match.
