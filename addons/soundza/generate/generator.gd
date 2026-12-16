@tool
extends Node
## Starts generations and polls them, through api/client.gd (format C4).
##
## - Sound: `POST /v1/generations` with wait false, then `GET /v1/generations/{id}`.
## - Music: `POST /v1/music` (the server holds it open up to 55 s), then
##   `GET /v1/music/{id}` until the loop or track is ready.
## - Variations: `POST /v1/variations` (needs a key), polled at
##   `GET /v1/generations/{id}` like a sound.
##
## Polls wait what the answer says (`poll_after_seconds`), and a 429 on a poll
## waits its retry_after and carries on. cancel() stops polling; the job keeps
## running on the server, and only one runs at a time here. A POST refused with
## generation_in_progress polls the running job it names instead.
##
## Each call returns {"ok", "sounds": result rows (generate/takes.gd), "job",
## "error": plain words, "error_code", "response": the failed Client.Response
## or null}.

## A job was started or polled: status is "starting", "queued" or "running".
signal progress(kind: String, status: String)
## The server has no variations route (its switch is off): Make variations hides.
signal vary_off_changed

const Client := preload("../api/client.gd")
const Takes := preload("takes.gd")

## How long the server keeps an unfinished job before reporting it failed
## (STALE_MS in generations.ts), plus a little. Music runs one to three minutes.
const SOUND_TIMEOUT_SEC := 6 * 60
const MUSIC_TIMEOUT_SEC := 12 * 60
## POST /music answers once the track is done or 55 s have gone by.
const MUSIC_POST_TIMEOUT_SEC := 75.0
## Poll waits when an answer doesn't say (POLL_AFTER_SEC on the server).
const SOUND_POLL_SEC := 2.0
const MUSIC_POLL_SEC := 3.0
## Polls in a row that may fail to connect before giving up.
const MAX_POLL_FAILURES := 3
## Variations: how many takes (the API allows 1 to 8, 6 by default) and how
## different they are (`spread`: a preset name, the API's default "natural").
const VARIATION_TAKES := 6
const VARIATION_TAKE_CHOICES := [4, 6, 8]
const SPREADS := ["subtle", "natural", "bold"]
const DEFAULT_SPREAD := "natural"

## Called as wait(seconds) between polls instead of a timer, when set. The tests set it.
var wait := Callable()
## True once POST /v1/variations answered that the route doesn't exist, for
## the rest of the session (a config fetched before the switch went off
## still says vary: true).
var vary_off := false

var _client: Client
## The last job this generator started and hasn't seen finish (kept through
## Cancel): {"id", "kind", "key", "source", "poll_path"}, or {}. A later press
## of the same kind (and, for variations, the same source) waits for it
## instead of paying for a new one.
var _last := {}
## Bumped by cancel() and every new job, so an old poll loop stops.
var _token := 0
var _busy := false


func _init(client: Client) -> void:
	_client = client
	name = "SoundzaGenerator"


func is_busy() -> bool:
	return _busy


## Stops polling the job in progress. Its call returns with error_code "cancelled".
func cancel() -> void:
	_token += 1
	_busy = false


## Generates a sound effect: `takes` takes of `duration` seconds.
func generate_sound(prompt: String, duration: float, takes: int) -> Dictionary:
	var body := {"prompt": prompt, "duration_seconds": duration, "takes": takes, "wait": false, "for": "godot"}
	return await _run("sound", "/generations", body, "/generations/", Takes.title_from(prompt))


## Generates music: a seamless loop with model "stable", a full track with "lyria".
func generate_music(description: String, model: String, scene := "", mood := "") -> Dictionary:
	var body := {"description": description, "model": model, "looping": model == "stable"}
	if not scene.strip_edges().is_empty():
		body["scene"] = scene.strip_edges()
	if not mood.strip_edges().is_empty():
		body["mood"] = mood.strip_edges()
	return await _run("music", "/music", body, "/music/", Takes.title_from(description))


