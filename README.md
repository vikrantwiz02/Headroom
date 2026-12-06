<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Headroom icon">
</p>

<h1 align="center">Headroom</h1>

<p align="center">
  Keeps free space on your computer for your work.<br>
  It finds the build output, caches and dependencies that developer tools leave behind, and lets you clean them safely.
</p>

<p align="center">
  <a href="https://github.com/vikrantwiz02/Headroom/releases/latest"><strong>Download the latest release</strong></a>
  <br>
  macOS 14 Sonoma or later (Apple Silicon and Intel) · Windows 10 and 11 (x64 and Arm)
</p>

<p align="center">
  <img src="docs/images/menu-light.png" width="360" alt="Headroom menu bar dashboard in light mode">
  &nbsp;&nbsp;
  <img src="docs/images/menu-dark.png" width="360" alt="Headroom menu bar dashboard in dark mode">
</p>

## Why

If you build software, the disk fills up quietly: `node_modules` in every project and worktree, `.next` build output, Go build and module caches, package manager downloads, and temp folders left by interrupted builds. One day a build fails because the disk is full.

Headroom sits in the macOS menu bar or the Windows system tray, shows how much space you have, and gives that space back without you having to remember which folders are safe to delete.

It is one product on two platforms. Both versions have the same features, the same categories where the platforms allow, the same safety rules and the same design. The shared rules live in [`spec/`](spec), and both test suites check them.

## Features

- **Free space at a glance.** The menu bar or tray icon shows how many GB are free, and changes colour when space runs low.
- **See what's using the disk.** A 3D bar shows your disk as layers: apps and files, everything Headroom can clean (by kind), and free space, with a mark at your warning level.
- **Clean exactly what you want:**
  - one item, with its trash button
  - several items, by ticking them, even across categories
  - a whole category, with **Clean all**
  - everything that rebuilds itself, with **Quick clean**
- **Cleans itself.** Leftover folders from interrupted Go builds are removed every day, but only when no Go build is running and only once they are more than a day old.
- **Optional low-space autopilot.** Turn it on, and when free space drops below your warning level, Headroom quick-cleans by itself. It only removes things your tools rebuild automatically.
- **Full window when you need it.** Use the sidebar to browse every category. Each category has a sortable, searchable table with multi-select, a right-click menu and the Delete key. The window also has a 30-day free-space chart, a list of your biggest cleanable items, and a history of everything cleaned.
- **Notifications** when space is low, and after automatic cleans if you want them.
- **Starts when you sign in**, quietly, in the menu bar or tray.
- **Light and dark mode**, following your system setting.

<p align="center">
  <img src="docs/images/window-overview.png" width="760" alt="Headroom window overview">
</p>

## What it cleans

Each category is in one of three groups:

- **Cleans itself:** removed automatically, because nothing uses it.
- **Rebuilt automatically:** one click, and your tools recreate it when needed.
- **Review first:** you choose what goes, and Headroom tells you what it will cost you.

