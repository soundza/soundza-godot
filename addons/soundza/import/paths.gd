@tool
extends RefCounted
## Where an imported sound goes and what it's called, and which file to fetch.
## Pure functions over the API's sound fields, so the tests can run them
## without an editor.

## Folders under the audio folder (Project Settings › Soundza › Audio folder).
const SFX := "sfx"
const UI := "ui"
const MUSIC := "music"
const AMBIENCE := "ambience"

## The longest file name stem we make from a title.
const MAX_STEM := 60
## `GET /v1/sounds/{id}/file?format=ogg` refuses sounds longer than this,
## so they come as WAV.
const MAX_OGG_SECONDS := 300.0
const WINDOWS_RESERVED: Array[String] = [
	"con", "prn", "aux", "nul",
	"com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9",
	"lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9",
]


## The sound's mix role (`mix.role` from `GET /v1/sounds/{id}?for=godot`), or
## a guess from `type` when there's no mix (an older or lighter answer).
static func role(sound: Dictionary) -> String:
	var mix: Variant = sound.get("mix")
	if mix is Dictionary and mix.get("role") is String:
		return mix.role
	match String(sound.get("type", "")):
		"music":
			return "music"
		"ambience":
			return "ambience"
	return "effect"


## sfx, ui, music or ambience, from the role.
static func folder_for(sound: Dictionary) -> String:
	match role(sound):
		"ui":
			return UI
		"music":
			return MUSIC
		"ambience":
			return AMBIENCE
	return SFX


## The audio bus the plugin adds for this kind of sound (SFX, UI, Music or Ambience).
static func bus_for(sound: Dictionary) -> String:
	match folder_for(sound):
		UI:
			return "UI"
		MUSIC:
			return "Music"
		AMBIENCE:
			return "Ambience"
	return "SFX"


static func is_music_or_ambience(sound: Dictionary) -> bool:
	return folder_for(sound) in [MUSIC, AMBIENCE]


## The sound's `loop`, or {} when the API didn't send one.
static func loop_info(sound: Dictionary) -> Dictionary:
	var loop: Variant = sound.get("loop")
	return loop if loop is Dictionary else {}


## A loop window: the sound loops between `start_s` and `end_s` of the WAV.
static func has_loop_window(sound: Dictionary) -> bool:
	var loop := loop_info(sound)
	return _is_number(loop.get("end_s")) and float(loop.end_s) > loop_start(sound)


## Where the loop starts, in seconds (0 when the API doesn't say).
static func loop_start(sound: Dictionary) -> float:
	var start: Variant = loop_info(sound).get("start_s")
	return maxf(float(start), 0.0) if _is_number(start) else 0.0


## Whether the imported file should loop. A loop window or `seamless: true`
## says so. Music and ambience loop by default when the API doesn't
## say, unless it says `seamless: false`.
static func should_loop(sound: Dictionary) -> bool:
	if has_loop_window(sound):
		return true
	var loop := loop_info(sound)
	if loop.get("seamless") is bool:
		return loop.seamless
	return is_music_or_ambience(sound)


## "ogg" or "" (the file as listed, usually WAV). Music and ambience come as
## OGG when the project prefers it (Project Settings › Soundza › Music format),
## except a loop window: its points are in the WAV, and the OGG is the whole
## file, so it comes as WAV. Sounds too long for an OGG copy come as listed.
static func format_for(sound: Dictionary, music_format: String) -> String:
	if not is_music_or_ambience(sound) or music_format != "ogg" or has_loop_window(sound):
		return ""
	if _is_number(sound.get("duration")) and float(sound.duration) > MAX_OGG_SECONDS:
		return ""
	return "ogg"


## Audio file extensions the plugin will write. Anything else the server
## sends falls back to "wav".
const AUDIO_EXTENSIONS: Array[String] = ["wav", "ogg", "mp3", "flac"]


## The extension of the file we'll get: "ogg" for an OGG copy, otherwise the
## listed one if it's an audio extension ("wav" when the API doesn't say, or
## says something else).
static func extension_for(sound: Dictionary, format: String) -> String:
	if format == "ogg":
		return "ogg"
	var ext := str(sound.get("file_extension", "")).to_lower().trim_prefix(".")
	return ext if ext in AUDIO_EXTENSIONS else "wav"


