@tool
extends Node
## Add, Add as a set and Use on: the buttons import puts on every search
## result, through the Sounds tab's row_actions hook (format C5).
##
## - Add: looks the sound up (`GET /v1/sounds/{id}?for=godot`), downloads it
##   into the audio folder (sfx, ui, music or ambience), sets its loop import
##   options (format C2), imports it, and adds it to the license file and
##   `.soundza.json`.
## - Add as a set: the sound and its variations as numbered takes, plus an
##   AudioStreamRandomizer `.tres` over them. Variations need a key (format C1),
##   so it shows only when signed in.
## - Use on <node>: Add, then puts it on the selected audio player as one undo
##   step (stream, volume_db from mix.gain_db, and the bus if it exists).
##   "Replace" (the node in its tooltip) when the player already has a sound; "Use on 3
##   nodes" with several players selected (one import, one undo step). After
##   the Inspector button or a right-click on an AudioStream property (G4,
##   set_property_target()), it targets that property instead.
##
## None of them moves the person around: no FileSystem jump, no screen
## switch. Each confirms with a toast on Godot 4.4+, or a line in the view it
## started from on 4.3 (editor/notify.gd), with Undo and Show in FileSystem.
## Files go in the project's audio folder (audio_folder.gd); the first
## import in a project says which, once.
##
## Every request goes through api/client.gd, which sends nothing to the signed
## storage link a download redirects to (format C4).
##
## When the plugin is turned off, the client cancels what's in flight and
## each action ends quietly with error_code "cancelled", releasing its
## per-sound lock and reserved file names on the way out.
##
## A guest over a limit (429 guest_limit, format C1): the client's guest_limit
## signal opens sign-in (G5), and the row button registers itself with
## `sign_in.retry_after_sign_in()`, so the same Add, set or Use on runs again
## once the person has signed in. Its id is "import:<action>:<sound id>", so
## pressing the button twice while blocked still runs it once.

## An import finished, well or not (see import_sound() for `result`).
signal finished(result: Dictionary)

const Client := preload("../api/client.gd")
const Settings := preload("../settings.gd")
const Paths := preload("paths.gd")
const ImportSettings := preload("import_settings.gd")
const Records := preload("records.gd")
const Randomizer := preload("randomizer.gd")
const UseOn := preload("use_on.gd")
const ResultRow := preload("../ui/results/result_row.gd")
const SignIn := preload("../ui/sign_in/sign_in.gd")
const Words := preload("../ui/words.gd")
const AudioFolder := preload("audio_folder.gd")
const Notify := preload("../editor/notify.gd")

## How long to wait for Godot to import downloaded files.
const IMPORT_TIMEOUT_MS := 60_000
## A new filesystem scan starts at most this often while files wait to be
## imported, so a batch gets one scan, not one per file.
const RESCAN_MS := 1000
const ACTION_ADD := "add"
const ACTION_ADD_SET := "add_set"
const ACTION_USE_ON := "use_on"
const ACTION_USE_SET_ON := "use_set_on"
## Failures that a free account gets past: a guest over a limit (429
## guest_limit), and guest files refused (401 missing_key, guest mode off).
const NEEDS_ACCOUNT := ["guest_limit", "missing_key", "key_required"]
## How long a failure line stays in the view.
const FAILURE_SECONDS := 15.0

var _plugin: EditorPlugin
var _client: Client
var _settings: Settings
## The Sounds tab (ui/main_screen.gd): its row_actions.
var _main_screen: Control
## Sign-in (G5), for carrying on after a guest limit. Null in the unit tests.
var _sign_in: SignIn
## "<action>:<sound id>" -> "busy" or "done", for the row buttons.
var _states := {}
## Paths an import in progress has picked and not finished writing, so two
## imports running at once never pick the same name.
var _taken := {}
## Sound ids an action is importing right now (see _lock()).
var _busy_sounds := {}
## The property the Inspector button or a right-click asked to fill (G4):
## {"node": WeakRef, "property": String}, or {}. It holds while that node
## is the one selected.
var _property_target := {}
## Set when an import writes the first record in the project: the folder
## it went in, said once in that import's confirmation (_confirm()).
var _announce_folder := ""
## sound id -> {"path", "ogg"} while downloading, {"importing": true} while
## Godot imports it (busy_label()).
var _stages := {}
## Refreshes the row buttons twice a second while anything is busy, for
## busy_label()'s progress.
var _progress_timer: Timer
## The sound ids already on every Use on target, worked out once per frame
## (every row asks): {"frame": int, "ids": {id: true}}.
var _on_targets := {"frame": -1, "ids": {}}
## Filesystem scans started, for the tests (one per batch).
var scans_started := 0
var _last_scan_ms := -RESCAN_MS


func _init(plugin: EditorPlugin, client: Client, settings: Settings, main_screen: Control, sign_in: SignIn = null) -> void:
	_plugin = plugin
	_client = client
	_settings = settings
	_main_screen = main_screen
	_sign_in = sign_in
	name = "SoundzaImporter"
	_progress_timer = Timer.new()
	_progress_timer.wait_time = 0.5
	_progress_timer.autostart = true
	_progress_timer.timeout.connect(func() -> void:
		if not _stages.is_empty():
			_refresh())
	add_child(_progress_timer)


