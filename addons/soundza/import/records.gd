@tool
extends RefCounted
## The two files every import updates, both in one fixed place (HOME, the
## project root) whatever the audio folder is, so credits, removals and reuse
## see every import even if the audio folder changes:
## - the license file (Project Settings › Soundza › License file): a header
##   once, then one line per imported file;
## - `.soundza.json`: what was imported, for credits (G7) and removals.
##
## Shape of `.soundza.json`:
##   {"version": 1, "sounds": [{
##     "id": "<sound id>", "file": "res://audio/sfx/coin.wav", "title": "Coin",
##     "url": "https://soundza.com/sound/coin", "creator": "Name" | null,
##     "ai": false, "ai_content": "ai" | "some_ai" (only when made with AI),
##     "license": "https://soundza.com/license",
##     "imported": "2026-12-10T12:00:00",
##     "takes": [{"id": "<sound or variation id>", "file": "…", "ai": false}]  (sets only)
##   }]}
## `ai_content` is the API's value as given (G7's credits tell "made with AI"
## from "made with some AI"); `ai` stays for records written before it, and
## is true for both.

const Paths := preload("paths.gd")

## Where `.soundza.json` and the license file live. License lines name files
## relative to it ("audio/sfx/coin.wav").
const HOME := "res://"
const RECORD_FILE := ".soundza.json"

## For the tests only: another place for both files. "" in normal use.
static var home_override := ""


## Where both files are: HOME, unless a test moved them.
static func home() -> String:
	return home_override if not home_override.is_empty() else HOME
const RECORD_VERSION := 1

## The header the API sends as optional_license_file.header
## (LICENSE_FILE_HEADER in src/server/public-api/serialize.ts), for an answer
## without one.
const DEFAULT_HEADER := """Sounds from Soundza — https://soundza.com
=========================================
Licensed under the Soundza Standard License: https://soundza.com/license
Free for commercial and personal use. No attribution required. If this project is shared publicly, a link to soundza.com is appreciated, e.g. 'Sound effects: soundza.com'.
Do not redistribute the files on their own or in a sample pack, resell them, or train AI on them.

Sounds:"""

const SEPARATOR := " — "
## Godot's "reload files changed on disk without asking" editor setting.
const AUTO_RELOAD := "text_editor/behavior/files/auto_reload_scripts_on_external_change"


## One license line for `file_name`, starting with a newline like the API's.
## Uses the API's entry (optional_license_file.entry) with our file name in
## place of the one it names, so its wording (creator, AI label) stays the
## server's. Without one, builds the same line from the sound's fields.
## `ai` marks an AI-made take of a set.
static func license_entry(sound: Dictionary, file_name: String, ai := false) -> String:
	var entry := ""
	var license_file: Variant = sound.get("optional_license_file")
	var api_entry: Variant = license_file.get("entry") if license_file is Dictionary else null
	if api_entry is String and api_entry.begins_with("\n- ") and api_entry.contains(SEPARATOR):
		entry = "\n- " + file_name + api_entry.substr(api_entry.find(SEPARATOR))
	else:
		var creator := creator_name(sound)
		entry = "\n- %s%s\"%s\"%s%s%s" % [
			file_name, SEPARATOR, String(sound.get("title", "Untitled")),
			" by " + creator if not creator.is_empty() else "", SEPARATOR, String(sound.get("url", "")),
		]
		entry += _ai_label(String(sound.get("ai_content", "")))
	if ai and not entry.contains("[AI-generated]"):
		entry += " [AI-generated]"
	return entry


## Appends `entries` to the license file at `path`, writing the header first
## when the file is new or empty.
## A license file that exists but can't be read is left as it is, and this
## returns ERR_FILE_CANT_READ.
static func append_license(path: String, sound: Dictionary, entries: PackedStringArray) -> Error:
	var text := ""
	if _exists(path):
		var file := FileAccess.open(path, FileAccess.READ)
		if file == null:
			return ERR_FILE_CANT_READ
		text = file.get_as_text()
		var err := file.get_error()
		file.close()
		if err != OK and err != ERR_FILE_EOF:
			return ERR_FILE_CANT_READ
	if text.strip_edges().is_empty():
		var license_file: Variant = sound.get("optional_license_file")
		var header: Variant = license_file.get("header") if license_file is Dictionary else null
		text = header if header is String and not header.is_empty() else DEFAULT_HEADER
	# Entries start with a newline, so the file's last one would leave a blank line.
	text = text.trim_suffix("\n")
	for entry in entries:
		text += entry
	return _write(path, text + "\n")


