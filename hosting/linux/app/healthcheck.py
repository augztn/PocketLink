from __future__ import annotations

import json
import os
import sqlite3
import urllib.request
import uuid
from pathlib import Path


def check_storage(root: Path) -> None:
    root.mkdir(parents=True, exist_ok=True)
    for directory in (root / "apps", root / "sites", root / "state"):
        directory.mkdir(parents=True, exist_ok=True)
        probe = directory / (".health-" + uuid.uuid4().hex)
        try:
            with probe.open("xb") as handle:
                handle.write(b"ok")
        finally:
            probe.unlink(missing_ok=True)

    database = root / "state" / "hosting.sqlite3"
    if database.exists():
        connection = sqlite3.connect(f"file:{database}?mode=ro", uri=True, timeout=3)
        try:
            result = connection.execute("PRAGMA quick_check").fetchone()
            if not result or result[0] != "ok":
                raise RuntimeError("Hosting database integrity check failed")
        finally:
            connection.close()


def main() -> None:
    root = Path(os.getenv("POCKETLINK_HOSTING_DATA", "/srv/data")).resolve()
    with urllib.request.urlopen("http://127.0.0.1:8090/health", timeout=3) as response:
        if response.status != 200:
            raise RuntimeError("Hosting API liveness probe failed")
        payload = json.load(response)
        if payload.get("status") != "ok":
            raise RuntimeError("Hosting API returned an unhealthy status")
    check_storage(root)


if __name__ == "__main__":
    main()
