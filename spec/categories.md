# Categories

The IDs are the same in both codebases. Where a platform has no equivalent, it has its own category in the same tier.

| ID | Tier | macOS | Windows | After cleaning |
|---|---|---|---|---|
| `goTemp` | Cleans itself | `go-build*`, `go-link-*` in `$TMPDIR` | `go-build*`, `go-link-*` in `%TEMP%` | Nothing. Nothing uses them. |
| `nextBuild` | Rebuilt automatically | `.next` in project folders | same | Recreated on the next `next build` / `next dev` |
| `goCache` | Rebuilt automatically | `go env GOCACHE`, via `go clean -cache` | same | Next Go build is slower once |
| `goModules` | Rebuilt automatically | `go env GOMODCACHE`, via `go clean -modcache` | same | Modules download again |
| `packageCaches` | Rebuilt automatically | npm `_cacache`, `pnpm store prune`, `brew cleanup -s`, pip, Playwright | npm `_cacache`, `pnpm store prune`, `scoop cache rm *`, pip, Yarn, Playwright, `dotnet nuget locals http-cache --clear` | Downloaded again when needed |
| `xcodeDerivedData` | Rebuilt automatically | `~/Library/Developer/Xcode/DerivedData/*` | (none) | Recreated on the next Xcode build |
| `tempFiles` | Rebuilt automatically | Direct children of `$TMPDIR` and `/private/tmp` that you own, on the same volume, of at least 1 MB, untouched for 24+ hours (newest change anywhere in the item; more than 100,000 entries counts as in use); never Go leftovers, hidden items, `com.apple.*`, `TemporaryItems` or `app.headroom.Headroom` | Items in `%TEMP%` untouched for 7+ days (newest change anywhere in the item) | Nothing; apps create new temp files as needed |
| `nodeModules` | Review first | `node_modules` in project folders | same | Run your package manager's install again |
| `pythonEnvs` | Review first | venv and virtualenv folders in project folders, whatever their name (`venv`, `.venv`, ...): a regular-file `pyvenv.cfg` with a `home` key, `bin/python` or `bin/python3` and `lib/python*/site-packages`, and no `.git`, `.hg`, `.svn`, `pyproject.toml`, `setup.py`, `setup.cfg`, `package.json`, `Cargo.toml` or `go.mod` inside, and nothing at the top level except `bin`, `lib`, `lib64`, `include`, `share`, `etc`, `Scripts`, `Lib`, `Include`, `pyvenv.cfg`, `.gitignore`, `CACHEDIR.TAG`; their contents are not searched | same, with `Scripts\python.exe` and `Lib\site-packages` | Create it again and reinstall its packages before working in that project |
| `appCaches` | Review first | `~/Library/Caches/*`, never `com.apple.*` | `Cache`, `Code Cache`, `GPUCache`, `ShaderCache`, `CachedData` folders of apps in `%LOCALAPPDATA%` and `%APPDATA%`, never under `Microsoft\Windows` | Apps rebuild them; quit the app first |
| `toolCaches` | Review first | `~/.cache/*` | `%USERPROFILE%\.cache\*` | Tools download or rebuild them |
| `xcodeArchives` | Review first | `~/Library/Developer/Xcode/Archives/*` | (none) | Those builds can no longer be re-uploaded |
| `recycleBin` | Review first | (none) | Recycle Bin on all drives | Items can no longer be restored |
| `largeDownloads` | Review first | Files over 100 MB in `~/Downloads` | Files over 100 MB in `Downloads` | Moved to the Trash / Recycle Bin |
| `watchedFolders` | Review first | Each file or folder of 5 MB or more directly inside the folders you add under "Folders to watch" in Settings | same | Removed for good. Only watch folders whose contents can be recreated |