## Adds an entry to `.soundza.json` in `root`. `takes` is for sets:
## [{"id", "file", "ai"}]. A file we can't read (a merge conflict, a hand
## edit) is left exactly as it is, and this returns ERR_FILE_CORRUPT.
static func append_record(root: String, sound: Dictionary, file: String, takes: Array = []) -> Error:
	var path := root.path_join(RECORD_FILE)
	var record := read_record(root)
	if record.get("unreadable", false):
		return ERR_FILE_CORRUPT
	var entry := {
		"id": String(sound.get("id", "")),
		"file": file,
		"title": String(sound.get("title", "")),
		"url": String(sound.get("url", "")),
		"creator": creator_name(sound) if not creator_name(sound).is_empty() else null,
		"ai": String(sound.get("ai_content", "")) in ["ai", "some_ai"],
		"license": _license_url(sound),
		"imported": Time.get_datetime_string_from_system(true),
	}
	# Named hook for G7 (credits): keep the API's AI value as it came.
	if String(sound.get("ai_content", "")) in ["ai", "some_ai"]:
		entry["ai_content"] = String(sound.ai_content)
	if not takes.is_empty():
		entry["takes"] = takes
	record.sounds.append(entry)
	# Keys keep their order, and whole numbers stay whole (JSON.parse reads
	# every number as a float), so a hand-edited file only gains the entry.
	return _write(path, JSON.stringify(_whole_numbers(record), "\t", false) + "\n")


## `.soundza.json` in `root`, or an empty record. A file we can't read comes
## back empty with "unreadable": true, and nothing here ever overwrites it.
static func read_record(root: String) -> Dictionary:
	var path := root.path_join(RECORD_FILE)
	if not _exists(path):
		return {"version": RECORD_VERSION, "sounds": []}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {"version": RECORD_VERSION, "sounds": [], "unreadable": true}
	var text := file.get_as_text()
	file.close()
	# An empty file or `{}` is a record with nothing in it yet.
	if text.strip_edges().is_empty():
		return {"version": RECORD_VERSION, "sounds": []}
	var json := JSON.new()
	if json.parse(text) == OK and json.data is Dictionary:
		var data: Dictionary = json.data
		if not data.has("sounds"):
			data["sounds"] = []
		if data.sounds is Array:
			return data
	return {"version": RECORD_VERSION, "sounds": [], "unreadable": true}


## The parsed `.soundza.json` for lookups that only read it (row labels and
## the pinned line ask on every refresh): parsed again only when the file's
## modified time changes, or after we write it. Don't change what it returns.
static var _record_cache := {"path": "", "mtime": "-", "record": {}}


static func _cached_record(root: String) -> Dictionary:
	var path := root.path_join(RECORD_FILE)
	# The size too: a hand edit in the same second as our last read.
	var mtime := "%d:%d" % [FileAccess.get_modified_time(path), _size(path)] if FileAccess.file_exists(path) else ""
	if _record_cache.path != path or _record_cache.mtime != mtime:
		_record_cache = {"path": path, "mtime": mtime, "record": read_record(root)}
	return _record_cache.record


static func _size(path: String) -> int:
	var file := FileAccess.open(path, FileAccess.READ)
	return file.get_length() if file != null else -1


