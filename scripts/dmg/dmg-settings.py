# dmgbuild settings for the elfhub DMG window: the app on the left, an arrow
# (drawn into the background) and the Applications folder on the right.
#
# scripts/release.sh runs it as:
#   dmgbuild -s scripts/dmg/dmg-settings.py \
#       -D app_path=<exported elfhub.app> -D background=<dmg-background.tiff> \
#       elfhub <output.dmg>
#
# Why dmgbuild and not create-dmg: create-dmg asks Finder (through
# AppleScript) to set the window's background, icon size and size, and on
# macOS 26 and later Finder drops those settings and saves only the icon
# positions, without failing. dmgbuild writes the window settings (.DS_Store)
# and the background's alias itself, with no Finder involved, so every build
# gets the same window.
#
# The window size and icon positions must match the drawing in
# scripts/dmg/make-dmg-background.swift (and the checks in
# scripts/dmg/check-dmg-layout.py). Change all three together.

import os.path

# `defines` is filled in by dmgbuild from the -D arguments.
exported_app_path = defines["app_path"]  # noqa: F821
background_image_path = defines["background"]  # noqa: F821
app_bundle_name = os.path.basename(exported_app_path)

# ── Contents ─────────────────────────────────────────────────────────────────

files = [exported_app_path]
symlinks = {"Applications": "/Applications"}
hide_extensions = [app_bundle_name]

# The mounted volume shows the app's own icon instead of a plain disk.
icon = os.path.join(exported_app_path, "Contents", "Resources", "AppIcon.icns")

# ── Image format ─────────────────────────────────────────────────────────────

# zlib-compressed and read-only, as the DMG has always been.
format = "UDZO"
filesystem = "HFS+"
# Room for the app plus slack; dmgbuild shrinks the final image to fit.
size = None

# ── Window ───────────────────────────────────────────────────────────────────

background = background_image_path
# ((left, top), (width, height)) in points, from the screen's top-left.
window_rect = ((200, 120), (660, 400))
default_view = "icon-view"

show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
sidebar_width = 180

# ── Icon view ────────────────────────────────────────────────────────────────

arrange_by = None
label_pos = "bottom"
text_size = 13
icon_size = 100
show_icon_preview = False
show_item_info = False
include_icon_view_settings = True
include_list_view_settings = False

# Icon centers, measured from the window's top-left. The arrow in the
# background runs between these two points.
icon_locations = {
    app_bundle_name: (160, 195),
    "Applications": (500, 195),
}
