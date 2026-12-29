# The DMG's window: AltSpaces on the left, Applications to drag it to on the
# right. Read by dmgbuild, which scripts/make-dmg.sh runs.
import os

app = defines["app"]  # noqa: F821 (dmgbuild provides it)
app_name = os.path.basename(app)

format = "UDZO"
filesystem = "HFS+"

files = [app]
symlinks = {"Applications": "/Applications"}

# The mounted disk shows the app's own icon.
icon = os.path.join(app, "Contents/Resources/AppIcon.icns")

# With background@2x.png next to it, for Retina screens. Finder draws icon names
# in dark text over a picture, in dark mode too, so it stays light. It is 40 pt
# taller than the window's content, in case a title bar is shorter.
background = "packaging/dmg/background.png"

# The height includes the title bar (32 pt on macOS 27);
# the content is 660 x 400.
window_rect = ((200, 200), (660, 432))
default_view = "icon-view"
icon_size = 128
text_size = 13
icon_locations = {
    app_name: (180, 190),
    "Applications": (480, 190),
}
