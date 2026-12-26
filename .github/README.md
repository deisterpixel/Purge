<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../app/docs/logo-dark.png">
  <img src="../app/docs/logo-light.png" width="440" alt="Purge">
</picture>

**Free up disk space on your Mac, and see every file before it goes.**<br>
Finds caches, old project folders, installers and unused apps. Purge starts in preview mode and lists exactly what it would delete.

[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-1f7ed0)](../LICENSE)
[![Last commit](https://img.shields.io/github/last-commit/deisterpixel/Purge/purge-app?color=3fa34d)](https://github.com/deisterpixel/Purge/commits/purge-app)
![Status: prototype](https://img.shields.io/badge/status-prototype-e58e0a)
![macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-24292f?logo=apple&logoColor=white)<br>
![App: Swift](https://img.shields.io/badge/app-Swift-f05138?logo=swift&logoColor=white)
![Interface: SwiftUI](https://img.shields.io/badge/interface-SwiftUI-5c6bc0)
![Engine: Mole, Bash](https://img.shields.io/badge/engine-Mole_%28Bash%29-8a5cd6)
![Language: German](https://img.shields.io/badge/language-DE-168a8a)

<img src="../app/docs/hero.jpg" width="100%" alt="The Purge window with a map of the disk and the found caches. In front of it, a preview that lists three developer caches with 40.7 GB that would be deleted.">

<sub>Rendered from the app with sample data. The interface is in German.</sub>

[Features](#features) · [Install](#install) · [Preview and delete](#preview-and-delete) · [How it works](#how-it-works) · [Privacy](#privacy) · [Tests](#tests)

</div>

> [!NOTE]
> This is a working prototype. Cleaning up has been used on a real Mac: 4,300 entries, 98.7 GB. Uninstalling apps and moving large files to the Trash have only been tested in a sandbox. Apps that need an administrator password have not been tested. The storage map stalled once on a real home folder, probably while macOS was waiting for an answer to a permission request.

> [!WARNING]
> Purge deletes files. Everything in the clean-up area is deleted permanently, not moved to the Trash. Look at the preview and keep a backup.

Purge is an independent graphical app built on the open-source command line cleaner [Mole](https://github.com/tw93/mole). It is not affiliated with or endorsed by the Mole project. This repository is a fork: Purge lives in [`app/`](../app), and everything else is unmodified Mole code, described in [its own README](../README.md).

## Features

- **Clean up:** caches of apps, browsers and developer tools, logs, leftovers of deleted apps, `node_modules` and build folders, installers and the Trash.
- **Unused apps:** shows when you last opened each app and removes it together with the leftovers Mole finds. Personal app data stays.
- **Search and remove:** type a name and find the app, its folders, models and settings, even for tools that were never a Mac app, such as ComfyUI. Nothing is ticked for you, and folders in use are left alone.
- **Storage map:** shows which folders take up space and lists your largest files.
- **History:** every deletion, including those made with Mole in the terminal.
- **Preview first:** every path with its size, before anything is deleted.

<img src="../app/docs/map.png" width="100%" alt="The storage map: folders as tiles by size, and below them the three largest files">

## Requirements

- macOS 14 or later
- Xcode to build the app (there is no prebuilt download)

## Install

```bash
git clone https://github.com/deisterpixel/Purge.git
cd Purge
./app/scripts/build-app.sh
open app/build/Purge.app
```

You can move `Purge.app` to your Applications folder. It is signed with the first valid code signing identity in your keychain, or ad hoc if there is none.

Give Purge **Full Disk Access** in System Settings › Privacy & Security, then restart it. Without it, the Trash and some app caches are missing from the results.

## Preview and delete

1. Click **Mac prüfen** to search. This only reads.
2. Tick what may go. Your own files, such as installers, project folders and the Trash, are never ticked for you.
3. Click the orange button to see the preview.
4. To delete, switch from **Vorschau** (preview) to **Löschen** (delete) at the bottom left and confirm.

| What | Where it goes |
| --- | --- |
| Caches, logs, leftovers, project folders, installers, Trash contents | Deleted permanently |
| Apps with their leftovers, search results, large files from the storage map | Moved to the Trash |

## How it works

```
Purge.app (SwiftUI) ──► purge-engine.sh ──► Mole's own search and safety rules ──► preview or deletion
```

- Preview and deletion take the same path. Only the last step differs.
- An entry is deleted only if you ticked it, a fresh search still offers it and it has not changed since the first search. Only caches and logs may have changed.
- Purge always starts in preview mode. It never remembers the delete mode.
- Purge does not use `sudo`. For apps that belong to another user, it asks the Finder, and macOS asks for the password.

| Path | Content |
| --- | --- |
| `app/Sources/Purge` | The SwiftUI interface |
| `app/Sources/PurgeCore` | Engine protocol, disk scanner, categories |
| `app/engine` | The adapter between the app and Mole, and its tests |
| `app/scripts` | Build, tests, icon and README pictures |
| `bin`, `lib`, `mole` | The unmodified Mole core |

## Privacy

Purge has no account, no analytics and no network code of its own. During a search, Mole asks installed tools such as `npm`, `go` or `docker` where their caches are.

Logs are kept in `~/Library/Logs/mole` and temporary results in `~/.cache/mole`. They contain file paths and stay on your Mac.

## Tests

```bash
cd app
swift test                    # logic
./scripts/test-engine.sh      # search and deletion
./scripts/test-app-flow.sh    # the whole app: search, preview, delete, history
./scripts/make-readme-art.sh  # renders the pictures on this page
```

The engine and app tests really delete files, but only in a throwaway folder that `sandbox-exec` locks them into.

## Uninstall

Quit Purge and delete `Purge.app`. If you do not use Mole itself, you can also delete `~/Library/Logs/mole`, `~/.cache/mole` and `~/.config/mole`.

## License

[GPL-3.0](../LICENSE), like Mole. Purge comes without any warranty. The notices are in [`app/NOTICE.txt`](../app/NOTICE.txt).

---

"Mole" is a trademark of the Mole project. Mac, macOS, Finder and Xcode are trademarks of Apple Inc. Purge is not affiliated with either.