func _enter_tree() -> void:
	if Engine.is_editor_hint():
		merge_legacy_records()
	var actions = _main_screen.row_actions
	actions.add(ACTION_ADD, _add_label, _on_add, {
		"disabled": _is_busy.bind(ACTION_ADD),
		"tooltip": "Download this sound into your project's audio folder.",
		"order": 10,
	})
	actions.add(ACTION_ADD_SET, _set_label, _on_add_set, {
		"disabled": _is_busy.bind(ACTION_ADD_SET),
		"visible": has_set,
		"tooltip": func(sound: Dictionary) -> String: return "Add all %d takes, plus a randomizer that plays a different one each time." % take_count(sound),
		"order": 15,
	})
	actions.add(ACTION_USE_SET_ON, _use_set_on_label, _on_use_set_on, {
		"disabled": func(sound: Dictionary) -> bool: return _is_busy(sound, ACTION_USE_SET_ON) or _is_set_on(sound),
		"visible": func(sound: Dictionary) -> bool: return has_set(sound) and not targets().is_empty(),
		"tooltip": _use_set_on_tooltip,
		"order": 18,
	})
	actions.add(ACTION_USE_ON, _use_on_label, _on_use_on, {
		"disabled": func(sound: Dictionary) -> bool: return _is_busy(sound, ACTION_USE_ON) or is_on_targets(sound),
		"visible": func(_sound: Dictionary) -> bool: return not targets().is_empty(),
		"tooltip": _use_on_tooltip,
		"order": 20,
	})
	if Engine.is_editor_hint():
		EditorInterface.get_selection().selection_changed.connect(_on_selection_changed)
		# Ctrl+Z (or any edit) can change what's on the selected node.
		if is_instance_valid(_plugin):
			# Undo and redo emit version_changed on 4.3, not history_changed.
			_plugin.get_undo_redo().history_changed.connect(_refresh)
			_plugin.get_undo_redo().version_changed.connect(_refresh)


func _exit_tree() -> void:
	if Engine.is_editor_hint() and EditorInterface.get_selection().selection_changed.is_connected(_on_selection_changed):
		EditorInterface.get_selection().selection_changed.disconnect(_on_selection_changed)
	if Engine.is_editor_hint() and is_instance_valid(_plugin):
		var undo_redo := _plugin.get_undo_redo()
		if undo_redo.history_changed.is_connected(_refresh):
			undo_redo.history_changed.disconnect(_refresh)
		if undo_redo.version_changed.is_connected(_refresh):
			undo_redo.version_changed.disconnect(_refresh)
	if is_instance_valid(_main_screen):
		for id in [ACTION_ADD, ACTION_ADD_SET, ACTION_USE_ON, ACTION_USE_SET_ON]:
			_main_screen.row_actions.remove(id)


# --- the three actions -------------------------------------------------------

## Imports one sound. Returns {"ok": bool, "file": res:// path, "sound": the
## sound with its lookup merged in, "error": message, "response": the failed
## Client.Response (or null)}.
func import_sound(sound: Dictionary) -> Dictionary:
	var looked := await _lookup(sound)
	if not looked.ok:
		return _finish(_failure(looked.response, sound))
	var detail: Dictionary = looked.sound
	await _lock(String(detail.id))
	var result := await _import_one(detail)
	_unlock(String(detail.id))
	return _finish(result)


func _import_one(detail: Dictionary) -> Dictionary:
	var root := _audio_root()
	var folder := root.path_join(Paths.folder_for(detail))
	DirAccess.make_dir_recursive_absolute(folder)

	var format := Paths.format_for(detail, String(_settings.project_setting("soundza/music_format")))
	# Already in the project in the format wanted now, and imported: use that
	# copy, with no new file or license line.
	var existing := Records.find_existing(Records.home(), String(detail.id), PackedStringArray([Paths.extension_for(detail, format)]), false, Engine.is_editor_hint())
	if not existing.is_empty():
		return {"ok": true, "file": String(existing.file), "sound": detail, "error": "", "response": null, "reused": true}
	var path := Paths.unique_path(folder, Paths.stem_for(detail), Paths.extension_for(detail, format), _taken)
	_taken[path] = true
	_stages[String(detail.id)] = {"path": path, "ogg": format == "ogg"}
	var response := await _download(detail, String(detail.id), path, format)
	_taken.erase(path)
	if not response.ok and format == "ogg" and response.error_code in ["invalid_request", "conversion_failed"]:
		# No OGG copy for this one: take the file as listed.
		format = ""
		path = Paths.unique_path(folder, Paths.stem_for(detail), Paths.extension_for(detail, format), _taken)
		_taken[path] = true
		_stages[String(detail.id)] = {"path": path, "ogg": false}
		response = await _download(detail, String(detail.id), path, format)
		_taken.erase(path)
	if not response.ok:
		_stages.erase(String(detail.id))
		return _failure(response, detail)
	# unique_path picked a name with no file and no .import, so both are ours.
	var created := PackedStringArray([path, path + ".import"])

	var rate := 0
	if path.get_extension() == "wav":
		rate = Paths.wav_sample_rate(path)
		if rate == 0 and (detail.get("sample_rate") is int or detail.get("sample_rate") is float):
			rate = int(detail.sample_rate)
	ImportSettings.write(path, ImportSettings.loop_options(detail, path, rate))
	_stages[String(detail.id)] = {"importing": true}
	var state := await _import_files(PackedStringArray([path]))
	_stages.erase(String(detail.id))
	if state == -1:
		# Godot refused it: take it back out, with no license line or record.
		_remove_created(created)
		return _error(detail, "import_failed", "Godot couldn't import %s, so it was removed." % path)
	# Imported, or still waiting on a slow scan: the file is in the project
	# either way, so it gets its license line and record.
	var first := _write_records(root, detail, path, [Records.license_entry(detail, Paths.relative_to(Records.home(), path))])
	if state == 0 and not is_inside_tree():
		return _error(detail, "cancelled", "The plugin was turned off while Godot imported %s." % path)
	if state == 0:
		return _error(detail, "import_failed", "Godot hasn't imported %s yet. The file is saved, and Godot will import it on its next scan." % path)
	if first:
		_announce_folder = root
	return {"ok": true, "file": path, "sound": detail, "error": "", "response": null}