## Makes variations of a catalog sound or of a generated take (`source` is
## its result row). Needs a key.
func make_variations(source: Dictionary, takes := VARIATION_TAKES, spread := DEFAULT_SPREAD) -> Dictionary:
	var body := {"takes": clampi(takes, 1, 8), "wait": false}
	if spread in SPREADS:
		body["spread"] = spread
	var generated: Variant = source.get("generated")
	if generated is Dictionary and generated.get("take_id") is String:
		body["take_id"] = generated.take_id
	else:
		body["sound_id"] = String(source.get("id", ""))
	var title := "%s variation" % String(source.get("title", "Sound"))
	var result := await _run("variation", "/variations", body, "/generations/", title, String(body.get("take_id", body.get("sound_id", ""))))
	if result.ok:
		result["set"] = Takes.variation_set(source, result.sounds)
	return result


func _run(kind: String, post_path: String, body: Dictionary, poll_path: String, title: String, source := "") -> Dictionary:
	_token += 1
	var token := _token
	_busy = true
	progress.emit(kind, "starting")
	var job := {}
	var picked_up := false
	# Polls carry the key the job started with, even if the person signs in or
	# out meanwhile: the server finds a guest's job by address and a keyed one
	# by account, so a different key would lose a job that's already paid for.
	var key := _client._settings.api_key()
	if _matches_last(kind, source):
		# A job of this kind started here and not seen finishing (Cancel, Back,
		# or signing in since): wait for it rather than pay for another.
		key = String(_last.key)
		job = {"id": _last.id, "status": "running"}
		picked_up = true
	else:
		var timeout := MUSIC_POST_TIMEOUT_SEC if kind == "music" else Client.TIMEOUT_SEC
		var response := await _client.request_json(HTTPClient.METHOD_POST, post_path, {}, body, "", timeout, key)
		if token != _token:
			return _cancelled()
		job = response.data if response.data is Dictionary else {}
		if not response.ok:
			# Refused before a job exists: the server's code and words go to
			# Output, so the next refusal can be diagnosed.
			print("soundza: %s refused (HTTP %d %s): %s" % [_what(kind), response.status, response.error_code, response.error_message])
			if kind == "variation":
				var code := vary_refusal(response.error_code, response.error_message)
				if code == "vary_off":
					# No such route: api_variation_enabled is off on the server.
					# Make variations hides until the config says otherwise.
					vary_off = true
					vary_off_changed.emit()
				if code != response.error_code:
					var refused := _error(code, response.error_message, kind, response.data)
					refused["response"] = response
					refused["stage"] = "post"
					return _done(token, refused)
			if response.error_code == "generation_in_progress":
				# Account-wide: the running job may be another kind, or not ours.
				# Only one started here of this kind (and source) is waited for.
				var running := running_job_id(response)
				if running.is_empty() or not (_matches_last(kind, source) and running == String(_last.id)):
					return _done(token, _error("other_running", "", kind))
				key = String(_last.key)
				job = {"id": running, "status": "running"}
				picked_up = true
			else:
				var failed := _failure(response, kind)
				# Only a refused start can be retried after signing in (G5).
				failed["stage"] = "post"
				return _done(token, failed)
		elif job.get("id") is String:
			_last = {"id": job.id, "kind": kind, "key": key, "source": source}
	var id := String(job.get("id", ""))
	var started := Time.get_ticks_msec()
	var limit_ms := (MUSIC_TIMEOUT_SEC if kind == "music" else SOUND_TIMEOUT_SEC) * 1000
	var failures := 0
	while _status(job) in ["queued", "running"]:
		progress.emit(kind, _status(job))
		if id.is_empty():
			return _done(token, _error("bad_response", "Something went wrong. Try again.", kind))
		if Time.get_ticks_msec() - started > limit_ms:
			return _done(token, _error("timed_out", "", kind))
		await _wait(_poll_after(job, kind))
		if token != _token:
			return _cancelled()
		var poll := await _client.request_json(HTTPClient.METHOD_GET, poll_path + id.uri_encode(), {}, null, "", Client.TIMEOUT_SEC, key)
		if token != _token:
			return _cancelled()
		if poll.ok and poll.data is Dictionary:
			job = poll.data
			failures = 0
		elif poll.error_code == "rate_limited":
			# Too many status checks: wait as long as it says, then go on.
			var wait_sec := maxi(Takes.retry_after(poll.data), 5)
			if Time.get_ticks_msec() - started + wait_sec * 1000 > limit_ms:
				# A limit that outlasts the job's time: stop and pass on the server's words.
				return _done(token, _error("poll_limited", poll.error_message, kind))
			job = job.duplicate()
			job["poll_after_seconds"] = wait_sec
			job["_retry_after"] = true
		elif poll.error_code in ["offline", "server_error", "bad_response"] and failures < MAX_POLL_FAILURES:
			failures += 1
		else:
			# Gone, or refused for good: a later press starts afresh. A dropped
			# connection keeps it, so the next press picks it up again.
			if not poll.error_code in ["offline", "server_error", "bad_response"]:
				_forget(id)
			return _done(token, _failure(poll, kind))

	# Finished one way or the other: a later press starts a new job.
	_forget(id)
	if _status(job) != "succeeded":
		var error: Variant = job.get("error")
		var message: String = String(error.get("message", "")) if error is Dictionary else ""
		var result := _error("generation_failed", message, kind)
		result["job"] = job
		return _done(token, result)
	if picked_up and kind == "sound" and job.get("prompt") is String and not String(job.prompt).strip_edges().is_empty():
		title = Takes.title_from(String(job.prompt))
	var sounds: Array[Dictionary] = []
	if kind == "music":
		var music := Takes.music_sound(job, title)
		if not music.is_empty():
			sounds.append(music)
	else:
		sounds = Takes.takes_of(job, title, kind)
	if sounds.is_empty():
		var empty := _error("generation_failed", "", kind)
		empty["job"] = job
		return _done(token, empty)
	return _done(token, {"ok": true, "sounds": sounds, "job": job, "error": "", "error_code": "", "response": null, "picked_up": picked_up})


