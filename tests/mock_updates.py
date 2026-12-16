"""Update zips for the updater tests, served by mock_api.py:

  GET /<scenario>/v1/updates/manifest.json   {"old": {path: text}, "version": "1.0.1", "sha256": {name: hex}}
  GET /<scenario>/v1/updates/<name>.zip      that zip (see build_zips)
  GET /<scenario>/v1/updates/interrupted.zip good.zip's Content-Length, then half
                                             the bytes, then the connection closes
  GET /<scenario>/v1/updates/release.zip     the real addons/soundza/ at version
                                             1.0.1, with one script changed

An update link is a GitHub release, so the plugin must fetch it with no
headers: any zip request here carrying the key or a plugin header gets a 400.
"""

from __future__ import annotations

import hashlib
import io
import json
import re
import zipfile
from functools import cache
from http.server import BaseHTTPRequestHandler
from pathlib import Path

ADDON = Path(__file__).parent.parent / "addons" / "soundza"

# The "installed" plugin the unit tests start from.
OLD = {
    "plugin.cfg": '[plugin]\n\nname="Soundza"\nversion="1.0.0"\nscript="plugin.gd"\n',
    "plugin.gd": "@tool\nextends EditorPlugin\n# 1.0.0\n",
    "ui/gone.gd": "extends Node\n# removed in 1.0.1\n",
    "icon.txt": "old",
}
NEW_CFG = OLD["plugin.cfg"].replace("1.0.0", "1.0.1")


def _zip(entries: list[tuple[str, str]]) -> bytes:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, text in entries:
            # ZipInfo keeps the name exactly as given ("..", "/", "\\").
            archive.writestr(zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0)), text)
    return buffer.getvalue()


def _release() -> bytes:
    entries = []
    for path in sorted(ADDON.rglob("*")):
        if path.is_dir() or path.suffix == ".uid":
            continue
        name = "addons/soundza/" + path.relative_to(ADDON).as_posix()
        text = path.read_text()
        if name.endswith("/plugin.cfg"):
            text = re.sub(r'version="[^"]*"', 'version="1.0.1"', text)
        if name.endswith("/updater/updater.gd"):
            text += "\n# 1.0.1\n"
        entries.append((name, text))
    return _zip(entries)


@cache
def build_zips() -> dict[str, bytes]:
    """name -> zip bytes. Each is offered as version 1.0.1."""
    good = [
        ("addons/", ""),
        ("addons/soundza/", ""),
        ("addons/soundza/plugin.cfg", NEW_CFG),
        ("addons/soundza/plugin.gd", "@tool\nextends EditorPlugin\n# 1.0.1\n"),
        ("addons/soundza/ui/new.gd", "extends Node\n# new in 1.0.1\n"),
        ("addons/soundza/icon.txt", "new"),
    ]
    same_scripts = [
        ("addons/soundza/plugin.cfg", NEW_CFG),
        ("addons/soundza/plugin.gd", OLD["plugin.gd"]),
        ("addons/soundza/ui/gone.gd", OLD["ui/gone.gd"]),
        ("addons/soundza/icon.txt", "new"),
    ]
    zips = {
        "good": _zip(good),
        "same_scripts": _zip(same_scripts),
        "wrong_version": _zip([("addons/soundza/plugin.cfg", OLD["plugin.cfg"].replace("1.0.0", "1.0.2"))]),
        "no_cfg": _zip([("addons/soundza/plugin.gd", "extends Node\n")]),
        "not_a_zip": b"<html>Not found</html>",
        "release": _release(),
    }
    # One bad entry among good ones refuses the whole zip.
    for name, bad in {
        "slip_dotdot": "addons/soundza/../../evil.gd",
        "slip_dotdot_late": "addons/soundza/ui/../../../evil.gd",
        "slip_absolute": "/tmp/soundza_evil.gd",
        "slip_backslash": "addons\\soundza\\..\\..\\evil.gd",
        "slip_drive": "C:/soundza_evil.gd",
        "slip_outside": "addons/other/evil.gd",
        "slip_sibling": "addons/soundza_evil/evil.gd",
        "slip_root_file": "evil.gd",
    }.items():
        zips[name] = _zip(good + [(bad, "extends Node\n# evil\n")])
    return zips


def serve(handler: BaseHTTPRequestHandler, name: str) -> None:
    zips = build_zips()
    if name == "manifest.json":
        manifest = {
            "old": OLD,
            "version": "1.0.1",
            "sha256": {n: hashlib.sha256(d).hexdigest() for n, d in zips.items()},
        }
        return _send(handler, 200, json.dumps(manifest).encode())

    leaked = [h for h in handler.headers if h.lower() == "authorization" or h.lower().startswith("x-soundza-")]
    if leaked:
        return _send(handler, 400, json.dumps({"error": {"code": "headers_sent", "message": ", ".join(leaked)}}).encode())

    if name == "interrupted.zip":
        data = zips["good"]
        handler.send_response(200)
        handler.send_header("Content-Type", "application/zip")
        handler.send_header("Content-Length", str(len(data)))
        handler.end_headers()
        handler.wfile.write(data[: len(data) // 2])
        handler.wfile.flush()
        handler.close_connection = True
        return
    if name.endswith(".zip") and name[:-4] in zips:
        return _send(handler, 200, zips[name[:-4]], "application/zip")
    return _send(handler, 404, b'{"error": {"code": "not_found", "message": "No such update."}}')


def _send(handler: BaseHTTPRequestHandler, status: int, body: bytes, content_type: str = "application/json") -> None:
    handler.send_response(status)
    handler.send_header("Content-Type", content_type)
    handler.send_header("Content-Length", str(len(body)))
    handler.end_headers()
    handler.wfile.write(body)