## Imports a sound and its variations as takes, and saves an
## AudioStreamRandomizer over them. Returns import_sound()'s shape, with
## "file" the .tres and "takes" the take paths.
func import_set(sound: Dictionary) -> Dictionary:
	var looked := await _lookup(sound)
	if not looked.ok:
		return _finish(_failure(looked.response, sound))
	var detail: Dictionary = looked.sound
	await _lock(String(detail.id))
	var result := await _import_set_locked(detail)
	_unlock(String(detail.id))
	return _finish(result)


func _import_set_locked(detail: Dictionary) -> Dictionary:
	var takes := [{"id": String(detail.id), "ai": String(detail.get("ai_content", "")) == "ai"}]
	var variations: Variant = detail.get("variations")
	var items: Variant = variations.get("items") if variations is Dictionary else null
	if items is Array:
		for item: Variant in items:
			if item is Dictionary and item.get("id") is String:
				takes.append({"id": item.id, "ai": item.get("kind") == "ai"})
	if takes.size() < 2:
		return _error(detail, "no_variations", "Sign in to soundza to add this sound's variations as a set.")

	var root := _audio_root()
	var existing := Records.find_existing(Records.home(), String(detail.id), PackedStringArray(), true, Engine.is_editor_hint())
	if not existing.is_empty():
		var take_files := PackedStringArray()
		for take: Dictionary in existing.takes:
			take_files.append(String(take.file))
		return {"ok": true, "file": String(existing.file), "takes": take_files, "sound": detail, "error": "", "response": null, "reused": true}
	var folder := root.path_join(Paths.folder_for(detail))
	DirAccess.make_dir_recursive_absolute(folder)
	# Variations are WAV (format C1); the sound itself comes as listed.
	var exts := PackedStringArray()
	for i in takes.size():
		exts.append(Paths.extension_for(detail, "") if i == 0 else "wav")
	var set_stem := Paths.unique_set_stem(folder, Paths.stem_for(detail), exts[0], takes.size(), _taken, exts)
	var claimed := [folder.path_join(set_stem + ".tres")]
	for i in takes.size():
		claimed.append(folder.path_join(Paths.take_name(set_stem, i, exts[i])))
	for path: String in claimed:
		_taken[path] = true
	var result := await _import_set_files(detail, takes, folder, set_stem, exts)
	for path: String in claimed:
		_taken.erase(path)
	return result


func _import_set_files(detail: Dictionary, takes: Array, folder: String, set_stem: String, exts: PackedStringArray) -> Dictionary:
	var root := _audio_root()
	var paths := PackedStringArray()
	# Only what this set writes is ever removed: unique_set_stem picked names
	# with no file, .import or .tres there.
	var created := PackedStringArray()
	for i in takes.size():
		var path := folder.path_join(Paths.take_name(set_stem, i, exts[i]))
		var response := await _download(detail, takes[i].id, path, "")
		if not response.ok:
			_remove_created(created)
			return _failure(response, detail)
		paths.append(path)
		created.append_array([path, path + ".import"])
		takes[i]["file"] = path

	# A set that can't be finished takes its files back out, so no unlisted
	# takes are left in the project.
	var state := await _import_files(paths)
	if state != 1:
		_remove_created(created)
		return _error(detail, "import_failed", "Godot couldn't import the takes in %s." % folder)
	var streams: Array[AudioStream] = []
	for path in paths:
		var stream := load(path) as AudioStream
		if stream == null:
			_remove_created(created)
			return _error(detail, "import_failed", "Godot couldn't load %s." % path)
		streams.append(stream)
	var tres := folder.path_join(set_stem + ".tres")
	created.append(tres)
	var err := ResourceSaver.save(Randomizer.build(streams, Paths.folder_for(detail) == Paths.SFX), tres)
	if err != OK:
		_remove_created(created)
		return _error(detail, "write_failed", "Couldn't save %s: %s." % [tres, error_string(err)])
	if Engine.is_editor_hint():
		EditorInterface.get_resource_filesystem().update_file(tres)

	var entries := PackedStringArray()
	for take: Dictionary in takes:
		entries.append(Records.license_entry(detail, Paths.relative_to(Records.home(), take.file), take.ai))
	if _write_records(root, detail, tres, entries, takes):
		_announce_folder = root
	return {"ok": true, "file": tres, "takes": paths, "sound": detail, "error": "", "response": null}


## Imports a sound and puts it on `node` (an audio player) as one undo step.
## Returns import_sound()'s result, with "properties" what was set.
func use_on(sound: Dictionary, node: Node) -> Dictionary:
	return await use_on_targets(sound, [{"node": node, "property": "stream"}])


## Imports a sound once and puts it on every target ({"node", "property"}) as
## one undo step. Returns import_sound()'s result, with "properties" what was
## set on the first target, "action" the undo history's name and "targets"
## the ones it was set on.
func use_on_targets(sound: Dictionary, wanted: Array) -> Dictionary:
	return _put_on(await import_sound(sound), wanted)


## Imports `sound` with its variations as a set and puts the set's
## randomizer on every target, as one undo step: each play picks a take.
func use_set_on_targets(sound: Dictionary, wanted: Array) -> Dictionary:
	return _put_on(await import_set(sound), wanted)


