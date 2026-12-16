@tool
extends RefCounted
## The Soundza sounds in a project, read from `.soundza.json` (written by
## import), and the plain text for a game's credits screen. Pure functions,
## so the tests run them without an editor.

const Records := preload("../../import/records.gd")

const HEADING := "Sounds"
## The thank-you line. Optional: the credits view offers it and never requires it
## (the credit we ask for: https://soundza.com/developers#credit).
const THANK_YOU := "Thanks to soundza.com for the free sounds."
const AI_LABEL := "made with AI"
const SOME_AI_LABEL := "made with some AI"
const SOME_AI_TAKES_LABEL := "some takes made with AI"


## The project's sounds: {"entries": [...], "missing": n}.
##
## One entry per sound still in the project, sorted by title:
## {id, ids, title, creator, ai, some_ai, some_ai_takes, url, files, removed_at}.
## `ai` and `some_ai` read the records' `ai_content` ("ai" / "some_ai", as the
## API gives it); a record from an older version has only the `ai` flag, which
## counts as AI. A sound imported more than once takes the strongest:
## ai_content "ai", then "some_ai", then the old flag.
## `ids` holds the sound's id and its takes' ids. The same sound imported twice
## is one entry with both files. So are AI takes with the same title and no
## page of their own (a take added, then a set of variations made from the
## same prompt): they'd be the same line on a credits screen. `removed` is {id: removed_at} (removals.gd);
## `removed_at` is "" when no id of the sound was removed. A record whose file
## is gone from the project is left out and counted in `missing`.
static func read(root: String, removed := {}) -> Dictionary:
	var by_id := {}
	var gone := 0
	for record: Variant in Records.read_record(root).get("sounds", []):
		if not (record is Dictionary) or String(record.get("id", "")).is_empty():
			continue
		var file := String(record.get("file", ""))
		if not file.is_empty() and not FileAccess.file_exists(file) and not ResourceLoader.exists(file):
			gone += 1
			continue
		var id := String(record.id)
		var key := _entry_key(record)
		var entry: Dictionary = by_id.get(key, {
			"id": id, "ids": [id], "title": String(record.get("title", "")).strip_edges(),
			"creator": _text(record.get("creator")), "ai": false, "some_ai": false, "ai_rank": 0, "some_ai_takes": false,
			"url": String(record.get("url", "")), "files": [], "removed_at": "",
		})
		var rank := _ai_rank(record)
		if rank > int(entry.ai_rank):
			entry.ai_rank = rank
			entry.ai = rank == AI_RANK_AI or rank == AI_RANK_FLAG
			entry.some_ai = rank == AI_RANK_SOME
		if not file.is_empty() and not entry.files.has(file):
			entry.files.append(file)
		if not entry.ids.has(id):
			entry.ids.append(id)
		for take: Variant in record.get("takes", []):
			if not (take is Dictionary):
				continue
			var take_id := String(take.get("id", ""))
			if not take_id.is_empty() and not entry.ids.has(take_id):
				entry.ids.append(take_id)
			if take.get("ai") == true:
				entry.some_ai_takes = true
		by_id[key] = entry
	var out: Array[Dictionary] = []
	for id: String in by_id:
		var entry: Dictionary = by_id[id]
		if entry.ai:
			entry.some_ai_takes = false
		entry.erase("ai_rank")
		for sound_id: String in entry.ids:
			if removed.has(sound_id):
				entry.removed_at = String(removed[sound_id])
				break
		out.append(entry)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var at := String(a.title).naturalnocasecmp_to(String(b.title))
		return at < 0 if at != 0 else String(a.id) < String(b.id))
	return {"entries": out, "missing": gone}


## One credits line: `Coin Pickup by Jane Doe`, `Boss Theme (made with AI)`.
static func line(entry: Dictionary) -> String:
	var text := String(entry.get("title", ""))
	if text.is_empty():
		text = "Untitled"
	var creator := String(entry.get("creator", ""))
	if not creator.is_empty():
		text += " by " + creator
	if entry.get("some_ai") == true:
		text += " (%s)" % SOME_AI_LABEL
	elif entry.get("ai") == true:
		text += " (%s)" % AI_LABEL
	elif entry.get("some_ai_takes") == true:
		text += " (%s)" % SOME_AI_TAKES_LABEL
	return text


## The text for "Copy for credits screen": a heading, one line per sound,
## and the thank-you line when `thank_you` is on. "" when there are no sounds.
static func credits_text(list: Array, thank_you: bool) -> String:
	if list.is_empty():
		return ""
	var lines := PackedStringArray([HEADING])
	for entry: Dictionary in list:
		lines.append(line(entry))
	if thank_you:
		lines.append("")
		lines.append(THANK_YOU)
	return "\n".join(lines) + "\n"


## What to search for to replace a sound: its title without the take or
## version number ("Laser 3" -> "Laser", "Boss Battle 5 V1" -> "Boss Battle").
static func replacement_query(entry: Dictionary) -> String:
	var words := String(entry.get("title", "")).strip_edges().split(" ", false)
	while words.size() > 1:
		var last := words[words.size() - 1].to_lower()
		if last.is_valid_int() or (last.length() > 1 and last.begins_with("v") and last.substr(1).is_valid_int()):
			words.remove_at(words.size() - 1)
		else:
			break
	return " ".join(words)


const AI_RANK_FLAG := 1
const AI_RANK_SOME := 2
const AI_RANK_AI := 3


## How strongly a record says AI: ai_content "ai" 3, "some_ai" 2, only the
## old `ai` flag 1, none 0.
static func _ai_rank(record: Dictionary) -> int:
	match record.get("ai_content"):
		"ai":
			return AI_RANK_AI
		"some_ai":
			return AI_RANK_SOME
	return AI_RANK_FLAG if record.get("ai") == true else 0


## What groups records into one entry: the sound's id, or for an AI take
## with no page of its own (made in the plugin), its title and creator.
static func _entry_key(record: Dictionary) -> String:
	if _ai_rank(record) == 0 or String(record.get("url", "")).contains("/sound/"):
		return "id:" + String(record.id)
	return "made:%s|%s" % [String(record.get("title", "")).strip_edges().to_lower(), _text(record.get("creator"))]


static func _text(value: Variant) -> String:
	return String(value).strip_edges() if value is String else ""
