#!/usr/bin/env python3
"""Configure PocketLink's generated Android project for selectable launcher icons.

Flutter's Android host project is generated during CI, so this script applies the
launcher aliases and their vector assets after `flutter create`.
"""
from pathlib import Path
import re
import xml.etree.ElementTree as ET

ROOT = Path("android/app/src/main")
MANIFEST = ROOT / "AndroidManifest.xml"
ANDROID = "{http://schemas.android.com/apk/res/android}"

ICONS = {
    "horizontal_link": ("LauncherHorizontalLink", "ic_launcher_horizontal_link", [
        ("M18,50 L38,32 C48,23 58,23 68,33 L82,47", "#B8C4FF", 11),
        ("M18,53 L32,67 C42,77 52,77 62,67 L82,49", "#B8C4FF", 11),
    ]),
    "diagonal_fusion": ("LauncherDiagonalFusion", "ic_launcher_diagonal_fusion", [
        ("M28,24 L20,34 C12,45 20,55 30,65 L42,77", "#B8C4FF", 10),
        ("M72,76 L80,66 C88,55 80,45 70,35 L58,23", "#B8C4FF", 10),
        ("M35,65 L65,35", "#536DFE", 9),
    ]),
    "color_reversal": ("LauncherColorReversal", "ic_launcher_color_reversal", [
        ("M22,50 C22,30 43,23 54,38 L68,52", "#536DFE", 11),
        ("M78,50 C78,70 57,77 46,62 L32,48", "#B8C4FF", 11),
    ]),
    "circuit_link": ("LauncherCircuitLink", "ic_launcher_circuit_link", [
        ("M18,32 L35,32 L44,42 L44,58 L35,68 L18,68", "#B8C4FF", 10),
        ("M82,32 L65,32 L56,42 L56,58 L65,68 L82,68", "#536DFE", 10),
    ]),
    "dual_tone": ("LauncherDualTone", "ic_launcher_dual_tone", [
        ("M20,57 C20,40 34,28 48,42 L58,52", "#536DFE", 12),
        ("M80,43 C80,60 66,72 52,58 L42,48", "#B8C4FF", 12),
    ]),
    "p_link_monogram": ("LauncherPLinkMonogram", "ic_launcher_p_link_monogram", [
        ("M28,78 L28,24 L54,24 C80,24 80,55 54,55 L36,55", "#B8C4FF", 11),
        ("M48,68 L70,68 L78,60", "#536DFE", 8),
    ]),
    "magnetic_link": ("LauncherMagneticLink", "ic_launcher_magnetic_link", [
        ("M18,34 L39,34 C48,34 48,43 48,50 C48,57 48,66 39,66 L18,66", "#B8C4FF", 11),
        ("M82,34 L61,34 C52,34 52,43 52,50 C52,57 52,66 61,66 L82,66", "#536DFE", 11),
    ]),
    "pocket_link": ("LauncherPocketLink", "ic_launcher_pocket_link", [
        ("M25,38 L40,25 L60,25 L75,38 L75,62 L60,75 L40,75 L25,62 Z", "#B8C4FF", 9),
        ("M37,50 L63,50", "#536DFE", 9),
        ("M50,37 L50,63", "#536DFE", 9),
    ]),
}


def vector_xml(paths):
    parts = [
        '<?xml version="1.0" encoding="utf-8"?>',
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"',
        '    android:width="108dp" android:height="108dp"',
        '    android:viewportWidth="100" android:viewportHeight="100">',
        '    <path android:fillColor="#080A12" android:pathData="M0,0h100v100h-100z"/>',
    ]
    for data, color, width in paths:
        parts.append(
            f'    <path android:fillColor="@android:color/transparent" '
            f'android:pathData="{data}" android:strokeColor="{color}" '
            f'android:strokeWidth="{width}" android:strokeLineCap="round" '
            f'android:strokeLineJoin="round"/>'
        )
    parts.append("</vector>")
    return "\n".join(parts) + "\n"


def main():
    if not MANIFEST.exists():
        raise SystemExit(f"Generated Android manifest not found: {MANIFEST}")

    tree = ET.parse(MANIFEST)
    manifest = tree.getroot()
    application = manifest.find("application")
    if application is None:
        raise SystemExit("Android manifest has no application element.")

    launcher_filter = re.compile(
        r"<intent-filter>\s*<action\s+android:name=\"android.intent.action.MAIN\"\s*/>\s*"
        r"<category\s+android:name=\"android.intent.category.LAUNCHER\"\s*/>\s*</intent-filter>",
        re.MULTILINE,
    )
    activity_found = False
    for activity in application.findall("activity"):
        name = activity.get(ANDROID + "name", "")
        if name.endswith(".MainActivity") or name == "io.github.augztn.pocketlink.MainActivity":
            activity_found = True
            for child in list(activity):
                if child.tag == "intent-filter":
                    actions = {node.get(ANDROID + "name") for node in child.findall("action")}
                    categories = {node.get(ANDROID + "name") for node in child.findall("category")}
                    if "android.intent.action.MAIN" in actions and "android.intent.category.LAUNCHER" in categories:
                        activity.remove(child)
    if not activity_found:
        raise SystemExit("Could not find generated .MainActivity in Android manifest.")

    for alias, _, _ in ICONS.values():
        for existing in application.findall("activity-alias"):
            if existing.get(ANDROID + "name", "").endswith("." + alias):
                application.remove(existing)

    for index, (alias, drawable, _) in enumerate(ICONS.values()):
        node = ET.SubElement(application, "activity-alias", {
            ANDROID + "name": "." + alias,
            ANDROID + "targetActivity": ".MainActivity",
            ANDROID + "enabled": "true" if index == 0 else "false",
            ANDROID + "exported": "true",
            ANDROID + "icon": "@drawable/" + drawable,
            ANDROID + "label": "PocketLink",
        })
        intent = ET.SubElement(node, "intent-filter")
        ET.SubElement(intent, "action", {ANDROID + "name": "android.intent.action.MAIN"})
        ET.SubElement(intent, "category", {ANDROID + "name": "android.intent.category.LAUNCHER"})

    ET.register_namespace("android", "http://schemas.android.com/apk/res/android")
    tree.write(MANIFEST, encoding="utf-8", xml_declaration=True)

    drawable_dir = ROOT / "res" / "drawable"
    drawable_dir.mkdir(parents=True, exist_ok=True)
    for _, drawable, paths in ICONS.values():
        (drawable_dir / f"{drawable}.xml").write_text(vector_xml(paths), encoding="utf-8")

    print(f"Configured {len(ICONS)} PocketLink launcher icon aliases; horizontal_link is the default.")


if __name__ == "__main__":
    main()