func _matches_last(kind: String, source: String) -> bool:
	return not _last.is_empty() and _last.kind == kind and (kind != "variation" or _last.source == source)


func _forget(id: String) -> void:
	if not _last.is_empty() and _last.id == id:
		_last = {}


## The running job's id from a generation_in_progress refusal, or "".
## POST /generations and /variations send it in error.details; music doesn't.
static func running_job_id(response: Client.Response) -> String:
	if response.ok or response.error_code != "generation_in_progress" or not response.data is Dictionary:
		return ""
	var error: Variant = response.data.get("error")
	var details: Variant = error.get("details") if error is Dictionary else null
	var id: Variant = details.get("id") if details is Dictionary else null
	return String(id) if id is String else ""


func _wait(seconds: float) -> void:
	if wait.is_valid():
		await wait.call(seconds)
	else:
		await get_tree().create_timer(seconds).timeout


static func _status(job: Dictionary) -> String:
	return String(job.get("status", ""))


static func _poll_after(job: Dictionary, kind: String) -> float:
	var after: Variant = job.get("poll_after_seconds")
	if job.get("_retry_after") == true:
		# A 429's retry_after: wait all of it (the time limit check stops a long one).
		return maxf(float(after), 1.0)
	if after is int or after is float:
		return clampf(float(after), 1.0, 60.0)
	return MUSIC_POLL_SEC if kind == "music" else SOUND_POLL_SEC


func _done(token: int, result: Dictionary) -> Dictionary:
	if token == _token:
		_busy = false
	return result


func _failure(response: Client.Response, kind: String) -> Dictionary:
	var result := _error(response.error_code, response.error_message, kind, response.data)
	result["response"] = response
	return result


## The plugin's own code for a refused variation, from the server's code
## and message (variations.ts): the route missing (the switch is off), the
## source too long, an ambience, a sound that isn't a source, or gone.
static func vary_refusal(code: String, message: String) -> String:
	match code:
		"not_found":
			return "vary_off" if message.contains("no API route") else "vary_gone"
		"unsupported_source":
			if message.contains("seconds long"):
				return "vary_too_long"
			if message.contains("ambience"):
				return "vary_ambience"
			return "vary_unsupported"
		"take_expired":
			return "vary_expired"
		"invalid_request":
			return "vary_invalid"
		"generation_unavailable":
			return "vary_off"
	return code


static func _what(kind: String) -> String:
	return "music" if kind == "music" else ("variations" if kind == "variation" else "sound")


static func _error(code: String, message: String, kind: String, data: Variant = null) -> Dictionary:
	var what := _what(kind)
	return {"ok": false, "sounds": [], "job": {}, "error": Takes.error_text(code, message, data, what), "error_code": code, "response": null}


static func _cancelled() -> Dictionary:
	return {"ok": false, "sounds": [], "job": {}, "error": "", "error_code": "cancelled", "response": null}
