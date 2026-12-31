# AltSpaces

Alt+Tab, but for macOS Spaces. Flip between desktops with **⌥ Tab** and give each one a name.

## Install

[Download the latest release](https://github.com/TamDBe/AltSpaces/releases/latest) or run `brew install --cask tamdbe/tap/altspaces`. Requires macOS 26 Tahoe or later. On first launch, AltSpaces explains the access it needs for switching and Mission Control names. You can also choose **Allow Access…** from the AltSpaces menu later.

## 1. Space Switcher

Press **⌥ Tab** to highlight the next Space in Mission Control. While holding **⌥**, press **Tab** to move forward or **⇧ Tab** to go back. Release **⌥** to switch.

![Switching Spaces with Option+Tab](docs/images/switcher.gif)

## 2. Name your Spaces

Organize your work with Space names. See your names in the menu bar and on Mission Control thumbnails.

![Custom names on Mission Control thumbnails](docs/images/names.png)

## 3. Label your desktops

Keep track of your spaces as you swipe through them. Turn on **Show Desktop Label** to show the current Space’s name on your desktop. Enable **Flash Name When Switching** to see it when swiping across desktops.

![Desktop names flash when switching Spaces](docs/images/label.gif)

To keep the name in front of your windows all the time, turn on **Show above windows** in **Settings → Labels**. To include full-screen apps, also turn on **Show above full-screen apps**.

![Desktop names stay in front of the windows on every Space](docs/images/label-floating.gif)

## Troubleshooting

- **⌥ Tab does nothing.** In **Settings → Switcher**, turn on **Space Switcher** and check the selected shortcut. If the AltSpaces menu shows **Allow Access…**, select it and enable AltSpaces in the System Settings page that opens. In Privacy & Security, that page is **Accessibility** on macOS 26, **Device Control and Data Access** on macOS 27.0 to 27.2, and **System & App Protection Override** from macOS 27.3, where AltSpaces needs access to all apps.
- **Names are missing in Mission Control.** Check Accessibility access and turn on **Show Space names in Mission Control** in **Settings → Switcher**. For full-screen apps, also turn on **Show full-screen app names**.

## Project information

[Privacy](docs/PRIVACY.md) · [Report a bug](https://github.com/TamDBe/AltSpaces/issues/new?template=bug_report.md) · [MIT License](LICENSE)
