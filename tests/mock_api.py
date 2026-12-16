"""A tiny stand-in for the Soundza API, for the plugin tests.

Routes take a scenario prefix, so one server covers every case:
  GET /<scenario>/v1/clients/godot/config   fixtures/config_<scenario>.json
                                             ("slow" serves config_newer.json after 0.5 s,
                                             "teardown" config_current.json after 2 s)
  GET /<scenario>/v1/echo                    the request's headers and query
  GET /<scenario>/v1/errors/<code>           that API error (see ERRORS)
  GET /<scenario>/v1/files/tone.wav          a few bytes of "audio"
  GET /<scenario>/v1/files/missing           404 not_found
  GET /<scenario>/v1/redirect/away/<route>   302 to <route> on another host (localhost)
  GET /<scenario>/v1/redirect/here/<route>   302 to <route> on this host, by path
  GET /<scenario>/v1/redirect/loop           302 to itself, forever
  GET /<scenario>/v1/sounds/search           pages of fixtures/search_sounds.json in the
                                             real API's shape (see search() for scenarios
                                             and the queries that trigger each state)
  POST /<scenario>/v1/feedback               {"sent": true, ...}, like POST /v1/feedback
  GET /<scenario>/v1/sounds/<id>              one sound, like GET /v1/sounds/:id?for=godot, with
                                             mix, loop (format C2), optional_license_file and,
                                             with a key, variations.items (see IMPORT_DETAILS)
  GET /<scenario>/v1/sounds/<id>/file         302 to /storage/<id>.wav on another host, or
                                             .ogg with ?format=ogg (format C2); "limited"
                                             answers 429 guest_limit without a key (the
                                             blocked import sign-in, G5, retries)
  GET /storage/<id>.wav|.ogg                  the file: a generated sine WAV, or
                                             fixtures/loop.ogg (signed-link stand-in)
  POST /<scenario>/v1/auth/device            starts a device sign-in, shaped like
                                             device-sign-in.ts handleDeviceStart
  POST /<scenario>/v1/auth/token             one poll, shaped like handleDeviceToken; what it
                                             answers is set with POST /_mock/sign_in
  POST /_mock/sign_in                        {"outcome", "pending", "interval"} for the next
                                             sign-ins (see SIGN_IN_OUTCOMES)
  POST /<scenario>/v1/generations, /music,    sound and music generation and variations,
       /variations; GET /generations/<id>,   shaped like the API's (mock_generate.py)
       /music/<id>, /g/<take id>
  GET /media/l/<slug>.mp3                    fixtures/preview.mp3, the stand-in for a
                                             preview link (the API links to another host)
  GET /<scenario>/v1/removals?since=          REMOVALS removed at or after `since`, like
                                             GET /v1/removals; guests too (G7). "paged"
                                             answers one per page, with a next_page that
                                             keeps `since` and adds a `cursor` (like the
                                             real API); "stuck" answers the same next_page
                                             every time; "elsewhere" a next_page on
                                             another host;
                                             "keyless" answers 401 missing_key without a key
  GET /<scenario>/v1/updates/...             update zips (mock_updates.py)
  GET /_mock/hits                            requests per path so far
  GET /_mock/last                            the last search query, preview headers,
                                             feedback body, file queries and headers, storage
                                             headers, sign-in start body and polls
Any route takes ?delay=<seconds> to answer late.

Usage: python3 mock_api.py [--port 8787]
"""

from __future__ import annotations

import argparse
import io
import json
import math
import struct
import time
import wave
from collections import Counter
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlsplit

import mock_generate
import mock_updates

FIXTURES = Path(__file__).parent / "fixtures"

