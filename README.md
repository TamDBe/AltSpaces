# AltSpaces

A macOS menu bar app that makes Spaces easy to tell apart and quick to move between.
macOS calls them "Desktop 1", "Desktop 2"…; AltSpaces lets you call them what they're for.

## 1. Alt+Tab for Spaces

Press **⌥Tab** to open Mission Control with every Space's name on its thumbnail. Keep
holding ⌥ and press Tab again to move to the next Space (⇧ or ← goes back, 1–9 jumps),
then let go to switch. Esc cancels.

![Option-Tab opens Mission Control with the next Space highlighted; another Tab moves on, and letting go switches](docs/images/switcher.gif)

The shortcut can also be ⌥\` or ⌃⌥Tab.

## 2. Name your Spaces

Give every Space a name, and if you like a font, a color and a menu bar background.
The menu bar shows where you are (on each display, with several), and its menu lists
all your Spaces: click one to go there, or the pencil to rename it.

![Every Space's name on its Mission Control thumbnail, fullscreen apps included](docs/images/names.png)

Set up a list of default names per display in Settings › Spaces, and AltSpaces adds the
desktops you're missing and names them in order, now or each time it starts.

## 3. Label your desktops

The Space's name shows in large type on its wallpaper, so you know where you are at a
glance. As you arrive on a Space its name also flashes briefly over your windows.

![Switching through three Spaces: each name flashes over your windows as you arrive](docs/images/label.gif)

Both labels can be turned off, and their size, opacity, weight and position changed in
Settings › Labels.

## Install

Download the DMG from [Releases](https://github.com/TamDBe/AltSpaces/releases/latest) and
drag AltSpaces to Applications, or use Homebrew:

```sh
brew install --cask tamdbe/tap/altspaces
```

AltSpaces updates itself ("Check for Updates…" in its menu). It needs macOS 14 Sonoma or
later. It's tested on macOS 26 Tahoe only: on Sonoma and Sequoia it should run, but the names
in Mission Control may sit or animate slightly off, since that is tuned to Tahoe.

**Accessibility access** is needed for the Space Switcher, names in Mission Control and
adding or closing Spaces. The menu bar names and desktop labels work without it.

## Settings

| Tab | |
|---|---|
| General | Launch at login, what the menu bar and menu show, reset |
| Switcher | The Space Switcher shortcut, names in Mission Control |
| Spaces | Default names per display, creating missing Spaces |
| Labels | Color, weight and position; the desktop and flash labels |

<img src="docs/images/settings-general.png" width="400" alt="The General tab of AltSpaces Settings">

Names and styles are kept in `~/Library/Application Support/AltSpaces/spaces.json`,
settings in the `app.altspaces.AltSpaces` defaults.

## Build from source

Needs Xcode 15 or later, or the Command Line Tools (`xcode-select --install`).

```sh
scripts/make-signing-identity.sh   # once
scripts/bundle.sh                  # builds build/AltSpaces.app
open build/AltSpaces.app
```

The first script creates a self-signed certificate, "AltSpaces Local Signing", in your
login keychain. `bundle.sh` signs every build with it so macOS keeps the Accessibility
permission across rebuilds; without it you have to allow AltSpaces again after each build.