| Category | Group | macOS | Windows | What happens after |
|---|---|---|---|---|
| Go build leftovers | Cleans itself | `go-build*` and `go-link-*` in your temp folder | Same, in `%TEMP%` | Nothing. Nothing uses them. |
| Next.js build output | Rebuilt | `.next` in your project folders | Same | Recreated on the next `next build` or `next dev`. Folders changed in the last 2 hours are skipped, in case a dev server is running. |
| Go build cache | Rebuilt | `go clean -cache` | Same | Next Go build is slower once. |
| Go module downloads | Rebuilt | `go clean -modcache` | Same | Modules download again when needed. |
| Package caches | Rebuilt | npm, `pnpm store prune`, `brew cleanup -s`, pip, Playwright | npm, `pnpm store prune`, Scoop, pip, Yarn, NuGet HTTP cache, Playwright | Downloaded again when needed. |
| Xcode build data | Rebuilt | `~/Library/Developer/Xcode/DerivedData` | (macOS only) | Recreated on the next Xcode build. |
| Old temp files | Rebuilt | Your items of 1 MB or more in your temp folder and `/private/tmp` where nothing inside changed for a day (Go leftovers, hidden items and Apple's are never touched) | Items in `%TEMP%` where nothing inside changed for 7 days | Apps create new temp files when they need them. |
| node_modules folders | Review first | `node_modules` in your project folders | Same | Run your package manager's install before working on that project again. |
| Python environments | Review first | venv and virtualenv folders (such as `venv` and `.venv`) in your project folders, recognised by their `pyvenv.cfg`, interpreter and `site-packages`; a folder that holds anything else, such as `.git`, `pyproject.toml`, `requirements.txt` or source files, is never one | Same | Create it again and reinstall its packages before working in that project. |
| App caches | Review first | Folders in `~/Library/Caches` (Apple's are never touched) | Cache folders in `%LOCALAPPDATA%` and `%APPDATA%`, such as browser and Electron caches (Windows' own and Store apps' are never touched) | Apps rebuild them. Apps that are open are marked, so you can quit them first. |
| Tool caches | Review first | Folders in `~/.cache` | Folders in `%USERPROFILE%\.cache` | Tools download or rebuild them. |
| Xcode archives | Review first | `~/Library/Developer/Xcode/Archives` | (macOS only) | You can no longer re-upload or symbolicate those builds. |
| Recycle Bin | Review first | (macOS only shows the Trash in Finder) | All drives | Those files can no longer be restored. |
| Large downloads | Review first | Files over 100 MB in `~/Downloads` | Files over 100 MB in `Downloads` | **Moved to the Trash or Recycle Bin**, not deleted. |
| Folders you choose | Review first | Each file or folder of 5 MB or more directly inside your **Folders to watch** | Same | Removed for good. Only watch folders whose contents can be recreated. |

Choose which folders count as project folders in **Settings**. By default Headroom uses common ones like `Documents`, `Developer`, `Projects`, `source` and `code` in your home folder, when they exist.

If a tool keeps a big cache of its own somewhere else, such as `~/.some-tool/cache`, add that folder under **Folders to watch** in **Settings**. The list is empty until you add one. Headroom refuses folders that would be dangerous to empty item by item: any disk, your home folder, your project folders, folders it already cleans (temp and cache folders), system folders, your personal folders (Documents, Desktop, Downloads, Pictures, Music, Movies or Videos, OneDrive, and on macOS Library except folders inside `~/Library/Caches`), and any folder that contains one of these.

## Safety

Every delete passes a guard first. An item is skipped, and you are told why, if any of these is true:

- It is a symbolic link, or on Windows a junction, or on Windows there is one between its folder and itself.
- It is a disk of its own, or on another disk than the folder holding it.
- The folder it is in is, or has become, a link, or was replaced since the clean started.
- Its name doesn't match its category (for example, a `node_modules` item that isn't named `node_modules`).
- It is outside the folders its own category is allowed to touch. Each category has its own folders: a Downloads file can never be removed through the node_modules category.
- It is one of the watched folders itself, rather than something inside it.
- A Python environment no longer looks like one: its `pyvenv.cfg` (with a `home` line) is missing or is a link, its interpreter or `site-packages` folder is missing, or it holds `.git` or project files such as `pyproject.toml`.
- An old temp file changed recently anywhere inside it (macOS: in the last day, Windows: in the last week), or on macOS it belongs to another user.

The guard compares what a path is on disk, not how it is written, so another spelling of the same folder (a link, `..`, a short name on Windows, `/System/Volumes/Data` on macOS) is treated as that folder.
- On Windows, an app cache belongs to Windows itself or to a Store app.

Other rules:
- Caches and build output are removed permanently, because moving them to the Trash or Recycle Bin wouldn't free any space.
- Your own files (large downloads) go to the Trash or Recycle Bin.
- Anything under "Review first", and anything that spans several categories, asks for confirmation and says what it will cost you.

Headroom never connects to the internet and collects no data.

## Install on Windows

1. Download `Headroom-x.y.z-Setup.exe` from the [latest release](https://github.com/vikrantwiz02/Headroom/releases/latest).
2. Run it. It installs for your account only, so it doesn't need administrator rights.
3. Headroom opens its window and adds an icon to the system tray.

Prefer not to install? Download `Headroom-x.y.z-x64-portable.exe` (or `-arm64-portable.exe`) and run it from anywhere.

### First launch: "Windows protected your PC"

Headroom is free and open source, and it isn't signed with a paid code-signing certificate. The first time you run it, Microsoft Defender SmartScreen may show a warning. Click **More info**, then **Run anyway**. You only need to do this once.

You can check that your download matches the release with PowerShell:

```powershell
Get-FileHash "$HOME\Downloads\Headroom-*-Setup.exe" -Algorithm SHA256
```

Compare the result with `SHA256SUMS-windows.txt` on the release page.

### Keep the icon in view

Windows hides new tray icons under the **^** arrow at first. Drag the Headroom icon from there onto the taskbar, or turn it on in **Settings → Personalization → Taskbar → Other system tray icons**.

## Install on macOS

1. Download `Headroom-x.y.z.dmg` from the [latest release](https://github.com/vikrantwiz02/Headroom/releases/latest).
2. Open it and drag **Headroom** to **Applications**.
3. Open Headroom. The first time, macOS will stop it (see the next section).

### First launch: "Apple could not verify Headroom"

Headroom isn't signed with a paid Apple Developer ID, so on first launch macOS will show a warning. To open it anyway:

- **macOS 15 Sequoia and later:**
  1. Open Headroom once and close the warning.
  2. Go to **System Settings → Privacy & Security**.
  3. Scroll down and click **Open Anyway** next to the Headroom message.
  4. Confirm with your password.
- **macOS 14 Sonoma:** Right-click Headroom in Applications, choose **Open**, then click **Open** again.
- **Or, in Terminal**, remove the download quarantine flag:
  ```sh
  xattr -dr com.apple.quarantine /Applications/Headroom.app
  ```

You only need to do this once. Each release lists SHA-256 checksums, so you can check that your download matches:

```sh
shasum -a 256 ~/Downloads/Headroom-*.dmg
```

macOS may also ask once whether Headroom can access your Documents and Downloads folders. Allow it, so Headroom can find project folders and large downloads.

## Build from source

```sh
git clone https://github.com/vikrantwiz02/Headroom.git
cd Headroom
```

**macOS** needs Xcode 16 or later (or a Swift 6 toolchain) on macOS 14 or later:

```sh
cd macos
./scripts/build-app.sh --install    # runs the tests, builds a universal app, installs it to ~/Applications and opens it
swift test                          # run the test suite
./scripts/package-release.sh        # build the .dmg and .zip in ./dist, with checksums
```

**Windows** needs the [.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0):

```powershell
cd windows
dotnet test tests/Headroom.Core.Tests                 # run the test suite
dotnet run --project src/Headroom                     # build and open the app
dotnet publish src/Headroom -c Release -r win-x64 --self-contained -p:PublishSingleFile=true -o dist/win-x64
```

The installer is built with [Inno Setup](https://jrsoftware.org/isinfo.php) from `windows/installer/Headroom.iss`. GitHub Actions builds and tests both versions on every push; see `.github/workflows/build.yml`.

### Project layout

```
spec/                     behaviour both versions share, and safety test cases both test suites run
macos/Sources/HeadroomCore/   scanning, sizing, the safety guard, cleaning, schedules and history (no UI, fully tested)
macos/Sources/Headroom/       the SwiftUI app: menu bar dashboard, window, settings
macos/Tests/                  tests for HeadroomCore
macos/scripts/                build, packaging and icon scripts
windows/src/Headroom.Core/    the same core in C# (no UI, fully tested)
windows/src/Headroom/         the WPF app: tray flyout, window, settings
windows/tests/                tests for Headroom.Core
windows/installer/            the Inno Setup installer
```

## Uninstall

**Windows:** Quit Headroom from its tray menu, then uninstall it from **Settings → Apps → Installed apps**. To also remove its settings and history, delete `%APPDATA%\Headroom`.

**macOS:**

1. Quit Headroom from its menu (the power button).
2. Delete `Headroom.app`.
3. Optionally remove its settings and history:

```sh
rm -rf ~/Library/Application\ Support/Headroom
defaults delete app.headroom.Headroom
```

## License

[MIT](LICENSE) © 2026 Vikrant Kumar