func _put_on(result: Dictionary, wanted: Array) -> Dictionary:
	if not result.ok:
		return result
	var live := wanted.filter(func(target: Dictionary) -> bool: return is_instance_valid(target.node) and (target.node as Node).is_inside_tree())
	if live.is_empty():
		return _error(result.sound, "node_gone", "The node was removed before the sound was ready, but the file is saved at %s." % result.file)
	var stream := load(result.file) as AudioStream
	if stream == null:
		# Never clear a stream for a file Godot can't load yet.
		return _error(result.sound, "import_failed", "Godot couldn't load %s, so %s is unchanged." % [result.file, UseOn.target_name(live)])
	var use_mix := bool(_settings.project_setting("soundza/set_volume_from_mix"))
	var use_buses := bool(_settings.project_setting("soundza/use_buses"))
	var changes := []
	var replaced := false
	for target: Dictionary in live:
		if (target.node as Node).get(String(target.property)) != null:
			replaced = true
		changes.append([target.node, UseOn.properties_for(target.node, String(target.property), result.sound, stream, use_mix, use_buses)])
	var action := UseOn.action_name(String(result.sound.get("title", "")), live)
	result["applied"] = UseOn.apply_many(_plugin.get_undo_redo(), changes, action)
	result["properties"] = changes[0][1]
	result["action"] = action
	result["targets"] = live
	result["replaced"] = replaced
	return result


## How many takes "Add set" would add: the sound and its variations.
static func take_count(sound: Dictionary) -> int:
	return ResultRow.takes_count(sound)


## Whether `sound` comes as a set (two takes or more) that can be added: the
## takes' files need a key.
func has_set(sound: Dictionary) -> bool:
	return take_count(sound) >= 2 and not _settings.api_key().is_empty()


## What Use on puts the sound on: [{"node", "property"}]. The property the
## Inspector button or a right-click asked for, while its node is the one
## selected; else the stream of every selected audio player. [] when none.
func targets() -> Array:
	if not Engine.is_editor_hint():
		return []
	var nodes := EditorInterface.get_selection().get_selected_nodes()
	var asked: Variant = _property_target.node.get_ref() if not _property_target.is_empty() else null
	if asked is Node and nodes.size() == 1 and nodes[0] == asked:
		return [{"node": asked, "property": String(_property_target.property)}]
	var out := []
	for node in nodes:
		if UseOn.is_player(node):
			out.append({"node": node, "property": "stream"})
	return out


## Hook for G4 (editor/editor_hooks.gd): Use on targets `property` on `node`
## while `node` is the one selected (the Inspector button on an exported
## `hit_sound`, or the property's right-click).
func set_property_target(node: Node, property: String) -> void:
	_property_target = {"node": weakref(node), "property": property} if is_instance_valid(node) else {}
	_refresh()


# --- buttons -----------------------------------------------------------------
# Row buttons read their state from _states, as row_actions asks: rows update
# their buttons in place on refresh(), and a new search makes new rows.

func _add_label(sound: Dictionary) -> String:
	# Beside a set, the single sound says it's the one.
	return _label(ACTION_ADD, sound, "Add just this one" if has_set(sound) else "Add")


func _set_label(sound: Dictionary) -> String:
	return _label(ACTION_ADD_SET, sound, "Add set (%d takes)" % take_count(sound))


## "Use set on JumpSound", "Replace with set" when it has a sound (the
## tooltip names the node), "✓ Set on JumpSound" once it's this set.
func _use_set_on_label(sound: Dictionary) -> String:
	var wanted := targets()
	if _is_set_on(sound):
		return "✓ Set on %s" % UseOn.target_name(wanted)
	var idle := "Use set on %s" % UseOn.target_name(wanted)
	if wanted.size() == 1 and (wanted[0].node as Node).get(String(wanted[0].property)) != null:
		idle = "Replace with set"
	match _states.get(_state_key(ACTION_USE_SET_ON, sound)):
		"busy":
			return busy_label(String(sound.get("id", "")))
	return idle


func _use_set_on_tooltip(sound: Dictionary) -> String:
	var wanted := targets()
	if _is_set_on(sound):
		return "This set is already on %s." % UseOn.target_name(wanted)
	return "Add all %d takes and put them on %s: each play picks one." % [take_count(sound), UseOn.target_name(wanted)]


## Whether every target has this sound's set (its randomizer) on it now.
func _is_set_on(sound: Dictionary) -> bool:
	var id := String(sound.get("id", ""))
	var wanted := targets()
	if id.is_empty() or wanted.is_empty() or _states.get(_state_key(ACTION_USE_SET_ON, sound)) == "busy":
		return false
	for target: Dictionary in wanted:
		var current: Variant = (target.node as Node).get(String(target.property))
		var path := (current as Resource).resource_path if current is Resource else ""
		var entry := Records.entry_for_file(Records.home(), path) if not path.is_empty() else {}
		if String(entry.get("id", "")) != id or not (entry.has("takes") or path.get_extension() == "tres"):
			return false
	return true


## "Use on JumpSound", "Replace" (tooltip "Replace the sound on JumpSound")
## when it already has a sound,
## "Use on hit_sound" for a property, "Use on 3 nodes". "✓ On JumpSound"
## (greyed out, short enough for a dock button) once it's this sound, which
## is also the row's feedback after Use on; its tooltip says it in full.
func _use_on_label(sound: Dictionary) -> String:
	var wanted := targets()
	var idle := "Use on"
	if _is_already_on(sound, wanted):
		return "✓ On %s" % UseOn.target_name(wanted)
	if wanted.size() == 1:
		var current: Variant = (wanted[0].node as Node).get(String(wanted[0].property))
		# "Replace" alone: "Replace on LevelMu…" trimmed in a dock. The
		# tooltip names the node.
		idle = "Replace" if current != null else "Use on %s" % UseOn.target_name(wanted)
	elif wanted.size() > 1:
		idle = "Use on %s" % UseOn.target_name(wanted)
	if has_set(sound):
		# The set has the main button; this is in ⋯, with room to say it.
		idle = "Replace with just this one" if idle == "Replace" else "Use just this one on %s" % UseOn.target_name(wanted)
	return _label(ACTION_USE_ON, sound, idle)