## The newest entry in `.soundza.json` for `sound_id` whose files are all still
## in the project, or {}. A set matches only an entry with takes, and a single
## file only one without, whose extension is in `exts`.
## With `require_imported` (in the editor), every file must also have been
## imported by Godot without error.
static func find_existing(root: String, sound_id: String, exts: PackedStringArray, is_set: bool, require_imported := false) -> Dictionary:
	if sound_id.is_empty():
		return {}
	var sounds: Variant = read_record(root).get("sounds")
	if not sounds is Array:
		return {}
	for i in range(sounds.size() - 1, -1, -1):
		var entry: Variant = sounds[i]
		if not entry is Dictionary or entry.get("id") != sound_id or not entry.get("file") is String:
			continue
		var takes: Variant = entry.get("takes")
		if is_set != (takes is Array and not takes.is_empty()):
			continue
		if not FileAccess.file_exists(entry.file):
			continue
		if is_set:
			var all_there := true
			for take: Variant in takes:
				if not take is Dictionary or not take.get("file") is String or not FileAccess.file_exists(take.file):
					all_there = false
				elif require_imported and imported_state(take.file) != 1:
					all_there = false
			if all_there:
				return entry
		elif String(entry.file).get_extension().to_lower() in exts and (not require_imported or imported_state(entry.file) == 1):
			return entry
	return {}


## The newest entry in `.soundza.json` whose file (a sound, or a set's .tres)
## is `path`, or {}. Answers "which sound is on this node?".
static func entry_for_file(root: String, path: String) -> Dictionary:
	if path.is_empty():
		return {}
	var sounds: Variant = _cached_record(root).get("sounds")
	if not sounds is Array:
		return {}
	for i in range(sounds.size() - 1, -1, -1):
		var entry: Variant = sounds[i]
		if entry is Dictionary and entry.get("file") == path and entry.get("id") is String:
			return entry
	return {}


## 1 once Godot has imported `path`, -1 if it couldn't, 0 while it hasn't yet.
## Godot writes the imported file's path into the .import file when it
## imports (ours, written before, has none yet), and valid=false on failure.
static func imported_state(path: String) -> int:
	var cfg := ConfigFile.new()
	if cfg.load(path + ".import") != OK:
		return 0
	if cfg.get_value("remap", "valid", true) == false:
		return -1
	return 1 if cfg.has_section_key("remap", "path") or cfg.has_section_key("deps", "dest_files") else 0


## Whether a file is at `path`, even one we can't read (FileAccess.file_exists
## opens the file, so in Godot 4.3 it says false for an unreadable one).
static func _exists(path: String) -> bool:
	if FileAccess.file_exists(path):
		return true
	var dir := DirAccess.open(path.get_base_dir())
	return dir != null and dir.file_exists(path.get_file())


static func _whole_numbers(value: Variant) -> Variant:
	if value is float and is_finite(value) and value == floorf(value) and absf(value) < 9.0e15:
		return int(value)
	if value is Dictionary:
		var out := {}
		for key: Variant in value:
			out[key] = _whole_numbers(value[key])
		return out
	if value is Array:
		return value.map(_whole_numbers)
	return value


static func creator_name(sound: Dictionary) -> String:
	var creator: Variant = sound.get("creator")
	if creator is Dictionary and creator.get("name") is String:
		return creator.name
	return ""


## Shows the new text in any script editor tab that has these files open. The
## script editor only checks files on disk when the editor window gets focus,
## and we wrote them while it had focus, so an open tab kept the old copy.
## This runs that check with auto-reload on for the moment: a tab without
## unsaved edits reloads, and one with unsaved edits gets Godot's usual
## "reload or keep" question.
static func reload_open_tabs() -> void:
	if not Engine.is_editor_hint():
		return
	var script_editor := EditorInterface.get_script_editor()
	if script_editor == null:
		return
	var settings := EditorInterface.get_editor_settings()
	var had := settings.has_setting(AUTO_RELOAD)
	var was: Variant = settings.get_setting(AUTO_RELOAD) if had else null
	settings.set_setting(AUTO_RELOAD, true)
	# The check is on the ScriptEditor in 4.3, and on its
	# DocumentEditorContainer child in 4.8.
	script_editor.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	for container in script_editor.find_children("*", "DocumentEditorContainer", true, false):
		container.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	# Put the person's setting back exactly as it was.
	if had:
		settings.set_setting(AUTO_RELOAD, was)
	else:
		settings.erase(AUTO_RELOAD)


