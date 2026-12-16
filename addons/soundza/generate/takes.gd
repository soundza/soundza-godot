@tool
extends RefCounted
## Turns generation answers into result rows, and API errors into plain words.
##
## A take becomes a "sound" shaped like a search result, so it shows in a
## ResultRow (G2) with the AI badge and imports through G3's importer exactly
## like a catalog sound. What a catalog sound gets from its lookup, a take
## carries itself, under "generated":
##
##   "generated": {
##     "kind": "sound" | "music" | "variation",
##     "job_id": "<generation or music job id>",
##     "take_id": "<take id>" (sound and variation takes; what POST /variations takes),
##     "prompt": "<what was asked for>",
##     "files": {"<id>": {"url": "<WAV link>", "ogg_url"?: "<OGG link>"}},
##   }
##
## The importer skips the lookup for these and downloads from "files". The
## links are on soundza.com, not the API, so they're fetched with no headers
## (format C4). Every take has ai_content "ai", so the license file and
## .soundza.json mark it AI-generated.

const LICENSE_URL := "https://soundza.com/license"
const SITE_URL := "https://soundza.com"
## " — " as the license file uses it between a line's parts (import/records.gd).
const SEPARATOR := " — "
const Words := preload("../ui/words.gd")
## When generating needs an account (guest access off, or a full track as a guest).
const SIGN_IN_TEXT := "Generating needs a free account. Sign in and it will start."


## One take of a sound generation or a variation job, as a result row.
## `title` names it; a job with several takes numbers them.
static func take_sound(job: Dictionary, take: Dictionary, title: String, kind := "sound") -> Dictionary:
	var id := String(take.get("id", ""))
	var url := String(take.get("url", ""))
	var sound := _base(id, title, "sound_effect", take.get("duration_seconds"), String(job.get("prompt", "")))
	if take.get("preview_url") is String:
		sound["preview_files"] = [{"type": "audio/mpeg", "link": take.preview_url}]
	sound["generated"] = {
		"kind": kind,
		"job_id": String(job.get("id", "")),
		"take_id": id,
		"prompt": String(job.get("prompt", "")),
		"files": {id: {"url": url}},
	}
	return sound


## Every take of a finished sound or variation job, best first.
static func takes_of(job: Dictionary, title: String, kind := "sound") -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var takes: Variant = job.get("takes")
	if not takes is Array:
		return out
	var count := 0
	for take: Variant in takes:
		if take is Dictionary and take.get("id") is String and take.get("url") is String:
			count += 1
	var n := 0
	for take: Variant in takes:
		if not (take is Dictionary and take.get("id") is String and take.get("url") is String):
			continue
		n += 1
		var name := title if count == 1 and kind == "sound" else "%s %d" % [title, n]
		var sound := take_sound(job, take, name, kind)
		if count > 1 or kind != "sound":
			# Rows show "Take 2" in the meta line: a narrow row trims the
			# title's number away (ui/results/result_row.gd take_label()).
			sound.generated["take"] = n
		out.append(sound)
	return out


## A finished music job (GET /v1/music/{id}) as a result row: a Stable loop
## (`loop`, seamless) or a full track (`track`). Format C2: `ogg_url` next to
## `url`, so the importer can take the OGG. {} when it has neither.
static func music_sound(job: Dictionary, title: String) -> Dictionary:
	var looped: Variant = job.get("loop")
	var track: Variant = looped if looped is Dictionary else job.get("track")
	if not (track is Dictionary and track.get("url") is String):
		return {}
	var id := String(job.get("id", ""))
	var sound := _base(id, title, "music", track.get("duration_s"), String(job.get("prompt", "")))
	if track.get("preview_url") is String:
		sound["preview_files"] = [{"type": "audio/mpeg", "link": track.preview_url}]
	# A loop is seamless (C2); a full track has an ending, so it doesn't loop.
	sound["loop"] = {"seamless": looped is Dictionary}
	if track.get("bpm") is int or track.get("bpm") is float:
		sound["bpm"] = track.bpm
	var file := {"url": track.url}
	if track.get("ogg_url") is String:
		file["ogg_url"] = track.ogg_url
	sound["generated"] = {
		"kind": "music",
		"job_id": id,
		"prompt": String(job.get("prompt", "")),
		"files": {id: file},
	}
	return sound


## The sound a set of variations is added as (G3's "Add as a set"): the
## original first, then each take. The original downloads as it always does
## (a catalog sound through the API, a generated take from its own link).
static func variation_set(source: Dictionary, takes: Array[Dictionary]) -> Dictionary:
	var out := source.duplicate(true)
	var files := {}
	var source_generated: Variant = source.get("generated")
	if source_generated is Dictionary and source_generated.get("files") is Dictionary:
		files.merge(source_generated.files)
	var items := []
	for take in takes:
		items.append({"id": take.id, "kind": "ai"})
		files.merge(take.generated.files)
	out["variations"] = {"ai": items.size(), "items": items}
	var generated: Dictionary = source_generated.duplicate(true) if source_generated is Dictionary else {"kind": "catalog"}
	generated["files"] = files
	# kind "catalog": the importer still looks the original up (license entry,
	# mix, loop), then keeps these takes and links.
	out["generated"] = generated
	return out


## "Magic sparkle chime" from "magic sparkle chime".
static func title_from(prompt: String) -> String:
	var text := prompt.strip_edges()
	if text.is_empty():
		return "Generated sound"
	return text.left(1).to_upper() + text.substr(1)


## Seconds to wait before trying again, from an error body: the API puts it in
## error.retry_after or error.details.retry_after. 0 when it doesn't say.
static func retry_after(data: Variant) -> int:
	var error: Variant = data.get("error") if data is Dictionary else null
	if not error is Dictionary:
		return 0
	var value: Variant = error.get("retry_after")
	var details: Variant = error.get("details")
	if not (value is int or value is float) and details is Dictionary:
		value = details.get("retry_after")
	return maxi(0, int(value)) if value is int or value is float else 0


## What to tell the person when a generation couldn't start or failed: the
## plugin's own words (ui/words.gd), never the server's. `what` is "sound",
## "music" or "variations". `message` is the server's, for debug output only.
static func error_text(code: String, message: String, data: Variant, what: String) -> String:
	if Words.debug() and not message.is_empty():
		print("[soundza] %s failed: %s %s" % [what, code, message])
	if code == "missing_key":
		return SIGN_IN_TEXT
	return Words.line(code, data, what)


static func _base(id: String, title: String, type: String, duration: Variant, prompt: String) -> Dictionary:
	var sound := {
		"id": id,
		"title": title,
		"type": type,
		"ai_content": "ai",
		"url": SITE_URL,
		"file_extension": "wav",
		"license": {"url": LICENSE_URL},
		# Used in place of a catalog sound's license line (import/records.gd keeps
		# everything after the file name): no expiring link, and marked AI.
		"optional_license_file": {"entry": "\n- file%s\"%s\"%sAI-generated with soundza.com [AI-generated]" % [SEPARATOR, prompt if not prompt.is_empty() else title, SEPARATOR]},
	}
	if duration is int or duration is float:
		sound["duration"] = float(duration)
	return sound