# code -> (status, body). Bodies match the public API's {"error": {"code", "message"}}.
ERRORS: dict[str, tuple[int, bytes]] = {
    code: (status, json.dumps({"error": {"code": code, "message": message}}).encode())
    for code, status, message in [
        ("rate_limited", 429, "Too many requests. Try again in 30 seconds."),
        ("invalid_key", 401, "That API key is not valid."),
        ("revoked_key", 401, "That API key was revoked."),
        ("server_error", 500, "Something went wrong."),
        ("not_found", 404, "No sound with that id."),
    ]
}
# Format C1 (docs/godot-plugin-workplan.md): a guest over a limit.
GUEST_LIMIT_BODY = {
    "error": {
        "code": "guest_limit",
        "message": "Without an account you can add 3 sounds. Sign in for free to keep going.",
    },
    "limit": "imports_per_install",
    # The keyless sign-in steps (KEYLESS_EXTRAS.sign_in in keyless.ts), cut short.
    "sign_in": "Soundza is free. Searching works without a key, but downloading needs an API key...",
}
ERRORS["guest_limit"] = (429, json.dumps(GUEST_LIMIT_BODY).encode())
# Errors without the API's JSON shape: a proxy's HTML page and a bare 429.
ERRORS["html_502"] = (502, b"<html><body>Bad gateway</body></html>")
ERRORS["bare_429"] = (429, b"")

# What a device sign-in does after `pending` authorization_pending polls:
#   approve       hands over a key (once; the next poll is invalid_grant)
#   deny          access_denied, the person said no
#   key_cap       access_denied with the key-cap message
#   expire        expired_token
#   slow_down     the first poll is slow_down (interval 10), then approve
#   hiccup        the first poll is a 500, then approve
SIGN_IN_OUTCOMES = {"approve", "deny", "key_cap", "expire", "slow_down", "hiccup"}
# The server's own key-cap text (KEY_LIMIT_MESSAGE in device-sign-in.ts).
KEY_CAP_MESSAGE = (
    "This account already has 10 active API keys, the most one account can hold. Revoke one "
    "you no longer use at https://soundza.com/developers/keys, then start a new sign-in."
)
MOCK_KEY = "sk_live_mocksignin0123456789"
sign_in_setup: dict[str, object] = {"outcome": "approve", "pending": 1, "interval": 5}
# device_code -> {"outcome", "pending", "polls", "client_name", "used"}
device_codes: dict[str, dict] = {}

hits: Counter[str] = Counter()
# The last search query, preview request headers and feedback body, for the tests.
last: dict[str, object] = {}

SEARCH_SOUNDS = json.loads((FIXTURES / "search_sounds.json").read_text())
SEARCH_TOTAL = 45
# Keyless gets more, so its three-page stop shows before the results run out.
KEYLESS_SEARCH_TOTAL = 100
# Today's keyless limits (keyless.ts): KEYLESS_MAX_PAGE and KEYLESS_MAX_PER_PAGE.
KEYLESS_MAX_PAGE = 3
KEYLESS_MAX_PER_PAGE = 20
# Format C1 since S3b: nothing about what a guest has left. Kept empty so the
# mock can show no guest block ever reaches the plugin.
GUEST: dict[str, object] = {}
# What lite results keep (liteSound in keyless.ts): no preview_files, no download_url.
LITE_FIELDS = [
    "id", "url", "title", "description", "type", "duration", "bpm", "key",
    "loop_seamless", "tags", "file_extension", "pack", "ai_content", "variations",
    "creator", "license", "attribution",
]  # fmt: skip
FEEDBACK_KINDS = {"missing_sound", "bad_results", "bug", "limits", "idea", "praise", "other"}
# Import (G3): what GET /v1/sounds/:id?for=godot adds to a search fixture, by
# fixture id. mix as Godot gets it (gain_db in whole dB), loop as in format C2.
IMPORT_DETAILS: dict[str, dict] = {
    "cmwx9eplk00em08jpj1lh18wc": {  # Coins Pickup: a one-shot with variations
        "mix": {"role": "effect", "gain_db": -4},
        "variations": {"recorded": 2, "ai": 1},
        "items": [
            {"id": "var-coins-1", "kind": "recorded"},
            {"id": "var-coins-2", "kind": "recorded"},
            {"id": "var-coins-3", "kind": "ai"},
        ],
    },
    "cmukc8kdxfng4cdvohnilvz9l": {"mix": {"role": "ui", "gain_db": -8}},
    "cmv1bu89o001106l251tgztu9": {  # Boss Battle: a seamless music loop
        "mix": {"role": "music", "gain_db": -10},
        "loop": {"seamless": True},
    },
    "cmw7s360ii4nd3k00icvkfc8y": {  # Forest Birdsong: an ambience bed with a loop window
        "mix": {"role": "ambience", "gain_db": -12},
        "loop": {"seamless": True, "start_s": 0.25, "end_s": 1.75},
    },
}
# The license file header the API sends (LICENSE_FILE_HEADER in serialize.ts).
LICENSE_FILE_HEADER = "\n".join(
    [
        "Sounds from Soundza — https://soundza.com",
        "=" * 41,
        "Licensed under the Soundza Standard License: https://soundza.com/license",
        "Free for commercial and personal use. No attribution required. If this project is shared publicly, a link to soundza.com is appreciated, e.g. 'Sound effects: soundza.com'.",
        "Do not redistribute the files on their own or in a sample pack, resell them, or train AI on them.",
        "",
        "Sounds:",
    ]
)
# A sound whose file answers 429 guest_limit, for the import tests.
LIMITED_ID = "limited"
# The generated WAVs: one-shots are short, music and ambience 2 s.
WAV_RATE = 22050

