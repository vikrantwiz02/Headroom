# Headroom product spec

Headroom ships as two native apps, one for macOS (SwiftUI, in `macos/`) and one for Windows (.NET WPF, in `windows/`). They are the same product: the same name, look, categories, tiers, safety rules and ways to delete. This folder is the source of truth both apps follow.

- [`categories.md`](categories.md): what each category cleans on each platform, its tier, and what cleaning it costs.
- [`safety-cases.json`](safety-cases.json): names each category may and may not clean. Both test suites load this file, so a rule change has to land on both platforms.

## Shared behaviour

| Behaviour | Rule |
|---|---|
| Tiers | **Cleans itself** (daily, no asking), **Rebuilt automatically** (one click), **Review first** (pick items and confirm) |
| Ways to delete | One item (trash button), several items (checkboxes, across categories), a whole category (Clean all), Quick clean (every category except Review first) |
| Confirmation | Anything in Review first, or anything spanning several categories, asks first and lists what it costs |
| Safety check before every delete | No links (symlinks or junctions); the name matches the category; the item is inside that category's own folders; never a watched folder itself; a Python environment must still pass the full environment check in `categories.md` (`pyvenv.cfg` with `home`, interpreter layout, no project or repository files); on macOS an old temp file must still be owned by the current user and untouched for 24 hours |
| Your own files | Large downloads go to the Trash (macOS) or the Recycle Bin (Windows); everything else is removed for good, because a bin doesn't free space |
| Daily automatic clean | Go build leftovers older than 24 hours, skipped while a `go` process runs; at most once every 20 hours |
| Low-space autopilot (opt-in) | Quick clean when free space is below the warning level, at most every 6 hours |
| Warnings | Notification when free space is below the warning level (default 20 GB), at most every 12 hours |
| Project folders | Searched up to 7 levels deep for `node_modules`, `.next` and Python environments (see `pythonEnvs` in `categories.md`; their contents are not searched); `.next` folders changed in the last 2 hours are skipped; `venv` and `.venv` are checked for being an environment and skipped if they are not; other skipped folders (`.git`, `target`, ...) are not checked. A Python environment is listed as "`<folder>` in `<project>`", for example ".venv in myproject" |
| Folders to watch | Empty by default; added and removed in Settings like project folders. Each direct child of a watched folder (file or folder) of at least 5 MB is one item in Review first; hidden names are allowed; links are never followed or removed; the watched folder itself is never removed. Settings and the core refuse the file system root, the home folder, any folder that contains it, and system or personal folders: macOS `/System`, `/Library`, `/Applications`, `/Users`, `/usr`, `/bin`, `/private` itself, `~/Documents`, `~/Desktop`, `~/Downloads`, `~/Library`; Windows `C:\`, `C:\Windows`, `C:\Program Files*`, `C:\Users`, the profile folder, `Documents`, `Desktop`, `Downloads`. A refused folder stored by hand in the preferences is ignored |
| History | Every cleanup is recorded with category, size, item count and whether it was automatic |
| Trend | One free-space sample every 25+ minutes, kept for 30 days |

## Design

| Token | Value |
|---|---|
| Hero panel | Gradient by disk health: healthy `#184A55 → #0E2C33`, low `#6A4512 → #3E2809`, almost full `#6E2019 → #3F100C` |
| Hero accent (Quick clean button) | healthy `#8FE3D2`, low `#F5C46B`, almost full `#FF9A8C` |
| Apps & files layer | `#7F8A97` |
| Disk view | Horizontal glass cylinder: used layers fill from the left, cleanable layers hatched, free space is glass, a dashed mark at the warning level |
| Type | System UI font (SF Pro / Segoe UI Variable); rounded, semibold free-space number with tabular digits |
