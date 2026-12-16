"""Generation routes for the Generate tests (G6), served by mock_api.py. Shapes
follow src/server/public-api/: generations.ts (serializeGeneration,
describeRefusal), music-generations.ts (serializeMusicGeneration,
describeMusicRefusal), variations.ts (variationInput) and godot-guest.ts
(guestLimitResponse, musicLimitHit).

  POST /<scenario>/v1/generations     starts a sound job (generationInput); wait
                                      false answers 202 queued, wait true 200 done
  GET  /<scenario>/v1/generations/<id> one poll: running for the job's pending polls,
                                      then succeeded with its takes (or failed)
  POST /<scenario>/v1/music           starts a music job (musicGenerationInput):
                                      202 queued, polled at GET /music/<id>
  GET  /<scenario>/v1/music/<id>      running, then a Stable `loop` or Lyria `track`
                                      with url, ogg_url and preview_url (format C2)
  POST /<scenario>/v1/variations      a variation job (variationInput), key only; the
                                      "novary" scenario answers 404 as the API does
                                      while variations are off
  GET  /g/<take id>[?format=mp3|ogg]  a take's file, on another host (PUBLIC_SITE_URL
                                      in the API): a sine WAV, the preview MP3 or
                                      fixtures/loop.ogg. Records its headers, which
                                      must be none of ours (format C4)

Who may generate, as the API decides: a key, or a guest (format C1: the
"guest" scenario, the plugin's header and no key) for sounds and Stable
music. Anyone else gets 401 missing_key, a guest asking for Lyria 401
key_required.

Words in the prompt (or description) pick what happens:
  "guest limit"  429 guest_limit (makes_per_install: one sound or loop, in total)
  "busy"         503 generator_busy, retry_after 15
  "switched off" 503 generation_unavailable
  "in progress"  429 generation_in_progress
  "too many"     429 rate_limited, details.retry_after 3600
  "no clean"     the job fails: "None of the takes came out clean. ..."
  "slow"         three polls running instead of one
  "poll limit"   the first poll is 429 rate_limited (guest polls), retry_after 7
  "vanish"       polls answer 404
"""

from __future__ import annotations

import json
import time
from pathlib import Path
from typing import Any, Callable

# Set by mock_api.py: its `last` dict, guest block and sine WAV maker.
LAST: dict[str, object] = {}
GUEST: dict[str, object] = {}
SINE_WAV: Callable[[float], bytes] = lambda seconds: b""
FIXTURES = Path(__file__).parent / "fixtures"

NO_CLEAN_TAKES = "None of the takes came out clean. Try rewording the prompt."
GENERATION_KEYS = {"prompt", "duration_seconds", "takes", "seed", "wait", "for"}
MUSIC_KEYS = {"description", "model", "looping", "duration_seconds", "bpm", "game", "scene", "mood", "use_case"}
VARIATION_KEYS = {"sound_id", "take_id", "spread", "takes", "prompt", "seed", "wait"}
# The API's own guest-limit messages (describeRefusal, musicLimitHit).
GUEST_SOUND_LIMIT = "Without an account you can make 1 sound with AI. Sign in for free to make 250 a week."
GUEST_MUSIC_LIMIT = "Without an account you can make 1 sound with AI. Sign in for free to make 15 music loops a week."

# job id -> {"kind", "body", "pending", "polls", "guest", "prompt"}
jobs: dict[str, dict[str, Any]] = {}


def serve_get(handler: Any, scenario: str, route: str) -> bool:
    if route.startswith("generations/") and route.count("/") == 1:
        _poll(handler, scenario, route[len("generations/") :], "generations")
        return True
    if route.startswith("music/") and route.count("/") == 1:
        _poll(handler, scenario, route[len("music/") :], "music")
        return True
    return False


def serve_post(handler: Any, scenario: str, route: str, body: object) -> bool:
    if route == "generations":
        _start(handler, scenario, "sound", body)
        return True
    if route == "music":
        _start(handler, scenario, "music", body)
        return True
    if route == "variations":
        _start(handler, scenario, "variation", body)
        return True
    return False


