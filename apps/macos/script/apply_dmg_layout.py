#!/usr/bin/env python3
"""Write a headless macOS Finder .DS_Store for the HoloDisc drag-to-Applications DMG."""
import os
import sys
from ds_store import DSStore
from mac_alias import Alias


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(f"Usage: {sys.argv[0]} <mounted-volume-path> <bg-image-path-inside-volume>")

    volume_path = os.path.abspath(sys.argv[1])
    bg_path = os.path.abspath(sys.argv[2])
    ds_store_path = os.path.join(volume_path, ".DS_Store")

    alias_bytes = Alias.for_file(bg_path).to_bytes()

    # Window content size matches the 600x380 pt (1200x760 @2x) Retina background image;
    # add 28 pt for the standard macOS title bar with toolbar/statusbar hidden.
    win_width = 600
    win_height = 380 + 28

    with DSStore.open(ds_store_path, "w+") as d:
        d["."]["vSrn"] = ("long", 1)
        d["."]["vstl"] = ("type", b"icnv")
        d["."]["bwsp"] = {
            "ContainerShowSidebar": False,
            "PreviewPaneVisibility": False,
            "SidebarWidth": 0,
            "ShowPathbar": False,
            "ShowSidebar": False,
            "ShowStatusBar": False,
            "ShowTabView": False,
            "ShowToolbar": False,
            "WindowBounds": f"{{{{240, 220}}, {{{win_width}, {win_height}}}}}",
        }
        d["."]["icvp"] = {
            "arrangeBy": "none",
            "backgroundColorBlue": 0.082,
            "backgroundColorGreen": 0.055,
            "backgroundColorRed": 0.047,
            "backgroundImageAlias": alias_bytes,
            "backgroundType": 2,
            "gridOffsetX": 0.0,
            "gridOffsetY": 0.0,
            "gridSpacing": 100.0,
            "iconSize": 112.0,
            "labelOnBottom": True,
            "showIconPreview": True,
            "showItemInfo": False,
            "textSize": 13.0,
            "viewOptionsVersion": 1,
        }
        d["HoloDisc.app"]["Iloc"] = (168, 174)
        d["Applications"]["Iloc"] = (432, 174)

    print(f"Wrote Finder DMG layout to {ds_store_path}")


if __name__ == "__main__":
    main()
