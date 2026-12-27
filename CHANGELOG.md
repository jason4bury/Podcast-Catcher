# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.03] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Shows and episodes, Downloads, Playing, More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.02] - 2026-12-26

### Changed
- Behind the scenes only: notes in the code now explain each place where the app ignores a problem on purpose (for example when it can't read the Windows light or dark setting, it simply uses the light look). Nothing works differently.
- Easier-to-see scrollbars in the light look: the scrollbar handle is darker, so it stands out from the page. The dark look is unchanged.

## [1.01] - 2026-12-25

### Changed
- **Help** now names every button: the -15s and +30s skip buttons, Check this show for new episodes, Copy its feed link, Cancel the download and Copy the episode's link.

## [1.00] - 2026-12-16
First release.

### Added
- Add a podcast by searching Apple's free podcast directory (iTunes Search API: no key, no account), with pictures, episode counts and the latest date, or by pasting its RSS feed link (itpc:// and feed:// links work too).
- OPML import (podcasts you already follow are skipped) and export.
- Your shows on the left with their pictures and "N new" / "Up to date", plus a New episodes list gathering new episodes from every show. Search box with a Clear button (Esc clears it too) for shows and episodes.
- Episodes of the picked show with date, length, New badge, Downloaded tick, time left if started, and a hover description. Show: All episodes / New / Downloaded / Not played yet / Started; big shows list 200 at a time with Show more.
- Check now (all shows, in the background), Check this show, and an optional check when the app starts (on by default). Subscribing marks only the newest episode New. Feeds that have moved (itunes:new-feed-url) are followed.
- Background downloads, two at a time, with progress on each episode and a downloads bar (Pause all / Resume all / Cancel all). Pause and Resume carry on from where they stopped when the server allows it (and start again if the server would send a different file); unfinished downloads carry on next time (downloads.json).
- Files saved as `<folder>\<Show>\<yyyy-mm-dd> <Episode title>.<ext>` with safe names; the folder is Music\Podcasts unless Settings says otherwise.
- Per show: Download new episodes by itself (off by default; never the back catalogue) and Keep all downloads or the newest 1/3/5/10/20/50 (older ones go to the Recycle Bin).
- Player: back 15 seconds, play/pause, forward 30 seconds, position slider, time played and left, speed 0.75x-2x, volume; plays downloaded files or streams episodes that aren't downloaded. Remembers where you stopped in each episode, carries on a few seconds back, and marks finished episodes Played.
- Right-click menus: play, download, pause/cancel a download, mark played/not played and new/not new, show the file, copy the link, move the file to the Recycle Bin; for shows, check, mark all as seen, open the folder, copy the feed link, unsubscribe (downloads kept unless you tick the box).
- Peacock colour (#0F6E8C), Light / Dark / Follow Windows look, slim scroll bars, a solid multi-size taskbar icon (a white microphone with sound waves), "Podcast Catcher v1.00" in the title bar, Help (F1), About, Settings that stay open after Save, Windows 11 folder picker, and a window that remembers its size and place.
- Settings and data in %APPDATA%\Podcast Catcher; show pictures in %LOCALAPPDATA%\Podcast Catcher.
