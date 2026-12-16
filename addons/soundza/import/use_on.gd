@tool
extends RefCounted
## "Use on": puts an imported sound on one or more nodes as one undo step:
## an audio player's stream, or any AudioStream property (an exported
## `hit_sound` on a script) that the Inspector button or a right-click asked for.

const Paths := preload("paths.gd")

## Node classes Use on works with.
const PLAYER_CLASSES: Array[String] = ["AudioStreamPlayer", "AudioStreamPlayer2D", "AudioStreamPlayer3D"]


static func is_player(node: Object) -> bool:
	if not node is Node:
		return false
	for player_class in PLAYER_CLASSES:
		if node.is_class(player_class):
			return true
	return false


## What Use on sets on a player: {"stream", and "volume_db" and "bus" when
## they apply}. volume_db is the API's mix.gain_db (whole dB for Godot) when
## `use_mix` is on. bus is SFX, UI, Music or Ambience, only when `use_buses`
## is on and the project has that bus (Project › Tools › Add soundza audio buses adds them).
static func properties(sound: Dictionary, stream: AudioStream, use_mix: bool, use_buses: bool) -> Dictionary:
	var out := {"stream": stream}
	var mix: Variant = sound.get("mix")
	var gain: Variant = mix.get("gain_db") if mix is Dictionary else null
	if use_mix and (gain is int or gain is float):
		out["volume_db"] = float(gain)
	var bus := Paths.bus_for(sound)
	if use_buses and AudioServer.get_bus_index(bus) != -1:
		out["bus"] = bus
	return out


## What Use on sets on `node` for `property`: a player's stream comes with
## volume_db and bus (properties()); any other property gets the stream only.
static func properties_for(node: Node, property: String, sound: Dictionary, stream: AudioStream, use_mix: bool, use_buses: bool) -> Dictionary:
	if property == "stream" and is_player(node):
		return properties(sound, stream, use_mix, use_buses)
	return {property: stream}


## Whether `property` on `object` holds an AudioStream (a player's stream, an
## `@export var hit_sound: AudioStream`, or any AudioStream subclass).
static func is_stream_property(object: Object, property: String) -> bool:
	if object == null:
		return false
	for info: Dictionary in object.get_property_list():
		if info.name == property:
			return is_stream_hint(int(info.type), int(info.hint), String(info.hint_string))
	return false


## Whether a property of this type and hint holds an AudioStream.
static func is_stream_hint(type: int, hint: int, hint_string: String) -> bool:
	if type != TYPE_OBJECT or hint != PROPERTY_HINT_RESOURCE_TYPE:
		return false
	for class_name_ in hint_string.split(","):
		var name := class_name_.strip_edges()
		if name == "AudioStream" or (ClassDB.class_exists(name) and ClassDB.is_parent_class(name, "AudioStream")):
			return true
	return false


## The undo history's name for Use on: "Soundza: use Footsteps Grass Walk on
## JumpSound", "… on hit_sound" for a property that isn't a player's stream,
## "… on 3 nodes" for several.
static func action_name(title: String, targets: Array) -> String:
	return "soundza: use %s on %s" % [title, target_name(targets)]


## "JumpSound", "hit_sound" or "3 nodes".
static func target_name(targets: Array) -> String:
	if targets.size() != 1:
		return "%d nodes" % targets.size()
	var node: Node = targets[0].node
	var property := String(targets[0].property)
	return String(node.name) if property == "stream" and is_player(node) else property


## Sets `props` on `node` as one undoable action named `action_name`.
static func apply(undo_redo: EditorUndoRedoManager, node: Node, props: Dictionary, action_name: String) -> void:
	apply_many(undo_redo, [[node, props]], action_name)


## Sets each [node, props] in `changes` as one undoable action: one Ctrl+Z
## puts every node back. Returns what changed, for revert(): [[WeakRef to
## the node, {property: [new value, old value]}, the node's name], ...].
static func apply_many(undo_redo: EditorUndoRedoManager, changes: Array, action_name: String) -> Array:
	var applied := []
	undo_redo.create_action(action_name, UndoRedo.MERGE_DISABLE, changes[0][0])
	for change: Array in changes:
		var node: Node = change[0]
		var props: Dictionary = change[1]
		var values := {}
		for key: String in props:
			var old: Variant = node.get(key)
			values[key] = [props[key], old]
			undo_redo.add_do_property(node, key, props[key])
			undo_redo.add_undo_property(node, key, old)
		applied.append([weakref(node), values, String(node.name)])
	undo_redo.commit_action()
	return applied


## The toast's Undo: puts back what apply_many() changed, as a new undoable
## action named `action_name`. Godot's EditorUndoRedoManager has no public
## undo, and undoing its UndoRedo directly would leave the editor's own
## history out of step.
## Every node must be in the open scene and hold either the sound this Use
## on set (put back) or the one before it (already undone, skipped). If any
## doesn't, nothing changes. volume_db and bus go back only where they're
## still what it set (volume within 0.01 dB).
## Returns what to tell the person, or "" when it's done with nothing to
## say: "Switch to level.tscn to undo", "Couldn't undo: JumpSound isn't
## open", "Couldn't undo: JumpSound has changed since", "Already undone",
## "Undone (kept your volume and bus changes)".
static func revert(undo_redo: EditorUndoRedoManager, applied: Array, action_name: String) -> String:
	var live := []
	var kept := false
	for item: Array in applied:
		var node: Variant = (item[0] as WeakRef).get_ref()
		var values: Dictionary = item[1]
		var label := String(item[2]) if item.size() > 2 else "the node"
		if not node is Node:
			return "Couldn't undo: %s isn't open" % label
		if not (node as Node).is_inside_tree():
			var scene := _scene_file(node)
			if not scene.is_empty() and scene in EditorInterface.get_open_scenes():
				return "Switch to %s to undo" % scene.get_file()
			return "Couldn't undo: %s isn't open" % label
		var restore := {}
		var already := false
		for key: String in values:
			var now: Variant = node.get(key)
			var set_to: Variant = values[key][0]
			if set_to is AudioStream:
				if now == set_to:
					restore[key] = values[key]
				elif now == values[key][1]:
					already = true
				else:
					return "Couldn't undo: %s has changed since" % (node as Node).name
		if already:
			continue
		for key: String in values:
			if values[key][0] is AudioStream:
				continue
			if _same(node.get(key), values[key][0]):
				restore[key] = values[key]
			else:
				kept = true
		live.append([node, restore])
	if live.is_empty():
		return "Already undone"
	undo_redo.create_action(action_name, UndoRedo.MERGE_DISABLE, live[0][0])
	for item: Array in live:
		var node: Node = item[0]
		var values: Dictionary = item[1]
		for key: String in values:
			undo_redo.add_do_property(node, key, values[key][1])
			undo_redo.add_undo_property(node, key, values[key][0])
	undo_redo.commit_action()
	return "Undone (kept your volume and bus changes)" if kept else ""


## The scene file `node` belongs to: its topmost ancestor's, even while that
## scene's tab isn't the current one (its nodes are then out of the tree).
static func _scene_file(node: Node) -> String:
	var top := node
	while top.get_parent() != null:
		top = top.get_parent()
	return top.scene_file_path


## Whether a volume or bus still holds what Use on set.
static func _same(now: Variant, set_to: Variant) -> bool:
	if (now is float or now is int) and (set_to is float or set_to is int):
		return absf(float(now) - float(set_to)) <= 0.01
	return now == set_to