# Removed sounds (G7): Forest Birdsong, from the search fixtures, and one that
# isn't in any test project.
REMOVALS = [
    {"id": "cmw7s360ii4nd3k00icvkfc8y", "removed_at": "2026-12-05T10:00:00.000Z"},
    {"id": "not-in-the-project", "removed_at": "2026-12-06T08:30:00.000Z"},
]

# Config fixtures shared between scenarios.
CONFIG_ALIASES = {"slow": "newer", "keyless": "current", "teardown": "current"}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        url = urlsplit(self.path)
        hits[url.path] += 1
        if url.path == "/_mock/hits":
            return self._json(200, dict(hits))
        if url.path == "/_mock/last":
            return self._json(200, last)
        if url.path.startswith("/storage/"):
            return self._storage(url.path[len("/storage/") :])
        if url.path.startswith("/g/"):
            return mock_generate.serve_take(self, url.path[len("/g/") :], parse_qs(url.query))
        if url.path.startswith("/media/l/"):
            last["preview_headers"] = {k.lower(): v for k, v in self.headers.items()}
            last["preview_path"] = url.path
            return self._send(200, (FIXTURES / "preview.mp3").read_bytes(), "audio/mpeg")

        query = parse_qs(url.query)
        if "delay" in query:
            time.sleep(float(query["delay"][0]))
        parts = url.path.strip("/").split("/")
        if len(parts) < 3 or parts[1] != "v1":
            return self._json(
                404, {"error": {"code": "not_found", "message": "Unknown mock route."}}
            )
        scenario, route = parts[0], "/".join(parts[2:])

        if route == "clients/godot/config":
            if scenario == "slow":
                time.sleep(0.5)
            if scenario == "teardown":
                time.sleep(2.0)
            fixture = FIXTURES / f"config_{CONFIG_ALIASES.get(scenario, scenario)}.json"
            if not fixture.is_file():
                return self._send(*ERRORS["server_error"])
            return self._send(200, fixture.read_bytes())
        if route == "echo":
            return self._json(
                200,
                {
                    "headers": {k.lower(): v for k, v in self.headers.items()},
                    "query": query,
                },
            )
        if route.startswith("redirect/away/"):
            port = self.server.server_address[1]
            return self._redirect(f"http://localhost:{port}/{scenario}/v1/{route[14:]}")
        if route.startswith("redirect/here/"):
            return self._redirect(f"/{scenario}/v1/{route[14:]}")
        if route == "redirect/loop":
            return self._redirect(url.path)
        if route.startswith("errors/") and route[7:] in ERRORS:
            return self._send(*ERRORS[route[7:]])
        if route.startswith("updates/"):
            return mock_updates.serve(self, route[8:])
        if mock_generate.serve_get(self, scenario, route):
            return None
        if route == "files/tone.wav":
            return self._send(200, b"RIFF\x24\x00\x00\x00WAVEfmt ", "audio/wav")
        if route == "sounds/search":
            return self._search(scenario, query)
        if route.startswith("sounds/") and route.endswith("/file"):
            return self._file(scenario, route[len("sounds/") : -len("/file")], query)
        if route.startswith("sounds/") and route.count("/") == 1:
            return self._sound(scenario, route[len("sounds/") :], query)
        if route == "files/missing":
            return self._send(*ERRORS["not_found"])
        if route == "removals":
            return self._removals(scenario, query)
        return self._json(
            404, {"error": {"code": "not_found", "message": "Unknown mock route."}}
        )

    def do_POST(self) -> None:
        url = urlsplit(self.path)
        hits[url.path] += 1
        parts = url.path.strip("/").split("/")
        length = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(length) or b"null")
        except ValueError:
            body = None
        if url.path == "/_mock/sign_in":
            sign_in_setup.update(body or {})
            return self._json(200, sign_in_setup)
        if len(parts) == 3 and parts[1:] == ["v1", "feedback"]:
            return self._feedback(parts[0], body)
        if len(parts) == 4 and parts[1:] == ["v1", "auth", "device"]:
            return self._device_start(body)
        if len(parts) == 4 and parts[1:] == ["v1", "auth", "token"]:
            return self._device_token(body)
        if len(parts) == 3 and parts[1] == "v1" and mock_generate.serve_post(self, parts[0], parts[2], body):
            return None
        return self._json(
            404, {"error": {"code": "not_found", "message": "Unknown mock route."}}
        )

    def _is_guest(self, scenario: str) -> bool:
        """Format C1: the plugin's header and no key, while guest access is on."""
        return (
            scenario == "guest"
            and not self.headers.get("Authorization")
            and self.headers.get("X-Soundza-Client", "").startswith("godot-plugin/")
        )

    def _search(self, scenario: str, query: dict[str, list[str]]) -> None:
        """GET /v1/sounds/search, shaped like rest-handlers.ts handleSearch.

        Scenarios: "guest" serves format C1 (previews, every page, the guest
        block) to the plugin without a key; "keyless" serves today's keyless
        answer (no previews, three pages, then 401). A key gets the signed-in
        shape in either. Queries that trigger a state: "nothing" (no results),
        "guest limit" (429 guest_limit), "rate limit" (429), "broken" (500), "slow" (answers after
        a second), "slow pages" (page 2 on answers after a second).

        Result ids carry the query and the order depends on it, so results of
        one search can't pass for another's. With a q, a type filter that
        matches nothing is dropped and listed in relaxed_filters, as the API
        does for style and type (src/lib/search/engine.ts).
        """
        q = query.get("q", [""])[0]
        last["search"] = {k: v[0] for k, v in query.items()}
        last["search_client"] = self.headers.get("X-Soundza-Client", "")
        page = int(query.get("page", ["1"])[0])
        if q == "slow" or (q == "slow pages" and page > 1):
            time.sleep(1.0)
        if q == "guest limit":
            return self._send(*ERRORS["guest_limit"])
        if q == "broken":
            return self._send(*ERRORS["server_error"])
        if q == "rate limit":
            return self._send(*ERRORS["rate_limited"])

        keyed = bool(self.headers.get("Authorization"))
        guest = self._is_guest(scenario)
        lite = not keyed and not guest
        per_page = int(query.get("per_page", ["15"])[0])
        if lite:
            if page > KEYLESS_MAX_PAGE:
                body = {
                    "error": {
                        "code": "key_required",
                        "message": f"Without a key, results stop at page {KEYLESS_MAX_PAGE}.",
                    }
                }
                return self._json(401, body)
            per_page = min(per_page, KEYLESS_MAX_PER_PAGE)

        def matching(filters: dict[str, list[str]]) -> list[dict]:
            return [
                s
                for s in SEARCH_SOUNDS
                if ("type" not in filters or s["type"] == filters["type"][0])
                and ("mood" not in filters or filters["mood"][0] in s["mood"])
                # form takes one or several, comma-separated (any of them).
                and ("form" not in filters or s.get("form") in filters["form"][0].split(","))
                and ("parts" not in filters or s.get("parts") == filters["parts"][0])
            ]

        relaxed: list[str] = []
        pool = matching(query)
        if not pool and q and "type" in query:
            relaxed = ["type"]
            pool = matching({k: v for k, v in query.items() if k != "type"})
        # Each query starts the list at a different sound.
        shift = sum(map(ord, q)) % len(pool) if pool else 0
        pool = pool[shift:] + pool[:shift]
        total = (
            0
            if q == "nothing" or not pool
            else KEYLESS_SEARCH_TOTAL if lite else SEARCH_TOTAL
        )
        start = (page - 1) * per_page
        sounds = [
            self._result(pool[i % len(pool)], q, i, lite)
            for i in range(start, min(start + per_page, total))
        ]
        has_next = start + per_page < total and not (lite and page >= KEYLESS_MAX_PAGE)
        next_query = {k: v[0] for k, v in query.items() if k not in relaxed} | {
            "page": page + 1
        }
        body: dict[str, object] = {
            "page": page,
            "per_page": per_page,
            "total_results": total,
            "next_page": (
                f"https://api.soundza.com/v1/sounds/search?{urlencode(next_query)}"
                if has_next
                else None
            ),
            "sounds": sounds,
            "relaxed_filters": relaxed,
            "text_match": "all_words" if total else None,
            "interpreted_as": None,
            "notes": (
                [
                    f'Nothing in the catalog matches "{q}" yet.',
                    'If you needed this sound, POST /v1/feedback with kind "missing_sound" and what you wanted.',
                ]
                if total == 0
                else []
            ),
        }
        if keyed:
            body["search_id"] = "mock-search"
        elif guest:
            body |= GUEST
        else:
            body |= {"keyless": "Searched without a key...", "sign_in": "Soundza is free..."}
        return self._json(200, body)

    def _result(self, sound: dict, q: str, index: int, lite: bool) -> dict:
        """A fixture sound as result number `index` for `q`, with its own id and preview link."""
        port = self.server.server_address[1]
        out = json.loads(
            json.dumps(sound).replace("{media}", f"http://localhost:{port}/media")
        )
        slug = "".join(c if c.isalnum() else "-" for c in q.lower()) or "none"
        out["id"] = f"{sound['id']}-{slug}-{index}"
        if index >= len(SEARCH_SOUNDS):
            out["title"] = f"{sound['title']} {index // len(SEARCH_SOUNDS) + 1}"
        if lite:
            out = {k: out[k] for k in LITE_FIELDS if k in out}
        return out

    def _fixture(self, sound_id: str) -> dict | None:
        """The search fixture behind an id: "<fixture id>-<query>-<n>" as search serves it, or the bare id."""
        for sound in SEARCH_SOUNDS:
            if sound_id == sound["id"] or sound_id.startswith(sound["id"] + "-"):
                return sound
        if sound_id == LIMITED_ID:
            return {"id": LIMITED_ID, "title": "Limited", "type": "sound_effect", "url": "https://soundza.com/sound/limited"}
        return None

    def _sound(self, scenario: str, sound_id: str, query: dict[str, list[str]]) -> None:
        """GET /v1/sounds/:id: the fixture plus IMPORT_DETAILS. With a key, or as a
        guest (format C1, S3), it has mix and optional_license_file; variations.items
        need a key."""
        fixture = self._fixture(sound_id)
        if fixture is None:
            return self._send(*ERRORS["not_found"])
        keyed = bool(self.headers.get("Authorization"))
        guest = self._is_guest(scenario)
        last["sound_query"] = {k: v[0] for k, v in query.items()}
        out = self._result(fixture, "", 0, not keyed and not guest)
        out["id"] = sound_id
        details = IMPORT_DETAILS.get(fixture["id"], {})
        if keyed or guest:
            if "mix" in details and query.get("for", [""])[0] == "godot":
                out["mix"] = details["mix"]
            file_name = fixture["url"].rsplit("/", 1)[-1] + ".wav"
            out["optional_license_file"] = {
                "filename": "SOUNDZA-LICENSE.txt",
                "header": LICENSE_FILE_HEADER,
                "entry": f'\n- {file_name} — "{fixture["title"]}" — {fixture["url"]}',
            }
        if "loop" in details:
            out["loop"] = details["loop"]
        if "variations" in details:
            out["variations"] = dict(details["variations"])
            if keyed:
                out["variations"]["items"] = details["items"]
        if guest:
            out |= GUEST
        return self._json(200, out)

    def _file(self, scenario: str, sound_id: str, query: dict[str, list[str]]) -> None:
        """GET /v1/sounds/:id/file: a 302 to a signed link on another host (format C4)."""
        last.setdefault("file_queries", []).append({"id": sound_id} | {k: v[0] for k, v in query.items()})  # type: ignore[union-attr]
        last["file_headers"] = {k.lower(): v for k, v in self.headers.items()}
        keyed = bool(self.headers.get("Authorization"))
        if sound_id == LIMITED_ID and not keyed:
            return self._send(*ERRORS["guest_limit"])
        if not keyed and not self._is_guest(scenario):
            body = {"error": {"code": "missing_key", "message": "Downloading needs an API key."}}
            return self._json(401, body)
        if sound_id.startswith("var-") and not keyed:
            return self._send(*ERRORS["not_found"])
        ext = "ogg" if query.get("format", [""])[0] == "ogg" else "wav"
        port = self.server.server_address[1]
        return self._redirect(f"http://localhost:{port}/storage/{sound_id}.{ext}?X-Amz-Signature=mock")

    def _storage(self, name: str) -> None:
        """The signed link: records the headers it got, which must be none of ours."""
        last["storage_headers"] = {k.lower(): v for k, v in self.headers.items()}
        sound_id, _, ext = name.rpartition(".")
        if ext == "ogg":
            return self._send(200, (FIXTURES / "loop.ogg").read_bytes(), "audio/ogg")
        fixture = self._fixture(sound_id) or {}
        long = fixture.get("type") in ("music", "ambience")
        return self._send(200, sine_wav(2.0 if long else 0.3), "audio/wav")

    def _feedback(self, scenario: str, body: object) -> None:
        """POST /v1/feedback: checks the body as feedbackInput in feedback.ts does."""
        last["feedback"] = body
        valid = (
            isinstance(body, dict)
            and body.get("kind") in FEEDBACK_KINDS
            and isinstance(body.get("message"), str)
            and 1 <= len(body["message"].strip()) <= 2000
            and body.get("source") in ("person_said", "agent_observed")
            and len(str(body.get("query", ""))) <= 200
        )
        if not valid:
            error = {"code": "invalid_request", "message": "Invalid feedback body."}
            return self._json(400, {"error": error})
        if body.get("message") == "too many":
            return self._send(*ERRORS["rate_limited"])
        out: dict[str, object] = {
            "sent": True,
            "message": "Sent to the Soundza team. Tell the person in one sentence that you passed it on.",
        }
        if self._is_guest(scenario):
            out |= GUEST
        return self._json(200, out)

    def _removals(self, scenario: str, query: dict[str, list[str]]) -> None:
        since = query.get("since", [""])[0]
        last.setdefault("removals_since", []).append(since)  # type: ignore[union-attr]
        last.setdefault("removals_cursor", []).append(query.get("cursor", [None])[0])  # type: ignore[union-attr]
        if scenario == "keyless" and not self.headers.get("Authorization"):
            body = {"error": {"code": "missing_key", "message": "Send an API key."}}
            return self._json(401, body)
        try:
            start = datetime.fromisoformat(since.replace("Z", "+00:00"))
        except ValueError:
            body = {"error": {"code": "invalid_request", "message": "since must be an ISO date"}}
            return self._json(400, body)
        if start.tzinfo is None:
            start = start.replace(tzinfo=timezone.utc)

        def removed_at(item: dict) -> datetime:
            return datetime.fromisoformat(item["removed_at"].replace("Z", "+00:00"))

        listed = [r for r in REMOVALS if removed_at(r) >= start]
        cursor = query.get("cursor", [None])[0]
        if cursor is not None:
            try:
                listed = listed[int(cursor) :]
            except ValueError:
                body = {"error": {"code": "invalid_request", "message": "cursor is not valid"}}
                return self._json(400, body)
        base = f"http://{self.headers.get('Host')}/{scenario}/v1"
        next_page = None
        if scenario == "stuck":
            # A next_page that never moves: the same link every time.
            next_page = f"{base}/removals?{urlencode({'since': since, 'cursor': '0'})}"
        elif scenario == "elsewhere":
            next_page = f"https://example.com/v1/removals?{urlencode({'since': since, 'cursor': '1'})}"
        elif scenario == "paged" and len(listed) > 1:
            # The real API pages at 5,000; one a page here. next_page keeps
            # `since` and adds an opaque cursor past the page's last row.
            after = int(cursor or 0) + 1
            listed = listed[:1]
            next_page = f"{base}/removals?{urlencode({'since': since, 'cursor': str(after)})}"
        out: dict[str, object] = {
            "since": start.isoformat().replace("+00:00", "Z"),
            "removals": listed,
            "next_page": next_page,
        }
        if self._is_guest(scenario):
            out |= GUEST
        return self._json(200, out)

    def _device_start(self, body: object) -> None:
        """POST /v1/auth/device: the fields handleDeviceStart answers with."""
        body = body if isinstance(body, dict) else {}
        last["device_start"] = body
        last["device_start_headers"] = {k.lower(): v for k, v in self.headers.items()}
        last["polls"] = []
        device_code = f"mock-device-{len(device_codes) + 1}"
        device_codes[device_code] = {
            "outcome": sign_in_setup["outcome"],
            "pending": int(sign_in_setup["pending"]),
            "polls": 0,
            "client_name": body.get("client_name"),
            "used": False,
        }
        port = self.server.server_address[1]
        verification_uri = f"http://localhost:{port}/activate"
        return self._json(
            200,
            {
                "device_code": device_code,
                "user_code": "WDJB-MJHT",
                "verification_uri": verification_uri,
                "verification_uri_complete": f"{verification_uri}?code=WDJB-MJHT",
                "expires_in": 600,
                "interval": sign_in_setup["interval"],
            },
        )

    def _device_token(self, body: object) -> None:
        """POST /v1/auth/token: one poll, with handleDeviceToken's OAuth errors."""
        code = body.get("device_code") if isinstance(body, dict) else None
        polls = last.setdefault("polls", [])
        assert isinstance(polls, list)
        polls.append(code)
        # "token_delay" holds each poll's answer back, so a test can cancel
        # while one is in flight.
        time.sleep(float(sign_in_setup.get("token_delay", 0)))
        if not isinstance(code, str) or not code:
            return self._oauth("invalid_request", "Send the device_code from POST /v1/auth/device.")
        auth = device_codes.get(code)
        if auth is None or auth["used"]:
            return self._oauth("invalid_grant", "This device_code is unknown or has already been used. Start a new sign-in.")
        auth["polls"] += 1
        outcome = auth["outcome"]
        if outcome == "slow_down" and auth["polls"] == 1:
            return self._oauth("slow_down", "Polling too fast. Wait 10 seconds between polls.", interval=10)
        if outcome == "hiccup" and auth["polls"] == 1:
            return self._send(*ERRORS["server_error"])
        first_decision = auth["pending"] + (1 if outcome in ("slow_down", "hiccup") else 0)
        if auth["polls"] <= first_decision:
            return self._oauth(
                "authorization_pending",
                "Waiting for the person to approve at the verification link.",
                interval=sign_in_setup["interval"],
            )
        if outcome == "deny":
            return self._oauth("access_denied", "The person denied this sign-in. Don't retry unless they ask you to.")
        if outcome == "key_cap":
            return self._oauth("access_denied", KEY_CAP_MESSAGE)
        if outcome == "expire":
            return self._oauth("expired_token", "The sign-in expired before it was approved. Start a new one.")
        auth["used"] = True
        return self._json(
            200,
            {
                "access_token": MOCK_KEY,
                "token_type": "Bearer",
                "key_prefix": MOCK_KEY[:12],
                "name": auth["client_name"] or "Agent sign-in",
            },
        )

    def _oauth(self, error: str, description: str, **extra: object) -> None:
        """An RFC 6749 §5.2 error, as oauthError() in device-sign-in.ts sends it."""
        return self._json(400, {"error": error, "error_description": description, **extra})

    def _redirect(self, location: str) -> None:
        self.send_response(302)
        self.send_header("Location", location)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _json(self, status: int, body: object) -> None:
        self._send(status, json.dumps(body).encode())

    def _send(
        self, status: int, body: bytes, content_type: str = "application/json"
    ) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format: str, *args: object) -> None:
        pass


def sine_wav(seconds: float) -> bytes:
    """A mono 16-bit sine WAV at WAV_RATE."""
    frames = int(seconds * WAV_RATE)
    data = b"".join(
        struct.pack("<h", int(8000 * math.sin(2 * math.pi * 440 * i / WAV_RATE)))
        for i in range(frames)
    )
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(WAV_RATE)
        out.writeframes(data)
    return buffer.getvalue()


mock_generate.LAST = last
mock_generate.GUEST = GUEST
mock_generate.SINE_WAV = sine_wav


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=8787)
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"mock Soundza API on http://127.0.0.1:{args.port}", flush=True)
    server.serve_forever()
