#!/usr/bin/env python3
"""Check PocketLink's first-party GPL metadata and required legal notices."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
checks = {
    "root GPL-3.0 license": (
        ROOT / "LICENSE",
        lambda s: s.startswith("GNU GENERAL PUBLIC LICENSE\nVersion 3, 29 June 2007"),
    ),
    "README GPL declaration": (
        ROOT / "README.md",
        lambda s: "GNU General Public License, version 3 only" in s and "GPL-3.0-only" in s,
    ),
    "PAC crate SPDX declaration": (
        ROOT / "clients/flutter/packages/pac_engine/upstream/engine/pac/rust/Cargo.toml",
        lambda s: 'license = "GPL-3.0-only"' in s,
    ),
    "Cloudflare Worker package GPL declaration": (
        ROOT / "cloudflare/worker/package.json",
        lambda s: '"license": "GPL-3.0-only"' in s,
    ),
    "Cloudflare Worker SPDX header": (
        ROOT / "cloudflare/worker/src/index.js",
        lambda s: s.startswith("// SPDX-License-Identifier: GPL-3.0-only"),
    ),
    "Android About GPL notice": (
        ROOT / "clients/flutter/lib/features/about/about_screen.dart",
        lambda s: "GPL-3.0-only" in s and "WITHOUT ANY WARRANTY" in s and "MIT License" not in s,
    ),
    "Browser GPL notice": (
        ROOT / "clients/flutter/packages/pocketlink_saf/android/src/main/kotlin/io/github/augztn/pocketlink/ssdbridge/NativeWebUi.kt",
        lambda s: "www.gnu.org/licenses/gpl-3.0.txt" in s and "Copyright © 2026 Augztn" in s and "WITHOUT ANY WARRANTY" in s,
    ),
    "Linux AppStream GPL declaration": (
        ROOT / ".github/workflows/flutter.yml",
        lambda s: "<project_license>GPL-3.0-only</project_license>" in s and "<project_license>MIT</project_license>" not in s,
    ),
    "licensing inventory": (
        ROOT / "docs/LICENSING.md",
        lambda s: "complete resolved dependency audit is not yet certified" in s.lower(),
    ),
    "PAC third-party notices": (
        ROOT / "clients/flutter/packages/pac_engine/THIRD_PARTY_NOTICES.md",
        lambda s: "Project licence boundary" in s and "BSD-3-Clause" in s,
    ),
}
failed = []
for name, (path, predicate) in checks.items():
    try:
        content = path.read_text(encoding="utf-8")
        ok = predicate(content)
    except Exception as exc:
        ok = False
        print(f"FAIL {name}: {exc}")
    if ok:
        print(f"PASS {name}")
    else:
        failed.append(name)
        print(f"FAIL {name}")
if failed:
    print(f"\n{len(failed)} licensing metadata check(s) failed.", file=sys.stderr)
    raise SystemExit(1)
print(f"\nAll {len(checks)} licensing metadata checks passed.")
