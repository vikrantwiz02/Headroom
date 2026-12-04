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
| `tempFiles` | Rebuilt automatically | (none) | Items in `%TEMP%` untouched for 7+ days | Nothing; apps create new temp files as needed |
| `nodeModules` | Review first | `node_modules` in project folders | same | Run your package manager's install again |
| `appCaches` | Review first | `~/Library/Caches/*`, never `com.apple.*` | `Cache`, `Code Cache`, `GPUCache`, `ShaderCache`, `CachedData` folders of apps in `%LOCALAPPDATA%` and `%APPDATA%`, never under `Microsoft\Windows` | Apps rebuild them; quit the app first |
| `toolCaches` | Review first | `~/.cache/*` | `%USERPROFILE%\.cache\*` | Tools download or rebuild them |
| `xcodeArchives` | Review first | `~/Library/Developer/Xcode/Archives/*` | (none) | Those builds can no longer be re-uploaded |
| `recycleBin` | Review first | (none) | Recycle Bin on all drives | Items can no longer be restored |
| `largeDownloads` | Review first | Files over 100 MB in `~/Downloads` | Files over 100 MB in `Downloads` | Moved to the Trash / Recycle Bin |
