# AltSpaces

A macOS menu bar app that gives your Spaces names, so you can tell them apart and
keep each one for its own work. macOS itself only calls them "Desktop 1", "Desktop 2"…

How it works inside, and what macOS does and doesn't allow:
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## What it does

**Names.** Every Space can have a name, font and color, and its own background color
in the menu bar. Click the pencil next to a Space in the menu to edit them. Fullscreen
Spaces can go by the name of their app.

**Menu bar.** Shows the name of the Space you're on (or its number and name, or only an
icon). With several displays, each menu bar shows its own display's Space. When you switch,
the new name shows as the slide starts.

- *Click* it (left, right or with Control) for the menu: all Spaces, grouped by display if you like. Click one to go there;
  point at one for an × that closes it (its windows move to another desktop). The
  desktop and flash labels below can be switched on and off here too.

**Labels.**

- *Desktop label*: the name in large type on the wallpaper, behind your windows, or always on
  top of them if you turn that on (clicks go through it).
- *Flash label*: the name over your apps as you arrive on a Space; it then fades out.
- *Mission Control*: the names on the thumbnails in the Spaces bar, moving along with them.

**Space Switcher.** ⌥Tab (or ⌥\` or ⌃⌥Tab) opens Mission Control with its thumbnails
showing. Keep holding the modifier and press the key again for the next Space (⇧ or ← for
the previous one, 1–9 to jump), then let go to switch. Esc closes it.

**Default Spaces.** A list of names for each display. Display 1 is the main one, the others
count from left to right; the list offers as many as your Mac supports. "Create Spaces Now" adds the desktops
that are missing and names them in order; AltSpaces can also do that each time it starts.
It never removes a Space.

## Settings

| Tab | What's there |
|---|---|
| General | Launch at login, what the menu bar and menu show, names in Mission Control, Space Switcher shortcut |
| Spaces | Default Spaces, creating them when AltSpaces starts, overwriting names you've set |
| Labels | Color, menu bar background (none by default), shadow, weight and position; opacity and size of the desktop and flash labels; the desktop label on top of windows; how long the flash label fades (0.5 s by default) |
| Advanced | Reset all settings, open the settings folder, version |

With "Overwrite names I've already set" on, creating Spaces (also at launch) renames your
desktops from the list, in order.

Names and styles are stored in `~/Library/Application Support/AltSpaces/spaces.json`,
settings in the `app.altspaces.AltSpaces` defaults.

## Requirements

- macOS 14 Sonoma or later. Developed and tested on macOS 26 Tahoe; other versions are
  untested.
- To build: Xcode 15 or later, or the Command Line Tools (`xcode-select --install`).

## Build and run

```sh
scripts/make-signing-identity.sh   # once, see below
scripts/bundle.sh                  # builds build/AltSpaces.app (release; or pass "debug")
open build/AltSpaces.app
```

macOS ties permissions to an app's signature. `make-signing-identity.sh` creates a
self-signed certificate, "AltSpaces Local Signing", in your login keychain (macOS asks for
your password), and `bundle.sh` signs every build with it, so permissions survive a
rebuild. Without any such certificate, builds are signed ad-hoc and you have to allow
AltSpaces again after each one. Changing to another certificate also means allowing it again.

## Install

Download the DMG from [Releases](https://github.com/TamDBe/AltSpaces/releases/latest) and
drag AltSpaces to Applications, or with Homebrew:

```sh
brew install --cask tamdbe/tap/altspaces
```

AltSpaces updates itself ("Check for Updates…" in its menu). Releasing a new version:
[docs/RELEASING.md](docs/RELEASING.md).

## Permissions

- **Accessibility**: needed for the names in Mission Control, the Space Switcher, switching
  Spaces from the menu, and adding or closing Spaces. The menu has a "Grant Accessibility
  access…" button while it's missing. Names in the menu bar and the labels on the desktop work
  without it.

Nothing else is needed; AltSpaces doesn't record the screen.

## Layout

```
Sources/AltSpaces/
  App/          entry point and wiring
  Spaces/       private SkyLight bindings, following and switching Spaces
  Model/        Space names and styles, and where they are stored
  Settings/     settings, the Settings window, the name editor, default Spaces
  Permissions/  Accessibility helpers
  UI/           menu bar, menu, labels, Mission Control, Space Switcher
```