func _is_already_on(sound: Dictionary, wanted: Array) -> bool:
	return not wanted.is_empty() and is_on_targets(sound) and _states.get(_state_key(ACTION_USE_ON, sound)) != "busy"


func _use_on_tooltip(sound: Dictionary) -> String:
	var wanted := targets()
	if _is_already_on(sound, wanted):
		return "%s is already on %s." % [String(sound.get("title", "This sound")), UseOn.target_name(wanted)]
	if wanted.size() == 1 and (wanted[0].node as Node).get(String(wanted[0].property)) != null:
		return "Replace the sound on %s" % UseOn.target_name(wanted)
	return "Add this sound and put it on the selected node."


## "Adding…" while it works, "Added" once an Add is done, "Already in your
## project" when it found the copy already there, else `idle`.
func _label(action: String, sound: Dictionary, idle: String) -> String:
	match _states.get(_state_key(action, sound)):
		"busy":
			return busy_label(String(sound.get("id", "")))
		"done":
			return "Added"
		"reused":
			return "Already in your project"
	return idle


## What a busy row button says, so a long track isn't just "Adding…" for
## twenty seconds: "Converting to OGG…" while the server makes the OGG
## (nothing has come back yet), "Adding… 40%" while it downloads,
## "Importing…" while Godot imports it.
func busy_label(sound_id: String) -> String:
	var stage: Dictionary = _stages.get(sound_id, {})
	if stage.get("importing", false):
		return "Importing…"
	var progress: Array = _client.download_progress(String(stage.get("path", ""))) if stage.has("path") and is_instance_valid(_client) else []
	if progress.size() == 2:
		if int(progress[0]) <= 0 and stage.get("ogg", false):
			return "Converting to OGG…"
		if int(progress[1]) > 0:
			return "Adding… %d%%" % clampi(roundi(100.0 * progress[0] / progress[1]), 0, 99)
	return "Adding…"


## Whether every Use on target already holds `sound` (its stream is the
## file this sound was added as, from `.soundza.json`).
func is_on_targets(sound: Dictionary) -> bool:
	var id := String(sound.get("id", ""))
	if id.is_empty():
		return false
	var frame := Engine.get_process_frames()
	if _on_targets.frame != frame:
		_on_targets = {"frame": frame, "ids": _ids_on(targets())}
	return _on_targets.ids.has(id)


## The sound id on every one of `wanted`, as {id: true}, or {}.
static func _ids_on(wanted: Array) -> Dictionary:
	var shared := ""
	for target: Dictionary in wanted:
		var current: Variant = (target.node as Node).get(String(target.property))
		var path := (current as Resource).resource_path if current is Resource else ""
		var entry := Records.entry_for_file(Records.home(), path) if not path.is_empty() else {}
		# A set's randomizer (.tres, or an entry with takes) isn't the single
		# sound: Use on still puts the one file on.
		var is_set := entry.has("takes") or String(entry.get("file", "")).get_extension() == "tres"
		var id := String(entry.get("id", "")) if not is_set else ""
		if id.is_empty() or (not shared.is_empty() and id != shared):
			return {}
		shared = id
	return {shared: true} if not shared.is_empty() else {}


## For row_actions' "disabled", bound to an action: called as (sound, action).
func _is_busy(sound: Dictionary, action: String) -> bool:
	return _states.get(_state_key(action, sound)) == "busy"


func _on_add(sound: Dictionary, button: Button) -> void:
	var view := view_for(button)
	var title := String(sound.get("title", ""))
	await _run_from(ACTION_ADD, sound, _confirmed.bind(import_sound.bind(sound), view), ["%s goes into your project" % title, "Added %s to your project." % title], "", false, view)


func _on_add_set(sound: Dictionary, button: Button) -> void:
	var view := view_for(button)
	var title := String(sound.get("title", ""))
	await _run_from(ACTION_ADD_SET, sound, _confirmed.bind(import_set.bind(sound), view), ["%s goes into your project as a set" % title, "Added %s to your project as a set." % title], "", false, view)


func _on_use_set_on(sound: Dictionary, button: Button) -> void:
	var wanted := targets()
	if wanted.is_empty():
		return
	var view := view_for(button)
	var refs := []
	var ids := PackedStringArray()
	for target: Dictionary in wanted:
		refs.append({"ref": weakref(target.node), "property": target.property})
		ids.append(str((target.node as Node).get_instance_id()))
	var title := String(sound.get("title", ""))
	var where := UseOn.target_name(wanted)
	await _run_from(ACTION_USE_SET_ON, sound, _confirmed.bind(_use_on_refs.bind(sound, refs, true), view), ["The %s set goes on %s" % [title, where], "The %s set is on %s." % [title, where]],
		"%s:%s" % [_state_key(ACTION_USE_SET_ON, sound), ",".join(ids)], false, view)


func _on_use_on(sound: Dictionary, button: Button) -> void:
	var wanted := targets()
	if wanted.is_empty():
		return
	var view := view_for(button)
	await _use_on_from_row(sound, wanted, view)


func _use_on_from_row(sound: Dictionary, wanted: Array, view: Control = null) -> void:
	# Weak references: a retry after sign-in may come after a node is
	# deleted. The retry id names the nodes, so blocked Use ons on two nodes
	# both run.
	var refs := []
	var ids := PackedStringArray()
	for target: Dictionary in wanted:
		refs.append({"ref": weakref(target.node), "property": target.property})
		ids.append(str((target.node as Node).get_instance_id()))
	var title := String(sound.get("title", ""))
	var where := UseOn.target_name(wanted)
	await _run_from(ACTION_USE_ON, sound, _confirmed.bind(_use_on_refs.bind(sound, refs), view), ["%s goes on %s" % [title, where], "%s is on %s." % [title, where]],
		"%s:%s" % [_state_key(ACTION_USE_ON, sound), ",".join(ids)], false, view)


