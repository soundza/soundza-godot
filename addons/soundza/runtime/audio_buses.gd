@tool
extends Node
## The "Add audio buses" action. Never runs by itself: people start it from
## Project › Tools.
##
## It adds the SFX, UI, Music and Ambience buses the project is missing (each
## sending to Master) and a limiter on Master if Master has none, then saves
## the project's bus layout. Buses the project already has, and their effects,
## are left alone, so a second run changes nothing.
##
## Entry point: AudioBuses.add_buses(), with the editor's undo manager to make
## it one undoable step.

const Notify := preload("../editor/notify.gd")

const BUSES: PackedStringArray = ["SFX", "UI", "Music", "Ambience"]
const MENU_ITEM := "Add soundza audio buses"
const ACTION_NAME := "Add audio buses"
## Where Godot keeps the bus layout path, and its default.
const LAYOUT_SETTING := "audio/buses/default_bus_layout"
const DEFAULT_LAYOUT := "res://default_bus_layout.tres"

## The editor's undo manager, from the plugin. Godot 4.3 has no other way to
## reach it (EditorInterface.get_editor_undo_redo() came in 4.4), so it's
## kept here.
static var _undo_redo: EditorUndoRedoManager

## The error from the last add_buses() save, OK when it saved (or had nothing
## to save).
static var last_save_error: Error = OK

var _plugin: EditorPlugin


## With a plugin, adds the Project › Tools entry while this node is in the tree.
func _init(plugin: EditorPlugin = null) -> void:
	name = "SoundzaAudioBuses"
	_plugin = plugin


func _enter_tree() -> void:
	if _plugin != null:
		_undo_redo = _plugin.get_undo_redo()
		_plugin.add_tool_menu_item(MENU_ITEM, run_from_editor)


func _exit_tree() -> void:
	if _plugin != null:
		_plugin.remove_tool_menu_item(MENU_ITEM)
		_undo_redo = null


## Adds what's missing as one undoable step and says what happened in a
## toast, like imports do (editor/notify.gd). Godot 4.3 has no toasts and
## Project › Tools has no view of ours, so there it's one line in Output.
static func run_from_editor() -> void:
	var added := add_buses(_undo_redo)
	var editor := Engine.get_singleton("EditorInterface") if Engine.has_singleton("EditorInterface") else null
	if last_save_error != OK:
		push_error("soundza: couldn't save the bus layout to %s (%s), so no buses were added." % [layout_path(), error_string(last_save_error)])
		return
	# A new layout file shows up in the FileSystem dock straight away.
	if not added.is_empty() and editor != null and editor.get_resource_filesystem() != null:
		editor.get_resource_filesystem().update_file(layout_path())
	# The toast leaves out the file path, which doesn't fit at default width.
	if Notify.confirm(describe(added, false), [], null).is_empty():
		print("soundza: " + describe(added))


## The buses from BUSES the project doesn't have yet, in that order.
static func missing_buses() -> PackedStringArray:
	var missing := PackedStringArray()
	for bus in BUSES:
		if AudioServer.get_bus_index(bus) == -1:
			missing.append(bus)
	return missing


## True when Master has no limiter (Hard Limiter or the older Limiter).
static func master_needs_limiter() -> bool:
	for i in AudioServer.get_bus_effect_count(0):
		var effect := AudioServer.get_bus_effect(0, i)
		if effect is AudioEffectHardLimiter or effect is AudioEffectLimiter:
			return false
	return true


## True when running add_buses() would change nothing.
static func is_set_up() -> bool:
	return missing_buses().is_empty() and not master_needs_limiter()


## The file the project loads its buses from.
static func layout_path() -> String:
	var path := String(ProjectSettings.get_setting(LAYOUT_SETTING, DEFAULT_LAYOUT))
	if path.begins_with("uid://"):
		var id := ResourceUID.text_to_id(path)
		path = ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else ""
	return path if not path.is_empty() else DEFAULT_LAYOUT


## Adds the missing buses and the Master limiter, and saves the layout to
## layout_path(). Returns the buses it added, plus "Limiter" when it added the
## limiter; empty means nothing was missing and nothing was saved.
##
## Pass the editor's EditorUndoRedoManager to make it one undoable step;
## without one the change is applied and saved straight away. If the save
## fails, the live buses are put back, last_save_error is set and nothing is
## returned.
static func add_buses(undo_redo: EditorUndoRedoManager = null) -> PackedStringArray:
	last_save_error = OK
	var added := missing_buses()
	var add_limiter := master_needs_limiter()
	if added.is_empty() and not add_limiter:
		return added

	var before := AudioServer.generate_bus_layout()
	for bus in added:
		AudioServer.add_bus()
		var index := AudioServer.bus_count - 1
		AudioServer.set_bus_name(index, bus)
		AudioServer.set_bus_send(index, "Master")
	if add_limiter:
		AudioServer.add_bus_effect(0, AudioEffectHardLimiter.new())
		added.append("Limiter")
	var after := AudioServer.generate_bus_layout()
	var path := layout_path()

	# Save once before the undo step, so a failed save (a missing folder, a
	# read-only file) changes nothing instead of leaving buses that are gone
	# on the next restart.
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	last_save_error = ResourceSaver.save(after, path)
	if last_save_error != OK:
		AudioServer.set_bus_layout(before)
		AudioServer.emit_signal("bus_layout_changed")
		return PackedStringArray()
	if undo_redo == null:
		return added

	# The editor's Audio dock saves the same way: a fresh layout from the
	# AudioServer, written to the project's layout file. Undo puts the old
	# layout back and saves that. set_bus_layout() doesn't tell the Audio dock,
	# whose strips then read buses that are gone, so bus_layout_changed is sent
	# by hand. The targets are engine singletons, not this node, so undo still
	# works after the plugin is turned off. Steps run in the order added.
	undo_redo.create_action(ACTION_NAME)
	undo_redo.add_do_method(AudioServer, "set_bus_layout", after)
	undo_redo.add_do_method(AudioServer, "emit_signal", "bus_layout_changed")
	undo_redo.add_do_method(ResourceSaver, "save", after, path)
	undo_redo.add_undo_method(AudioServer, "set_bus_layout", before)
	undo_redo.add_undo_method(AudioServer, "emit_signal", "bus_layout_changed")
	undo_redo.add_undo_method(ResourceSaver, "save", before, path)
	undo_redo.commit_action()
	return added


## A sentence for what add_buses() returned, naming the saved file unless
## with_path is false.
static func describe(added: PackedStringArray, with_path := true) -> String:
	var buses := PackedStringArray()
	for name in added:
		if name != "Limiter":
			buses.append(name)
	var limiter := added.has("Limiter")
	if buses.is_empty() and not limiter:
		return "Your project already has the SFX, UI, Music and Ambience buses and a limiter on Master."
	var parts := PackedStringArray()
	if not buses.is_empty():
		parts.append(("the %s bus" if buses.size() == 1 else "the %s buses") % _join(buses))
	if limiter:
		parts.append("a limiter on Master")
	if not with_path:
		return "Added %s." % " and ".join(parts)
	# A comma keeps "X and Y and saved" from running together.
	var joiner := ", and saved" if parts.size() > 1 else " and saved"
	return "Added %s%s the bus layout to %s." % [" and ".join(parts), joiner, layout_path()]


## "A", "A and B", "A, B and C".
static func _join(names: PackedStringArray) -> String:
	if names.size() <= 1:
		return "".join(names)
	return ", ".join(names.slice(0, names.size() - 1)) + " and " + names[names.size() - 1]
