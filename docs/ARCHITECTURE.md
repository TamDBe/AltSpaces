# AltSpaces: architecture

_As of December 2026, on macOS 26 Tahoe._

What the app does is in the [README](../README.md). This is how, and what macOS allows.

## Stack

A plain Swift package (no `.xcodeproj`), SwiftUI for the menu and Settings, AppKit for the
labels. Everything AltSpaces needs is a C or Objective-C API on macOS, which Swift calls
directly. `scripts/bundle.sh` wraps the binary in an app and signs it.

It is not sandboxed: private SkyLight calls and Accessibility rule that out, and with it the
Mac App Store.

## What macOS lets us do

There is **no public API for Spaces**. What AltSpaces knows comes from the private SkyLight
framework, from the Dock's accessibility elements, and from notifications.

| What | How | Notes |
|---|---|---|
| List Spaces per display, with a stable UUID | `SLSCopyManagedDisplaySpaces` | Names are stored by UUID |
| Know the current Space | the same list, plus `NSWorkspace.activeSpaceDidChangeNotification` | Only reported once the slide is over |
| Know where a slide is headed | `SLSSpaceGetTransform` | Undocumented; read many times a second |
| Put our own window on a Space | `SLSMoveWindowsToManagedSpace` | Works for our own windows only |
| Move another app's window to a Space | none | With SIP on, the calls do nothing |
| Switch Space | macOS's own shortcuts, sent as key presses; a simulated swipe for another display | Setting the Space through SkyLight leaves windows on the wrong one |
| Add or close a Space | pressing Mission Control's own buttons through Accessibility | Mission Control opens briefly |
| See Mission Control open, and its thumbnails | Accessibility on the Dock | Gives end positions, not the motion |

So AltSpaces **names** Spaces and takes you to them. Keeping windows apart is what Spaces do
by themselves; AltSpaces doesn't move other apps' windows.

SkyLight functions are looked up with `dlsym`, never linked: if a macOS update removes one,
a feature stops working instead of the app crashing at launch.

## Parts

```
App/          AltSpacesApp       the menu bar item, the menu and the Settings window
              AppState           wires everything together
              SwitchFlashCoordinator  passes Space changes to the flash labels
Spaces/       SkyLight           the private calls
              SpaceInfo          one Space
              SpaceMonitor       all Spaces, the current one, and where a slide is headed
              SpaceSlideWatcher  reads the slide
              SpaceSwitcher      goes to a Space
              Displays           display numbers, and how many the Mac supports
Model/        SpaceStore         names and styles, saved as JSON
Settings/     SettingsStore      every setting and its default (UserDefaults)
              SettingsView       the Settings window
              SpaceStyleEditor   the name editor
              SpaceProvisioner   adds, names and closes Spaces
              DefaultSpacePlan   which default name goes to which desktop
Permissions/  Accessibility
UI/           MenuBarLabel, MenuBarNames   the name in each display's menu bar
              MenuBarRightClick            a right-click opens the menu too
              MenuBarToolTip               the app's name when you rest on the item
              MenuView                     the menu
              DesktopLabelController       names on the wallpaper
              SpaceSwitchHUD               flash labels
              MissionControlLabel          names on the thumbnails
              MissionControlSlide          desktop labels during a swipe in Mission Control
              SpaceSwitcherPanel           the Space Switcher shortcut
```

## How the trickier things work

**Labels that slide along.** Each desktop and flash label is a window that belongs to one
Space, so the window server slides it with that Space. The flash label of a Space you aren't
on is left visible, ready to slide in; on arrival it fades, and it's restored once you leave.

**Desktop label on top.** The same windows, raised above app windows, also while Mission
Control is open. Its Spaces bar stays above them.

**Menu bar with several displays.** macOS copies one status item to every menu bar. Each copy
is a window of ours, so the item is left blank, as wide as the longest name, and every copy
gets a view that draws its own display's name.

**The name before you land.** At rest every Space has an offset of 0. During a slide they all
move, and the one coming in on the side it moves to is the destination. A swipe that turns
back is headed home again.

**Tooltip.** The item's copies on displays you aren't working on get no mouse events, so
there a global monitor follows the pointer and a small panel stands in for the tooltip.

**Right-click.** `MenuBarExtra` only answers to left clicks. A local event monitor takes
right-clicks and Control-clicks on the item first and presses its button instead.

**Any number of displays.** `Displays` numbers them: the main display is 1, the others count from
left to right (macOS lists them in no fixed order). The Spaces tab offers as many as the Mac
supports, which is one per display engine in the chip (`IOMobileFramebuffer` services); at least
as many as are connected or used in the list, and 4 if the Mac doesn't say. A label whose Space
moved to another display is made again there. With "Displays have separate Spaces" off, macOS
calls its one set of Spaces "Main"; it counts as the main display's.

**Adding Spaces on the right display.** Mission Control has a Spaces bar and an add button per
display. Where they are on screen doesn't say which display they belong to (a bar that isn't
expanded sits just outside of it), so they are found under that display's own element, by its ID.

**Names in Mission Control.** The window server tells when Mission Control starts opening, the
Dock's accessibility elements where the thumbnails are. When you add or close a Space, the
thumbnails start moving before accessibility says so; a burst of messages from the Dock
marks the moment, and the labels run the same animation from there (1 s when adding,
0.25 s when closing).

**Dragging a thumbnail.** Accessibility only tells which slot a dragged thumbnail would get. So
its label follows the Dock's own rule, from the same mouse events: picked up after 5 pt, corner on
whole points, stopping 16 pt from the ends of the Spaces bar, and free below it if the desktop
may leave the bar. The name keeps its size, also over another display. There accessibility gives
a wrong place and size for the thumbnail, so its place comes from the ones beside it.

**Swiping in Mission Control.** There the Dock moves only the wallpapers, not our windows. So
each label's text follows its wallpaper, read once per screen refresh and placed one frame
ahead to make up for the delay.

**Space Switcher.** A Carbon hot key opens Mission Control. The Spaces bar normally expands only
under the pointer, so AltSpaces tells the Dock, and only the Dock, that the pointer is there.

## Known limitations

- Much of this rests on undocumented behavior, measured on macOS 26. An update can break parts of it.
- Labels can be a frame late when you close a Space in Mission Control, and briefly off-center
  while your fingers move unevenly in a swipe there.
- Jumping over several Spaces shows each name in the menu bar in passing.
- Default names go by order: with "Overwrite names" on, rearranging desktops changes which
  name each one gets the next time they are applied.
- A name belongs to the Space it was given to: close that Space and a new one starts without it.
- AltSpaces can only go to a Space by sending macOS's shortcuts. If "Move left/right a space" and
  "Switch to Desktop N" are turned off in System Settings, switching from the menu doesn't work
  (except to another display).