## Use on for nodes that may be gone by the time it runs.
func _use_on_refs(sound: Dictionary, refs: Array, as_set := false) -> Dictionary:
	var live := []
	for item: Dictionary in refs:
		var node: Variant = item.ref.get_ref()
		if node is Node and (node as Node).is_inside_tree():
			live.append({"node": node, "property": item.property})
	if not live.is_empty():
		if as_set:
			return await use_set_on_targets(sound, live)
		return await use_on_targets(sound, live)
	# Nothing to put it on any more, so nothing is downloaded.
	return _error(sound, "node_gone", "The node was removed, so \"%s\" wasn't added." % String(sound.get("title", "")))


## Runs `work` (an import returning import_sound()'s result) and confirms
## what it did (_confirm()).
func _confirmed(work: Callable, view: Control) -> Dictionary:
	var result: Dictionary = await work.call()
	if result.ok:
		_confirm(result, view)
	return result


## The toast (4.4+) or line (4.3) after an import: what happened, with Undo
## for Use on and Show in FileSystem. Never selects the file itself.
func _confirm(result: Dictionary, view: Control) -> void:
	var title := String(result.sound.get("title", ""))
	var file := String(result.file)
	var show := ["Show in FileSystem", show_in_filesystem.bind(file)]
	var message := ""
	var actions := [show]
	if result.has("action"):
		var wanted: Array = result.targets
		var where := UseOn.target_name(wanted)
		var what := ("the %s set" % title) if result.has("takes") else title
		message = ("Replaced the sound on %s with %s" % [where, what]) if result.get("replaced", false) and wanted.size() == 1 else "Added %s to %s" % [what, where]
		actions = [["Undo", undo_use_on.bind(result.applied, String(result.action)), "Undone"], show]
	elif result.has("takes"):
		message = "Added %s as a set of %d takes" % [title, result.takes.size()]
	elif result.get("reused", false):
		message = "%s is already in your project" % title
	else:
		message = "Added %s to your project" % title
	# The first import in a project says where files go, once.
	if not _announce_folder.is_empty():
		message += " · Saved in %s/ · Change it in Project Settings › Soundza" % _announce_folder.trim_suffix("/")
		_announce_folder = ""
	Notify.confirm(message, actions, view if is_instance_valid(view) else _fallback_view())


## Toast and line "Undo": puts back what Use on changed (UseOn.revert()),
## as its own step in the editor's history ("Soundza: undo use … on …"), so
## Ctrl+Z and Ctrl+Shift+Z stay in step. When it can't (a node was deleted,
## its scene closed, or its sound changed since), nothing changes and a
## toast or line says why. `applied` holds weak references, so an old toast
## never errors.
func undo_use_on(applied: Array, action: String) -> void:
	if not Engine.is_editor_hint() or not is_instance_valid(_plugin):
		return
	var problem := UseOn.revert(_plugin.get_undo_redo(), applied, "soundza: undo " + action.trim_prefix("soundza: "))
	if not problem.is_empty():
		Notify.confirm(problem, [], _fallback_view())


## Toast and line "Show in FileSystem": only when asked.
static func show_in_filesystem(path: String) -> void:
	# A toast can be shown again from the bell long after, when the file may
	# be gone: Godot would log an error for a missing path.
	if not Engine.is_editor_hint() or not FileAccess.file_exists(path):
		return
	var dock := EditorInterface.get_file_system_dock()
	if dock != null:
		dock.navigate_to_path(path)


## The search view a row button is in (the Sounds tab's or the dock's), for
## its line on 4.3 and the folder question. Null outside one.
static func view_for(button: Control) -> Control:
	var node: Node = button
	while node != null:
		if node.has_method("show_line"):
			return node
		node = node.get_parent()
	return null


## Where a line goes when the action didn't come from a row: the dock's view
## while it's on screen, else the Sounds tab's.
func _fallback_view() -> Control:
	var dock: Node = _plugin.get_node_or_null("SoundzaDock") if is_instance_valid(_plugin) else null
	if dock != null and dock.has_method("is_dock_visible") and dock.is_dock_visible():
		return dock.panel().search_view()
	return _main_screen.search_view() if is_instance_valid(_main_screen) and _main_screen.has_method("search_view") else null


## Runs an action from its row button. A failure shows in `view`
## (report_failure()); one that needs an account opens sign-in (G5), which
## runs this again once signed in. `what` is [the pop-up's "<what> as soon as you're in" ("Jump Soft goes
## on JumpSound"), and the line that confirms it once done ("Jump Soft is on
## JumpSound.")], or []. Returns whether it worked, so sign-in confirms only
## what did.
## `retry_id` names the action for sign-in's de-duplication (the state key
## when empty). `retried` is true on the one run after sign-in, which never
## registers again.
func _run_from(action: String, sound: Dictionary, work: Callable, what: Array = [], retry_id := "", retried := false, view: Control = null) -> bool:
	var key := _state_key(action, sound)
	if _states.get(key) == "busy":
		return false
	_states[key] = "busy"
	_refresh()
	var result: Dictionary = await work.call()
	# Use on can be used again on another node, so it goes back to its label.
	if result.ok and not action in [ACTION_USE_ON, ACTION_USE_SET_ON]:
		_states[key] = "reused" if result.get("reused", false) else "done"
	else:
		_states.erase(key)
	if not result.ok:
		var id := retry_id if not retry_id.is_empty() else key
		report_failure(result, _run_from.bind(action, sound, work, what, retry_id, true, view), what, "import:" + id, view, retried)
	_refresh()
	return bool(result.ok)