## The stem for a sound: from its title, or from the slug in its url when the
## title has no Latin letters or digits ("Гром" would otherwise be "sound").
static func stem_for(sound: Dictionary) -> String:
	var out := stem(String(sound.get("title", "")))
	var url := String(sound.get("url", ""))
	if out == "sound" and not url.is_empty():
		var from_url := stem(url.get_file())
		if from_url != "sound":
			return from_url
	return out


## A file name stem from a title: lower case, "_" between words.
## "Coins Pickup" -> "coins_pickup".
static func stem(title: String) -> String:
	var out := ""
	var gap := false
	for c in title.to_lower():
		var code := c.unicode_at(0)
		if (code >= 97 and code <= 122) or (code >= 48 and code <= 57):
			if gap and not out.is_empty():
				out += "_"
			out += c
			gap = false
		else:
			gap = true
	out = out.substr(0, MAX_STEM).trim_suffix("_")
	if out.is_empty():
		return "sound"
	# Names Windows keeps for devices, with any extension (aux.wav).
	if out in WINDOWS_RESERVED:
		out += "_sound"
	return out


## `<folder>/<stem>.<ext>`, or `<stem>_2.<ext>`, `_3`… when a file (or its
## .import, or a download in progress) is already there. `taken` holds paths
## other imports in this editor have picked but not written yet.
static func unique_path(folder: String, file_stem: String, ext: String, taken := {}) -> String:
	var n := 1
	while true:
		var candidate := folder.path_join("%s%s.%s" % [file_stem, "" if n == 1 else "_%d" % n, ext])
		if not _exists(candidate) and not taken.has(candidate):
			return candidate
		n += 1
	return ""


## A stem that's free for a set: `<stem>.tres` and every `<stem>_NN.<ext>`
## take. "footsteps" when free, else "footsteps_2", and so on.
## `exts`, when given, is each take's own extension (in place of `ext`).
static func unique_set_stem(folder: String, file_stem: String, ext: String, takes: int, taken := {}, exts := PackedStringArray()) -> String:
	var n := 1
	while true:
		var candidate := file_stem if n == 1 else "%s_%d" % [file_stem, n]
		var tres := folder.path_join(candidate + ".tres")
		var free := not _exists(tres) and not taken.has(tres)
		for i in takes:
			var take := folder.path_join(take_name(candidate, i, exts[i] if i < exts.size() else ext))
			if _exists(take) or taken.has(take):
				free = false
		if free:
			return candidate
		n += 1
	return ""


## "footsteps_01.wav": the kit export's numbering.
static func take_name(set_stem: String, index: int, ext: String) -> String:
	return "%s_%02d.%s" % [set_stem, index + 1, ext]


## The audio folder from Project Settings, as "res://audio".
static func audio_root(setting: Variant) -> String:
	var root := String(setting if setting != null else "res://audio/").strip_edges()
	if root.is_empty():
		root = "res://audio/"
	if not root.begins_with("res://"):
		root = "res://" + root.trim_prefix("/")
	return root.trim_suffix("/") if root != "res://" else root


## `path` relative to the audio folder, for the license file ("sfx/coin.wav").
static func relative_to(root: String, path: String) -> String:
	var prefix := root if root.ends_with("/") else root + "/"
	return path.trim_prefix(prefix)


## The sample rate in a WAV file's header, or 0 when it can't be read.
static func wav_sample_rate(path: String) -> int:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null or file.get_length() < 12:
		return 0
	if file.get_buffer(4).get_string_from_ascii() != "RIFF":
		return 0
	file.get_32()
	if file.get_buffer(4).get_string_from_ascii() != "WAVE":
		return 0
	while file.get_position() + 8 <= file.get_length():
		var chunk := file.get_buffer(4).get_string_from_ascii()
		var size := file.get_32()
		if chunk == "fmt ":
			if size < 8:
				return 0
			file.get_16()  # format
			file.get_16()  # channels
			return file.get_32()
		file.seek(file.get_position() + size + (size % 2))
	return 0


static func _exists(path: String) -> bool:
	# .part: another import is still downloading to this name.
	return FileAccess.file_exists(path) or FileAccess.file_exists(path + ".import") or FileAccess.file_exists(path + ".part")


static func _is_number(value: Variant) -> bool:
	return value is int or value is float