## Moves records from before they lived at HOME: `.soundza.json` and the
## license file named `license_name` in `legacy_root` (the audio folder, as
## G3 and G7 kept them) are merged into the ones in `home`, and only then
## removed. Entries already there (same id and file) and license lines
## already there are skipped; moved license lines name their files from
## `home`. Anything unreadable is left exactly as it is. Returns OK when
## there was nothing to do or it's done.
static func merge_legacy(home: String, legacy_root: String, license_name: String) -> Error:
	if legacy_root.trim_suffix("/") == home.trim_suffix("/"):
		return OK
	var old_record := legacy_root.path_join(RECORD_FILE)
	var old_license := legacy_root.path_join(license_name)
	var has_record := _exists(old_record)
	var has_license := _exists(old_license)
	if not has_record and not has_license:
		return OK
	if has_record:
		var old := read_record(legacy_root)
		var now := read_record(home)
		if old.get("unreadable", false) or now.get("unreadable", false) or not old.sounds is Array or not now.sounds is Array:
			return ERR_FILE_CORRUPT
		var seen := {}
		for entry: Variant in now.sounds:
			if entry is Dictionary:
				seen["%s|%s" % [entry.get("id"), entry.get("file")]] = true
		# The old entries are older, so they go first.
		var merged := []
		for entry: Variant in old.sounds:
			if entry is Dictionary and not seen.has("%s|%s" % [entry.get("id"), entry.get("file")]):
				seen["%s|%s" % [entry.get("id"), entry.get("file")]] = true
				merged.append(entry)
		merged.append_array(now.sounds)
		now.sounds = merged
		var err := _write(home.path_join(RECORD_FILE), JSON.stringify(_whole_numbers(now), "\t", false) + "\n")
		if err != OK:
			return err
	if has_license:
		var file := FileAccess.open(old_license, FileAccess.READ)
		if file == null:
			return ERR_FILE_CANT_READ
		var text := file.get_as_text()
		file.close()
		var license_path := home.path_join(license_name)
		var present := FileAccess.get_file_as_string(license_path) if _exists(license_path) else ""
		var header := ""
		var entries := PackedStringArray()
		for line in text.split("\n"):
			if line.begins_with("- ") and line.contains(SEPARATOR):
				var name := line.get_slice(SEPARATOR, 0).trim_prefix("- ")
				var moved := "- " + Paths.relative_to(home, legacy_root.path_join(name)) + line.substr(line.find(SEPARATOR))
				if not present.contains(moved + "\n") and not ("\n" + moved) in entries:
					entries.append("\n" + moved)
			elif entries.is_empty():
				header += line + "\n"
		if not entries.is_empty():
			var err := append_license(license_path, {"optional_license_file": {"header": header.strip_edges()}}, entries)
			if err != OK:
				return err
	if has_record:
		DirAccess.remove_absolute(old_record)
	if has_license:
		DirAccess.remove_absolute(old_license)
	return OK


static func _ai_label(ai_content: String) -> String:
	match ai_content:
		"ai":
			return " [AI-generated]"
		"some_ai":
			return " [made with some AI]"
	return ""


static func _license_url(sound: Dictionary) -> String:
	var license: Variant = sound.get("license")
	if license is Dictionary and license.get("url") is String:
		return license.url
	return "https://soundza.com/license"


## Writes `<path>.tmp` and moves it over `path`, so a crash or a full disk
## mid-write never leaves the person's file half written. The old file is
## moved aside first and put back if the move fails (on Windows a rename
## over a file is delete-then-move), as api/client.gd's _replace_file does.
static func _write(path: String, text: String) -> Error:
	# The modified time has whole seconds: two writes in one second would
	# look unchanged to _cached_record.
	_record_cache = {"path": "", "mtime": "-", "record": {}}
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var tmp := path + ".tmp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(text)
	var err := file.get_error()
	file.close()
	if err != OK:
		DirAccess.remove_absolute(tmp)
		return err
	var backup := path + ".soundza-old"
	var had_old := _exists(path)
	if had_old:
		DirAccess.remove_absolute(backup)
		err = DirAccess.rename_absolute(path, backup)
		if err != OK:
			DirAccess.remove_absolute(tmp)
			return err
	err = DirAccess.rename_absolute(tmp, path)
	if err != OK:
		DirAccess.remove_absolute(tmp)
		if had_old:
			DirAccess.rename_absolute(backup, path)
		return err
	if had_old:
		DirAccess.remove_absolute(backup)
	return OK