## After a row action failed: shows why in `view` (the dock or tab it came
## from; never only in Output), on every Godot version. When it needs an
## account (NEEDS_ACCOUNT: a guest over a limit, or guest files refused while
## guest mode is off), the sign-up pop-up opens with `retry` waiting to run
## once signed in (plan §3.3), and the line has Sign in, which waits for it
## again if the pop-up was closed. Not after the one retry (`retried`), and
## not when signed in already: that would run it again at once.
## `what` is _run_from()'s; `id` de-duplicates the wait.
func report_failure(result: Dictionary, retry: Callable, what: Array, id: String, view: Control, retried := false) -> void:
	var code := String(result.get("error_code", ""))
	# "cancelled": the plugin is being turned off (api/client.gd close()).
	if code == "cancelled" or code == "busy":
		return
	var sound: Variant = result.get("sound")
	var title := String(sound.get("title", "")) if sound is Dictionary else ""
	var error := String(result.get("error", ""))
	var actions := []
	if code in NEEDS_ACCOUNT and is_instance_valid(_sign_in) and not _sign_in.is_signed_in() and not retried:
		var response: Variant = result.get("response")
		var heading := Words.sign_up_title(response.data if response is Client.Response else null)
		var pending := String(what[0]) if what.size() > 0 else ""
		var done := String(what[1]) if what.size() > 1 else ""
		var ask := func() -> void:
			if not is_instance_valid(_sign_in):
				return
			_sign_in.open_sign_up(heading)
			_sign_in.retry_after_sign_in(retry, pending, id, done)
		ask.call()
		actions = [["Sign in", ask]]
	elif not code in NEEDS_ACCOUNT:
		push_warning("soundza couldn't add \"%s\": %s" % [title, error])
	if error.is_empty():
		return
	var where := view if is_instance_valid(view) else _fallback_view()
	# Needing an account, the pop-up names the sound; the line says what to do.
	var message := error if not actions.is_empty() or title.is_empty() else "%s wasn't added. %s" % [title, error]
	if not actions.is_empty():
		# The pop-up has the offer; the line just says what happened, short
		# enough for two lines in a 250 px dock, beside its Sign in.
		var response: Variant = result.get("response")
		message = Words.short_account_line(response.data if response is Client.Response else null)
	if not message.ends_with(".") and not message.ends_with("?"):
		message += "."
	var line := Notify.line_in(where, message, actions, FAILURE_SECONDS)
	if not actions.is_empty():
		_quiet_footer_while(line, where)
	# Wrapped, not trimmed: what happened and what to do both have to show,
	# also in a 250 px dock.
	var label: Label = line.get_node_or_null("Message") if line != null else null
	if label != null:
		label.clip_text = false
		label.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.custom_minimum_size.x = 120.0 * (EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0)


static func _state_key(action: String, sound: Dictionary) -> String:
	return "%s:%s" % [action, String(sound.get("id", ""))]


func _refresh() -> void:
	_on_targets.frame = -1
	if is_instance_valid(_main_screen):
		_main_screen.row_actions.refresh()


## Updates the row buttons when the selection changes (Use on's label), and
## drops a property target whose node isn't the one selected any more.
func _on_selection_changed() -> void:
	if not _property_target.is_empty():
		var nodes := EditorInterface.get_selection().get_selected_nodes()
		if nodes.size() != 1 or nodes[0] != _property_target.node.get_ref():
			_property_target = {}
	_refresh()


# --- steps -------------------------------------------------------------------

## `GET /v1/sounds/{id}?for=godot`: mix, loop, license entry and variation ids.
## Returns {"ok", "sound": the result merged with the lookup, "response"}.
## A generated take (G6) isn't a catalog sound: it carries what the lookup
## would add, and its file links, under "generated" (see generate/takes.gd).
func _lookup(sound: Dictionary) -> Dictionary:
	var generated: Variant = sound.get("generated")
	if generated is Dictionary and generated.get("kind") != "catalog":
		return {"ok": true, "sound": sound, "response": null}
	var id := String(sound.get("id", ""))
	if id.is_empty():
		var response := Client.Response.new()
		response.error_code = "bad_response"
		response.error_message = "That result has no sound id."
		return {"ok": false, "response": response}
	var response := await _client.request_json(HTTPClient.METHOD_GET, "/sounds/" + id.uri_encode(), {"for": "godot"})
	if not response.ok or not response.data is Dictionary:
		return {"ok": false, "response": response}
	var merged := sound.merged(response.data, true)
	if generated is Dictionary:
		# A catalog original with G6's AI variations: keep the set's takes and links.
		merged["generated"] = generated
		merged["variations"] = sound.get("variations")
	return {"ok": true, "sound": merged, "response": response}


## Downloads `id`'s file (a sound or a variation) to `path`. Our headers go to
## the API only; the client fetches the signed link it redirects to with none.
func _download(detail: Dictionary, id: String, path: String, format: String) -> Client.Response:
	# A generated take (G6): its own link on soundza.com, fetched with no headers.
	var generated: Variant = detail.get("generated")
	var files: Variant = generated.get("files") if generated is Dictionary else null
	if files is Dictionary and files.get(id) is Dictionary:
		var file: Dictionary = files[id]
		var link: Variant = file.get("ogg_url") if format == "ogg" and file.get("ogg_url") is String else file.get("url")
		return await _client.download_to(String(link), path)
	var url := _settings.base_url() + "/sounds/%s/file" % id.uri_encode()
	# The lookup's link can carry a search_id, so the download counts for its search.
	var listed: Variant = detail.get("download_url")
	if id == String(detail.get("id", "")) and listed is String and _client.is_api_url(listed):
		url = listed
	url += ("&" if url.contains("?") else "?") + "for=godot"
	if format == "ogg":
		url += "&format=ogg"
	return await _client.download_to(url, path)


