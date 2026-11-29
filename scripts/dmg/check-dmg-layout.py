# Checks that a built elfhub DMG opens to the intended window: the
# drag-to-Applications background, 100 pt icons at the arrow's two ends, a
# 660×400 window and the app's icon on the volume. scripts/release.sh runs it
# right after building the DMG, before notarizing, so a DMG that would open
# as a plain white window stops the release instead of shipping.
#
# (The 2026-11-18 release shipped exactly that: create-dmg's Finder step
# saved only the icon positions and still exited 0.)
#
# Usage, with the venv's python (it needs the ds_store module dmgbuild
# brings along):
#   python3 scripts/dmg/check-dmg-layout.py <path to .dmg> <app name>
#
# Keep the expected values in step with scripts/dmg/dmg-settings.py and
# scripts/dmg/make-dmg-background.swift.

import os
import plistlib
import subprocess
import sys
import tempfile

from ds_store import DSStore

EXPECTED_WINDOW_WIDTH_IN_POINTS = 660
EXPECTED_WINDOW_HEIGHT_IN_POINTS = 400
EXPECTED_ICON_SIZE_IN_POINTS = 100
EXPECTED_APP_ICON_CENTER = (160, 195)
EXPECTED_APPLICATIONS_ICON_CENTER = (500, 195)
# dmgbuild copies the background to the volume root under this hidden name.
EXPECTED_BACKGROUND_FILE = ".background.tiff"
# Finder's "picture" background type in the icon view settings
# (0 is the default white, 1 a plain color).
FINDER_PICTURE_BACKGROUND_TYPE = 2


def read_window_bounds_size(window_bounds_text):
    # Finder stores the window frame as "{{left, top}, {width, height}}".
    numbers_in_bounds = [
        int(float(number_text))
        for number_text in window_bounds_text.replace("{", " ").replace("}", " ").replace(",", " ").split()
    ]
    return numbers_in_bounds[2], numbers_in_bounds[3]


def read_finder_setting(desktop_services_store, item_name, setting_code):
    try:
        return desktop_services_store[item_name][setting_code]
    except KeyError:
        return None


def check_mounted_volume(mount_point_path, app_name):
    layout_problems = []
    app_bundle_name = app_name + ".app"

    for required_item_name in [app_bundle_name, "Applications", EXPECTED_BACKGROUND_FILE, ".VolumeIcon.icns", ".DS_Store"]:
        if not os.path.lexists(os.path.join(mount_point_path, required_item_name)):
            layout_problems.append(f"{required_item_name} is missing from the volume")
    if not os.path.islink(os.path.join(mount_point_path, "Applications")):
        layout_problems.append("Applications isn't a link to /Applications")
    # Without these two there are no window settings to check.
    if not os.path.exists(os.path.join(mount_point_path, ".DS_Store")) or not os.path.exists(
        os.path.join(mount_point_path, app_bundle_name)
    ):
        return layout_problems

    with DSStore.open(os.path.join(mount_point_path, ".DS_Store"), "r") as desktop_services_store:
        icon_view_settings = read_finder_setting(desktop_services_store, ".", "icvp")
        window_settings = read_finder_setting(desktop_services_store, ".", "bwsp")
        app_icon_location = read_finder_setting(desktop_services_store, app_bundle_name, "Iloc")
        applications_icon_location = read_finder_setting(desktop_services_store, "Applications", "Iloc")

    # ds_store returns these two either already decoded or as raw plist bytes.
    if isinstance(icon_view_settings, (bytes, bytearray)):
        icon_view_settings = plistlib.loads(icon_view_settings)
    if isinstance(window_settings, (bytes, bytearray)):
        window_settings = plistlib.loads(window_settings)

    if not icon_view_settings:
        layout_problems.append("the window has no icon view settings")
    else:
        if icon_view_settings.get("backgroundType") != FINDER_PICTURE_BACKGROUND_TYPE:
            layout_problems.append(
                f"the window has no background picture (backgroundType {icon_view_settings.get('backgroundType')})"
            )
        if not icon_view_settings.get("backgroundImageAlias"):
            layout_problems.append("the window's background picture isn't linked (no backgroundImageAlias)")
        if icon_view_settings.get("iconSize") != EXPECTED_ICON_SIZE_IN_POINTS:
            layout_problems.append(
                f"icons are {icon_view_settings.get('iconSize')} pt, expected {EXPECTED_ICON_SIZE_IN_POINTS}"
            )

    if not window_settings or "WindowBounds" not in window_settings:
        layout_problems.append("the window has no saved size")
    else:
        window_size = read_window_bounds_size(window_settings["WindowBounds"])
        expected_window_size = (EXPECTED_WINDOW_WIDTH_IN_POINTS, EXPECTED_WINDOW_HEIGHT_IN_POINTS)
        if window_size != expected_window_size:
            layout_problems.append(f"the window is {window_size[0]}×{window_size[1]}, expected 660×400")
        if window_settings.get("ShowToolbar") or window_settings.get("ShowSidebar"):
            layout_problems.append("the window shows a toolbar or sidebar")

    if app_icon_location is None or tuple(app_icon_location) != EXPECTED_APP_ICON_CENTER:
        layout_problems.append(f"{app_bundle_name} sits at {app_icon_location}, expected {EXPECTED_APP_ICON_CENTER}")
    if applications_icon_location is None or tuple(applications_icon_location) != EXPECTED_APPLICATIONS_ICON_CENTER:
        layout_problems.append(
            f"Applications sits at {applications_icon_location}, expected {EXPECTED_APPLICATIONS_ICON_CENTER}"
        )

    return layout_problems


def main():
    if len(sys.argv) != 3:
        print("usage: check-dmg-layout.py <path to .dmg> <app name>", file=sys.stderr)
        return 2
    disk_image_path, app_name = sys.argv[1], sys.argv[2]

    with tempfile.TemporaryDirectory(prefix="elfhub-dmg-check-") as mount_point_path:
        # Read-only and hidden from Finder, so checking never changes the DMG
        # (which is already signed) and no window pops up.
        # (hdiutil's own warnings are shown only if attaching fails: newer
        # macOS prints a deprecation notice for these flags, but
        # `diskutil image` doesn't exist on every macOS the release may run on.)
        attach_result = subprocess.run(
            ["hdiutil", "attach", "-readonly", "-nobrowse", "-noverify", "-noautoopen",
             "-mountpoint", mount_point_path, disk_image_path],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
        )
        if attach_result.returncode != 0:
            print(attach_result.stderr, file=sys.stderr, end="")
            print(f"❌ Couldn't open {disk_image_path} to check its window.", file=sys.stderr)
            return 1
        try:
            layout_problems = check_mounted_volume(mount_point_path, app_name)
        finally:
            subprocess.run(
                ["hdiutil", "detach", "-quiet", mount_point_path], check=False, stderr=subprocess.DEVNULL
            )

    if layout_problems:
        print(f"❌ {os.path.basename(disk_image_path)} wouldn't open to the drag-to-Applications window:")
        for layout_problem in layout_problems:
            print(f"   • {layout_problem}")
        return 1

    print(f"   ✅ DMG window checks out: background, {EXPECTED_ICON_SIZE_IN_POINTS} pt icons on the arrow, "
          f"{EXPECTED_WINDOW_WIDTH_IN_POINTS}×{EXPECTED_WINDOW_HEIGHT_IN_POINTS}, volume icon")
    return 0


if __name__ == "__main__":
    sys.exit(main())