def serve_take(handler: Any, take_id: str, query: dict[str, list[str]]) -> None:
    """GET /g/<id>: a take's file. The real one redirects to a signed link."""
    LAST["take_headers"] = {k.lower(): v for k, v in handler.headers.items()}
    LAST.setdefault("take_files", []).append({"id": take_id} | {k: v[0] for k, v in query.items()})  # type: ignore[union-attr]
    fmt = query.get("format", ["wav"])[0]
    if fmt == "mp3":
        return handler._send(200, (FIXTURES / "preview.mp3").read_bytes(), "audio/mpeg")
    if fmt == "ogg":
        return handler._send(200, (FIXTURES / "loop.ogg").read_bytes(), "audio/ogg")
    return handler._send(200, SINE_WAV(2.0 if take_id.startswith("music") else 0.4), "audio/wav")


# --- starting ---------------------------------------------------------------


# Sound ids whose variations are refused the way variations.ts refuses them.
VARY_REFUSALS = {
    "vary-other-account": (422, "unsupported_source", "That sound isn't available for variations. Try another sound."),
    "vary-too-long": (422, "unsupported_source", "That sound is 14.2 seconds long. Variations are for one-shots up to 10 seconds (footsteps, hits, grunts, swings, stingers)."),
    "vary-ambience": (422, "unsupported_source", "Variations are for one-shots: sound effects, instrument hits and stingers. That sound is an ambience."),
    "vary-gone": (404, "not_found", 'No public sound has the id "vary-gone". Use an id from search_sounds.'),
    "vary-expired": (410, "take_expired", "That take's link expired 7 days after it was made. Vary a catalog sound, or generate a new take."),
}


def _start(handler: Any, scenario: str, kind: str, body: object) -> None:
    keyed = bool(handler.headers.get("Authorization"))
    guest = handler._is_guest(scenario)
    LAST[f"{kind}_body"] = body
    LAST[f"{kind}_headers"] = {k.lower(): v for k, v in handler.headers.items()}
    if kind == "variation" and scenario == "novary":
        # While api_variation_enabled is off the route doesn't exist.
        return handler._json(404, {"error": {"code": "not_found", "message": "There is no API route at this path. See https://soundza.com/developers for the routes."}})
    if not keyed and not (guest and kind != "variation"):
        return handler._json(401, {"error": {"code": "missing_key", "message": "This endpoint needs an API key."}})

    error = _invalid(kind, body)
    if error:
        return handler._json(400, {"error": {"code": "invalid_request", "message": error}})
    assert isinstance(body, dict)
    if kind == "variation" and str(body.get("sound_id", "")) in VARY_REFUSALS:
        # resolveVariationSource's refusals, before any job exists.
        status, code, message = VARY_REFUSALS[str(body["sound_id"])]
        return handler._json(status, {"error": {"code": code, "message": message}})
    text = str(body.get("prompt") or body.get("description") or "")
    if guest and kind == "music" and body.get("model", "stable") != "stable":
        return _answer(handler, guest, 401, {"error": {"code": "key_required", "message": "Full tracks need a free account. Sign in to use them."}})
    if "guest limit" in text:
        message = GUEST_MUSIC_LIMIT if kind == "music" else GUEST_SOUND_LIMIT
        limit = "makes_per_install"
        out = {"error": {"code": "guest_limit", "message": message}, "limit": limit, "sign_in": "Soundza is free..."}
        return _answer(handler, guest, 429, out)
    if "busy" in text:
        what = "music generator" if kind == "music" else "generator"
        return _answer(handler, guest, 503, {"error": {"code": "generator_busy", "message": f"The {what} is busy. Try again in 15 seconds."}})
    if "switched off" in text:
        what = "Music" if kind == "music" else "Sound"
        return _answer(handler, guest, 503, {"error": {"code": "generation_unavailable", "message": f"{what} generation is switched off right now. Search and downloads work as usual."}})
    if "in progress" in text:
        if kind == "music":
            message = "This account is already generating music, one at a time. Try again in a few seconds, once it has finished."
            return _answer(handler, guest, 429, {"error": {"code": "generation_in_progress", "message": message}})
        # Sounds and variations name the running job (describeRefusal's details).
        running = f"gen{len(jobs) + 1}"
        jobs[running] = {"kind": kind, "body": {}, "pending": 1, "polls": 0, "guest": guest, "prompt": "earlier laser"}
        message = "This account is already generating a sound, one at a time. Try again in a few seconds, once it has finished."
        port = handler.server.server_address[1]
        details = {"id": running, "poll_url": f"http://127.0.0.1:{port}/generations/{running}"}
        return _answer(handler, guest, 429, {"error": {"code": "generation_in_progress", "message": message, "details": details}})
    if "too many" in text:
        message = "This account is limited to 250 generations a week across all its keys. Try again in 3600 seconds."
        out = {"error": {"code": "rate_limited", "message": message, "details": {"limit": "generations_per_week", "retry_after": 3600}}}
        return _answer(handler, guest, 429, out)

    job_id = f"{'mus' if kind == 'music' else 'gen'}{len(jobs) + 1}"
    jobs[job_id] = {
        "kind": kind,
        "body": body,
        "pending": 3 if "slow" in text else 1,
        "polls": 0,
        "guest": guest,
        "prompt": text,
    }
    if kind != "music" and body.get("wait", True):
        jobs[job_id]["pending"] = 0
        return _answer(handler, guest, 200, _job(handler, job_id))
    return _answer(handler, guest, 202, _job(handler, job_id))