## Has Godot import `paths` (new files, maybe in new folders) and waits until
## it has: 1 when all are imported, -1 when Godot refused one, 0 on timeout.
## Outside the editor (the unit tests) there's nothing to import.
func _import_files(paths: PackedStringArray) -> int:
	if not Engine.is_editor_hint():
		return 1
	var efs := EditorInterface.get_resource_filesystem()
	var deadline := Time.get_ticks_msec() + IMPORT_TIMEOUT_MS
	while Time.get_ticks_msec() < deadline:
		var pending := false
		for path in paths:
			match Records.imported_state(path):
				-1:
					return -1
				0:
					pending = true
		if not pending:
			return 1
		# Turned off meanwhile: stop waiting (the caller reports "cancelled").
		if not is_inside_tree():
			return 0
		# A scan started while one runs is dropped, so only start one when
		# idle, and not again right after one: one scan imports a whole batch.
		if not efs.is_scanning() and Time.get_ticks_msec() - _last_scan_ms >= RESCAN_MS:
			_last_scan_ms = Time.get_ticks_msec()
			scans_started += 1
			efs.scan()
		await get_tree().create_timer(0.2).timeout
	return 0


## Adds the license lines and the record, in Records.home() (one fixed
## place, whatever the audio folder). Returns whether this is the project's
## first record: the caller says where files go once the import has
## worked (_announce_folder).
func _write_records(_root: String, detail: Dictionary, file: String, entries: PackedStringArray, takes: Array = []) -> bool:
	var home := Records.home()
	var license_path := home.path_join(String(_settings.project_setting("soundza/license_file")))
	var before := Records.read_record(home)
	var first: bool = not before.get("unreadable", false) and (before.get("sounds", []) as Array).is_empty()
	var err := Records.append_license(license_path, detail, entries)
	if err != OK:
		push_warning("soundza couldn't add \"%s\" to %s: %s." % [String(detail.get("title", "")), license_path, error_string(err)])
	err = Records.append_record(home, detail, file, takes)
	if err == ERR_FILE_CORRUPT:
		push_warning("soundza couldn't read %s (a merge conflict or an edit?), so \"%s\" isn't listed in it. Fix the file and add the sound again to list it." % [home.path_join(Records.RECORD_FILE), String(detail.get("title", ""))])
	elif err != OK:
		push_warning("soundza couldn't update %s: %s." % [home.path_join(Records.RECORD_FILE), error_string(err)])
	if Engine.is_editor_hint():
		EditorInterface.get_resource_filesystem().update_file(license_path)
	Records.reload_open_tabs()
	return first


## Removes files this import created (and only those: callers list paths
## that didn't exist before it).
static func _remove_created(paths: PackedStringArray) -> void:
	for path in paths:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)


## Waits until no other action is working on `sound_id`, then holds it, so
## Add, Add as a set and Use on on one sound never download it twice.
func _lock(sound_id: String) -> void:
	while _busy_sounds.has(sound_id) and is_inside_tree():
		await get_tree().process_frame
	_busy_sounds[sound_id] = true


func _unlock(sound_id: String) -> void:
	_busy_sounds.erase(sound_id)


## Records from before they lived at the project root (G3 and G7 kept them
## in the audio folder): merged into Records.home() once, then removed.
func merge_legacy_records() -> void:
	var roots := PackedStringArray(["res://audio"])
	var setting := String(_settings.project_setting("soundza/audio_folder")).strip_edges()
	if not setting.is_empty() and not Paths.audio_root(setting) in roots:
		roots.append(Paths.audio_root(setting))
	var license_name := String(_settings.project_setting("soundza/license_file"))
	for root in roots:
		var err := Records.merge_legacy(Records.home(), root, license_name)
		if err != OK:
			push_warning("soundza couldn't move its records from %s to the project root (%s). They're left where they are." % [root, error_string(err)])


func _audio_root() -> String:
	return Paths.audio_root(AudioFolder.folder(_settings.project_setting("soundza/audio_folder")))


## The plugin's own words for a failed request (ui/words.gd), never the
## server's; the details go to the Output panel in debug mode.
func _failure(response: Client.Response, sound: Dictionary) -> Dictionary:
	var message := Words.for_response(response, "import")
	return {"ok": false, "file": "", "sound": sound, "error": message, "error_code": response.error_code, "response": response}


func _error(sound: Dictionary, code: String, message: String) -> Dictionary:
	return {"ok": false, "file": "", "sound": sound, "error": message, "error_code": code, "response": null}


func _finish(result: Dictionary) -> Dictionary:
	if not result.has("error_code"):
		result["error_code"] = ""
	finished.emit(result)
	return result


## While a line with its own Sign in shows, the footer's guest offer (also a
## Sign in) hides, so there's one Sign in, not two stacked.
static func _quiet_footer_while(line: Node, view: Node) -> void:
	if line == null or not is_instance_valid(view):
		return
	var node: Node = view
	var bar: Node = null
	while node != null and bar == null:
		if node.has_method("footer"):
			var foot: Variant = node.footer()
			if foot is Node:
				bar = foot if foot.has_method("set_quiet") else _find_quiet(foot)
		node = node.get_parent()
	if bar == null:
		return
	bar.set_quiet(true)
	line.tree_exiting.connect(func() -> void:
		if is_instance_valid(bar):
			bar.set_quiet(false), CONNECT_ONE_SHOT)


static func _find_quiet(root: Node) -> Node:
	for child in root.get_children():
		if child.has_method("set_quiet"):
			return child
		var found := _find_quiet(child)
		if found != null:
			return found
	return null
