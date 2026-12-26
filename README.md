<p align="center">
  <img src="assets/Folder-Compare-And-Sync.png" alt="Folder Compare and Sync icon" width="128">
</p>

# Folder Compare and Sync

Compare two folders and copy across what is missing or newer.

![Version](https://img.shields.io/badge/version-v1.01-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Folder-Compare-And-Sync)

## ✨ Features

Folder Compare and Sync is a PowerShell/WPF tool that looks through two folders, for example a music folder and its copy on a NAS, shows what's different and copies across what you choose.

- **Every difference sorted**: Only on the left, Only on the right, Newer on the left, Newer on the right, Different and Same, each with how many files and how big. Folders inside are looked through too.
- **Name, size and date**, with times within 2 seconds counted as the same (memory cards and many NAS boxes only keep times to 2 seconds). Or also compare what's inside every same-size file, to catch files changed without their date changing.
- **Copy either way**: tick the files and copy them left to right or right to left. Dates are kept, and a file only goes in place once it has copied completely, so a cancelled or failed copy never leaves half a file behind.
- **Sync both ways**: copies everything missing or older on either side to the other side in one go, and never deletes anything.
- **Recycle on either side**: ticked files go to the Recycle Bin. On a network folder (no Recycle Bin) it tells you first that they'll be deleted for good.
- **Checks there's room** and says how many files and how much space before it starts. A progress bar and Cancel while it works.
- **Saved pairs**: keep two folders and their skip list under a name and pick them again later.
- **Skip list**: leave out names like `*.tmp`. Thumbs.db, desktop.ini, .DS_Store and Windows' Recycle Bin folders are always skipped.
- **Light or dark**: Light, Dark or the same as Windows.

## 🖼️ Screenshots

![Folder Compare and Sync, light look](docs/screenshots/main-window.png)

![Folder Compare and Sync, dark look](docs/screenshots/dark.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- Read access to both folders, and write access to the side you copy to. Network folders (`\\server\share` or a mapped drive) work.
## 📦 Installation

1. Download `Folder-Compare-and-Sync-v1.01.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Folder Compare and Sync.cmd** in the unzipped folder. It makes a **Folder Compare and Sync** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Folder Compare and Sync.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry (if the version lives in a file of its own, add `"VersionFile": "src\\<file>.ps1"` to `build.json`; that file can call it `$script:<Name>Version`), runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Folder Compare and Sync v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Folder Compare and Sync.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start Folder Compare and Sync (the shortcut, the Start menu, or **Folder Compare and Sync.cmd**).
2. Choose the **Left folder** and the **Right folder** (Browse, or type or paste a path), then press **Compare** (or **F5**).
3. Click a group above the list (Only on the left, Newer on the right ...) to see those files. They start ticked; untick any you want left alone, or use **Tick all** and **Tick none**.
4. Press **Copy to the right** or **Copy to the left**, or **Recycle on the left** or **Recycle on the right**. It asks first and says how much.
5. Or press **Sync both ways** to bring both folders up to date without deleting anything. Right-click a file to open its folder; **F1** opens Help.

## ⚙️ Configuration

Next to the folders: **Times within 2 seconds count as the same**, **Also compare what's inside files (slow)** and **Skip these** (names separated by semicolons; `*` stands for any letters). **Save pair...** keeps the folders and skip list under a name. **Look** is at the bottom right.

**Where settings live:** `%APPDATA%\Folder Compare and Sync\` holds `settings.json` (the look and the last folders and options), `pairs.json` (saved pairs) and a log of what was copied and recycled. Nothing is ever kept inside the repo or the `Builds\` folder, and nothing is sent anywhere.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).