def _invalid(kind: str, body: object) -> str:
    """The checks zod makes on each body, with .strict() unknown keys."""
    if not isinstance(body, dict):
        return "Send a JSON body."
    keys = {"sound": GENERATION_KEYS, "music": MUSIC_KEYS, "variation": VARIATION_KEYS}[kind]
    unknown = set(body) - keys
    if unknown:
        return f"Unrecognized key(s) in object: {', '.join(sorted(unknown))}"
    if kind == "sound":
        prompt = body.get("prompt")
        if not isinstance(prompt, str) or not 1 <= len(prompt.strip()) <= 200:
            return "prompt: 1 to 200 characters"
        duration = body.get("duration_seconds", 3)
        if not isinstance(duration, (int, float)) or not 0.5 <= duration <= 10:
            return "duration_seconds: 0.5 to 10"
        takes = body.get("takes", 1)
        if not isinstance(takes, int) or isinstance(takes, bool) or not 1 <= takes <= 3:
            return "takes: a whole number from 1 to 3"
        if not isinstance(body.get("wait", True), bool):
            return "wait: true or false"
    elif kind == "music":
        description = body.get("description")
        if not isinstance(description, str) or not 1 <= len(description.strip()) <= 200:
            return "description: 1 to 200 characters"
        if body.get("model", "stable") not in ("stable", "lyria"):
            return "model: stable or lyria"
        if not isinstance(body.get("looping", False), bool):
            return "looping: true or false"
        if body.get("looping") and body.get("model") == "lyria":
            return "Looping is available on the 'stable' model. 'lyria' produces full-length, non-looping tracks."
        if len(str(body.get("scene", ""))) > 200 or len(str(body.get("mood", ""))) > 120:
            return "scene or mood too long"
    else:
        if bool(body.get("sound_id")) == bool(body.get("take_id")):
            return "Send exactly one of sound_id (a catalog sound) or take_id (a take from a generation)."
        takes = body.get("takes", 6)
        if not isinstance(takes, int) or isinstance(takes, bool) or not 1 <= takes <= 8:
            return "takes: a whole number from 1 to 8"
        spread = body.get("spread", "natural")
        if spread not in ("subtle", "natural", "bold") and not (isinstance(spread, int) and not isinstance(spread, bool) and 1 <= spread <= 10):
            return "spread: subtle, natural, bold or a level from 1 to 10"
    return ""


# --- polling ----------------------------------------------------------------


