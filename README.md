# AltSpaces

Alt+Tab, but for macOS Spaces. Flip between desktops with **⌥ Tab** and give each one a name.

## Install

[Download the latest release](https://github.com/TamDBe/AltSpaces/releases/latest) or run `brew install --cask tamdbe/tap/altspaces`. Requires macOS 14 or later. To enable switching and Mission Control names, open the AltSpaces menu and choose **Allow Accessibility Access…**.

## 1. Space Switcher

Press **⌥ Tab** to highlight the next Space in Mission Control. While holding **⌥**, press **Tab** to move forward or **⇧ Tab** to go back. Release **⌥** to switch.

![Switching Spaces with Option+Tab](docs/images/switcher.gif)

## 2. Name your Spaces

Organize your work with Space names. See your names in the menu bar and on Mission Control thumbnails.

![Custom names on Mission Control thumbnails](docs/images/names.png)

## 3. Label your desktops

Keep track of your spaces as you swipe through them. Turn on **Show Desktop Label** to show the current Space’s name on your desktop. Enable **Flash Name When Switching** to see it when swiping across desktops.

![Desktop names flash when switching Spaces](docs/images/label.gif)

## Troubleshooting

- **⌥ Tab does nothing.** In **Settings → Switcher**, turn on **Space Switcher** and check the selected shortcut. If the AltSpaces menu shows **Allow Access…**, select it and enable AltSpaces in the System Settings page that opens. In Privacy & Security, that page is **Accessibility** up to macOS 26, **Device Control and Data Access** on macOS 27.0 to 27.2, and **System & App Protection Override** from macOS 27.3, where AltSpaces needs access to all apps.
- **Names are missing in Mission Control.** Check Accessibility access and turn on **Show Space names in Mission Control** in **Settings → Switcher**. For full-screen apps, also turn on **Show full-screen app names**.
- **Mission Control names look slightly out of place.** Label placement was tested on macOS 26 Tahoe and may be slightly off on macOS 14 Sonoma or macOS 15 Sequoia. You can still use **Show Desktop Label** to see the current Space’s name.
