<p align="center">
  <img src="assets/Podcast-Catcher.png" alt="Podcast Catcher icon" width="128">
</p>

# Podcast Catcher

Subscribe to free podcasts, download new episodes and listen with resume.

![Version](https://img.shields.io/badge/version-v1.03-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Podcast-Catcher)

## ✨ Features

Podcast Catcher is a PowerShell/WPF podcast app for Windows. It follows the podcasts you like, finds their new episodes, downloads them into a folder for each show and plays them with a player that remembers where you stopped. Everything it uses is free: no account, no sign-in, no API key and no paid services.

- **Find podcasts by name**: Add a podcast searches Apple's free podcast directory (the iTunes Search API) and shows what it finds with pictures, the number of episodes and when the latest came out. Click **Subscribe** beside the one you want.
- **Or paste a feed link**: any podcast's RSS feed works, wherever it's hosted.
- **OPML import and export**: bring your subscriptions over from another podcast app, or keep a backup of them.
- **Your shows at a glance**: each podcast with its picture and **N new** or **Up to date**. **New episodes** at the top gathers the new episodes from all your shows in one list. A search box (with a Clear button) finds a show or an episode.
- **Episodes**: date, length, a **New** badge until you play it, **Downloaded** with a tick, how much is left if you've started it, and what it's about when you hover over it. Show all episodes, just New ones, Downloaded, Not played yet or Started.
- **Check now** looks at all your podcasts for new episodes, in the background; it also checks when the app starts (you can turn that off). Subscribing marks only the newest episode New, so a show's back catalogue doesn't swamp you.
- **Downloads in the background**, two at a time, with a progress bar on each episode and a bar showing what's downloading and what's waiting. **Pause**, **Resume**, **Cancel**, **Pause all** and **Cancel all**. A paused download carries on from where it stopped, and unfinished downloads carry on the next time you start the app.
- **Tidy file names**: `<your folder>\<Show>\<yyyy-mm-dd> <Episode title>.mp3`, with any characters Windows doesn't allow left out.
- **Per show**: **Download new episodes by itself** (off unless you turn it on) and **Keep** all downloads or only the newest 1, 3, 5, 10, 20 or 50 (older ones go to the Recycle Bin, never deleted outright).
- **The player**: back 15 seconds, play/pause, forward 30 seconds, a slider through the episode, time played and left, speed from 0.75x to 2x (keeping the normal pitch) and volume. It plays downloaded episodes from your PC and the others straight from the internet.
- **Remembers where you stopped** in every episode and carries on from there; episodes you finish are marked **Played**.
- **Right-click an episode** to mark it played or not, new or not, show its file, copy its link, or move its file to the Recycle Bin.
- **Light, dark or the same as Windows**, slim scroll bars, keyboard keys (Space, Left, Right, F1 and your media keys), Help and About. It remembers the window's size and place, the speed and the volume.

## 🖼️ Screenshots

![Podcast Catcher playing a downloaded episode](docs/screenshots/main-window.png)

![The dark look, with a paused download](docs/screenshots/main-window-dark.png)

*The podcasts in the screenshots are public podcasts, shown as an example; they belong to their makers.*

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- An internet connection to search, check for new episodes and download them. Downloaded episodes play without one.

## 📦 Installation

1. Download `Podcast-Catcher-v1.02.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Podcast Catcher.cmd** in the unzipped folder. It makes a **Podcast Catcher** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Podcast Catcher.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Podcast Catcher v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Podcast Catcher.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

`tools\Make-Icon.ps1 -Colour '#RRGGBB'` draws the icon in the app's colour; it isn't part of the release.

## 🚀 Usage

1. Start Podcast Catcher (the shortcut, the Start menu, or **Podcast Catcher.cmd**).
2. Click **Add a podcast**, type a podcast's name and press Enter, then click **Subscribe** beside the one you want. (Or paste its RSS feed link into the box underneath and click **Add**.)
3. Click the show on the left to see its episodes. Click **Download** beside an episode, or the play button to play it straight away.
4. Click **Check now** whenever you like to look for new episodes; new ones are marked **New**.
5. Close it whenever you like: next time, each episode carries on from where you stopped.

## ⚙️ Configuration

Everything is set in **Settings**: the folder episodes are saved in (Browse picks it; Open shows it), whether to check for new episodes when the app starts, whether new subscriptions download their new episodes by themselves, and the look (Light, Dark or the same as Windows). Settings stays open after Save.

Episodes are saved in the **Podcasts** folder in your **Music** folder unless you pick another one. Each show's own choices (download new episodes by itself, how many downloads to keep) are above its episodes.

**Where settings live:** your settings, the podcasts you follow and where you stopped in each episode are in `%APPDATA%\Podcast Catcher\` (`settings.json`, `podcasts.json` and `downloads.json`). The show pictures it keeps are in `%LOCALAPPDATA%\Podcast Catcher\`. They stay on your PC and are never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch them. The app only talks to Apple's podcast search (when you search) and to the podcasts' own servers.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Podcast search by Apple's free [iTunes Search API](https://performance-partners.apple.com/search-api). Podcasts belong to their makers.

Created by Jason Rhodes, built with Claude (Anthropic).
