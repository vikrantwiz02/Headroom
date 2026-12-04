<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Headroom icon">
</p>

<h1 align="center">Headroom</h1>

<p align="center">
  A menu bar app that keeps free space on your Mac for your work.<br>
  It finds the build output, caches and dependencies that developer tools leave behind, and lets you clean them safely.
</p>

<p align="center">
  <a href="https://github.com/vikrantwiz02/Headroom/releases/latest"><strong>Download the latest release</strong></a>
  ·
  macOS 14 Sonoma or later · Apple Silicon and Intel
</p>

<p align="center">
  <img src="docs/images/menu-light.png" width="360" alt="Headroom menu bar dashboard in light mode">
  &nbsp;&nbsp;
  <img src="docs/images/menu-dark.png" width="360" alt="Headroom menu bar dashboard in dark mode">
</p>

## Why

If you build software on a Mac, the disk fills up quietly: `node_modules` in every project and worktree, `.next` build output, Go build and module caches, Xcode DerivedData, package manager downloads, and temp folders left by interrupted builds. One day a build fails because the disk is full.

Headroom lives in the menu bar, shows how much space you have, and gives that space back without you having to remember which folders are safe to delete.

## Features

- **Free space at a glance.** The menu bar shows how many GB are free. The icon changes to a warning when space runs low.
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
- **Opens at login**, with no Dock icon.

<p align="center">
  <img src="docs/images/window-overview.png" width="760" alt="Headroom window overview">
</p>

## What it cleans

| Category | Where | When cleaned | What happens after |
|---|---|---|---|
| Go build leftovers | `go-build*` and `go-link-*` folders in your temp folder | Automatically, daily | Nothing. Nothing uses them. |
| Next.js build output | `.next` folders in your project folders | One click | Recreated on the next `next build` or `next dev`. Folders changed in the last 2 hours are skipped, in case a dev server is running. |
| Go build cache | `go env GOCACHE`, cleaned with `go clean -cache` | One click | Next Go build is slower once. |
| Go module downloads | `go env GOMODCACHE`, cleaned with `go clean -modcache` | One click | Modules download again when needed. |
| Package caches | npm `_cacache`, `pnpm store prune`, `brew cleanup -s`, pip, Playwright browsers | One click | Downloaded again when needed. |
| Xcode build data | `~/Library/Developer/Xcode/DerivedData` | One click | Recreated on the next Xcode build. |
| node_modules folders | `node_modules` in your project folders | You review and confirm | Run your package manager's install before working on that project again. |
| App caches | Folders in `~/Library/Caches` (Apple's are never touched) | You review and confirm | Apps rebuild them. Apps that are open are marked, so you can quit them first. |
| Tool caches | Folders in `~/.cache` | You review and confirm | Tools download or rebuild them. |
| Xcode archives | `~/Library/Developer/Xcode/Archives` | You review and confirm | You can no longer re-upload or symbolicate those builds. |
| Large downloads | Files over 100 MB in `~/Downloads` | You review and confirm | **Moved to the Trash**, not deleted. |

Choose which folders count as project folders in **Settings**. By default Headroom uses common ones like `~/Documents`, `~/Developer`, `~/Projects` and `~/code` when they exist.

## Safety

Every delete passes a guard first. An item is skipped, and you are told why, if any of these is true:

- It is a symbolic link.
- Its name doesn't match its category (for example, a `node_modules` item that isn't named `node_modules`).
- It is outside the folders its own category is allowed to touch. Each category has its own folders: a Downloads file can never be removed through the node_modules category.
- It is one of the watched folders itself, rather than something inside it.

Other rules:
- Caches and build output are removed permanently, because moving them to the Trash wouldn't free any space.
- Your own files (large downloads) go to the Trash.
- Anything under "Review first", and anything that spans several categories, asks for confirmation and says what it will cost you.

Headroom never connects to the internet and collects no data.

## Install

1. Download `Headroom-x.y.z.dmg` from the [latest release](https://github.com/vikrantwiz02/Headroom/releases/latest).
2. Open it and drag **Headroom** to **Applications**.
3. Open Headroom. The first time, macOS will stop it (see the next section).

### First launch: "Apple could not verify Headroom"

Headroom is free and open source, and it isn't signed with a paid Apple Developer ID. On first launch macOS will show a warning. To open it anyway:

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

You need Xcode 16 or later (or a Swift 6 toolchain) on macOS 14 or later.

```sh
git clone https://github.com/vikrantwiz02/Headroom.git
cd Headroom
./scripts/build-app.sh --install    # runs the tests, builds a universal app, installs it to ~/Applications and opens it
```

Other commands:

```sh
swift test                          # run the test suite
./scripts/package-release.sh        # build the .dmg and .zip in ./dist, with checksums
```

### Project layout

```
Sources/HeadroomCore/   scanning, sizing, the safety guard, cleaning, schedules and history (no UI, fully tested)
Sources/Headroom/       the SwiftUI app: menu bar dashboard, window, settings
Tests/                  tests for HeadroomCore
scripts/                build, packaging and icon scripts
```

## Uninstall

1. Quit Headroom from its menu (the power button).
2. Delete `Headroom.app`.
3. Optionally remove its settings and history:

```sh
rm -rf ~/Library/Application\ Support/Headroom
defaults delete app.headroom.Headroom
```

## License

[MIT](LICENSE) © 2026 Vikrant Kumar