def _poll(handler: Any, scenario: str, job_id: str, path: str) -> None:
    keyed = bool(handler.headers.get("Authorization"))
    guest = handler._is_guest(scenario)
    LAST.setdefault("polls_seen", []).append(job_id)  # type: ignore[union-attr]
    job = jobs.get(job_id)
    if not keyed and not guest:
        return handler._json(401, {"error": {"code": "missing_key", "message": "This endpoint needs an API key."}})
    # The API finds a guest's job by address and a keyed one by account.
    if job is None or (path == "music") != (job["kind"] == "music") or "vanish" in job["prompt"] or job["guest"] != guest:
        return handler._json(404, {"error": {"code": "not_found", "message": "No generation with that id on this account."}})
    job["polls"] += 1
    if "poll limit" in job["prompt"] and job["polls"] == 1:
        message = "Too many status checks from this address. Try again in 7 seconds."
        return handler._json(429, {"error": {"code": "rate_limited", "message": message, "retry_after": 7}})
    return _answer(handler, guest, 200, _job(handler, job_id))


def _job(handler: Any, job_id: str) -> dict[str, Any]:
    job = jobs[job_id]
    done = job["polls"] >= job["pending"]
    failed = done and "no clean" in job["prompt"]
    status = ("failed" if failed else "succeeded") if done else ("queued" if job["polls"] == 0 else "running")
    port = handler.server.server_address[1]
    site = f"http://localhost:{port}"  # PUBLIC_SITE_URL: another host than the API
    now = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())
    body = job["body"]
    if job["kind"] == "music":
        out: dict[str, Any] = {
            "id": job_id,
            "status": status,
            "model": body.get("model", "stable"),
            "looping": body.get("looping", False),
            "prompt": job["prompt"],
            "ai_content": "ai",
            "license": "Free for commercial use, no attribution required.",
        }
        if status == "succeeded":
            take = f"music-{job_id}"
            stem = "-".join(job["prompt"].lower().split()[:6])
            common = {
                "url": f"{site}/g/{take}",
                "ogg_url": f"{site}/g/{take}?format=ogg",
                "preview_url": f"{site}/g/{take}?format=mp3",
                "file_name": f"{stem}.wav",
                "duration_s": 8.0,
            }
            if body.get("looping"):
                out["loop"] = common | {"bpm": 120, "bars": 4, "seamless": True}
            else:
                out["track"] = common
        out |= {
            "error": {"code": "generation_failed", "message": NO_CLEAN_TAKES} if failed else None,
            "created_at": now,
            "finished_at": now if done else None,
            "expires_at": now if status == "succeeded" else None,
            "poll_url": f"https://api.soundza.com/v1/music/{job_id}",
        }
        if not done:
            out["poll_after_seconds"] = 3
        return out

    takes = int(body.get("takes", 6 if job["kind"] == "variation" else 1))
    stem = "-".join(job["prompt"].lower().split()[:6]) or "sound"
    out = {"id": job_id, "status": status, "prompt": job["prompt"]}
    if job["kind"] == "variation":
        out |= {"kind": "variation", "spread": {"subtle": 2, "natural": 5, "bold": 8}.get(str(body.get("spread", "natural")), 5), "source": {"sound_id": body.get("sound_id"), "take_id": body.get("take_id")}}
    out |= {
        "duration_seconds": body.get("duration_seconds", 3),
        "takes_requested": takes,
        "seed": body.get("seed"),
        "model": "stable-audio-3-medium",
        "ai_content": "ai",
        "takes": [
            {
                "id": f"take-{job_id}-{i + 1}",
                "rank": i + 1,
                "url": f"{site}/g/take-{job_id}-{i + 1}",
                "preview_url": f"{site}/g/take-{job_id}-{i + 1}?format=mp3",
                "file_name": f"{stem}-{i + 1}.wav",
                "format": "wav",
                "duration_seconds": float(body.get("duration_seconds", 1)),
            }
            for i in range(takes)
        ]
        if status == "succeeded"
        else [],
        "error": {"code": "generation_failed", "message": NO_CLEAN_TAKES} if failed else None,
        "created_at": now,
        "finished_at": now if done else None,
        "expires_at": now if status == "succeeded" else None,
        "poll_url": f"https://api.soundza.com/v1/generations/{job_id}",
    }
    if not done:
        out["poll_after_seconds"] = 2
    return out


def _answer(handler: Any, guest: bool, status: int, body: dict[str, Any]) -> None:
    """Every answer to a guest carries what it has left (withGuestRemaining)."""
    if guest:
        body = body | GUEST
    handler._send(status, json.dumps(body).encode())
