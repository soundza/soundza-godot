@tool
extends RefCounted
## "Add to <node>": with a node selected that isn't an audio player, puts a new
## player under it with the sound on it, as one undo step (decided 11 Dec, see
## docs/godot-plugin-ux.md, Working alongside the person).
##
## The player matches the node: AudioStreamPlayer2D under a Node2D,
## AudioStreamPlayer3D under a Node3D, AudioStreamPlayer under anything else
## (a Control, a plain Node). It's named after the sound ("Coin Pickup" ->
## "CoinPickupSound") and gets what Use on sets (stream, volume_db, bus).

const UseOn := preload("../import/use_on.gd")


## The node "Add to" would put a player under: the one selected node, when
## it's in the edited scene and isn't an audio player itself. Else null.
static func target() -> Node:
	if not Engine.is_editor_hint():
		return null
	var nodes := EditorInterface.get_selection().get_selected_nodes()
	if nodes.size() != 1:
		return null
	var node: Node = nodes[0]
	return node if accepts(node) else null


## Whether a player can go under `node`.
static func accepts(node: Node) -> bool:
	if not is_instance_valid(node) or UseOn.is_player(node):
		return false
	var root := EditorInterface.get_edited_scene_root() if Engine.is_editor_hint() else null
	return root != null and (node == root or root.is_ancestor_of(node))


## The player class for a child of `node`.
static func player_class_for(node: Node) -> String:
	if node is Node2D:
		return "AudioStreamPlayer2D"
	if node is Node3D:
		return "AudioStreamPlayer3D"
	return "AudioStreamPlayer"


## "Coin Pickup" -> "CoinPickupSound", made unique among `parent`'s children.
static func player_name(title: String, parent: Node = null) -> String:
	var words := RegEx.create_from_string("[A-Za-z0-9]+")
	var base := ""
	for found in words.search_all(title):
		var w := found.get_string()
		base += w.left(1).to_upper() + w.substr(1)
	base = base.left(48)
	if not base.ends_with("Sound"):
		base += "Sound"
	if parent == null:
		return base
	var name := base
	var n := 2
	while parent.has_node(NodePath(name)):
		name = "%s%d" % [base, n]
		n += 1
	return name


## Makes the player (not yet in the tree) with `props` set on it.
static func make_player(parent: Node, title: String, props: Dictionary) -> Node:
	var player: Node = ClassDB.instantiate(player_class_for(parent))
	player.name = player_name(title, parent)
	for key: String in props:
		player.set(key, props[key])
	return player


## Adds `player` under `parent`, owned by the edited scene, as one undoable
## action named `action_name`. Undo takes it out again.
static func add(undo_redo: EditorUndoRedoManager, parent: Node, player: Node, action_name: String) -> void:
	var owner := EditorInterface.get_edited_scene_root()
	undo_redo.create_action(action_name, UndoRedo.MERGE_DISABLE, parent)
	undo_redo.add_do_method(parent, "add_child", player, true)
	undo_redo.add_do_method(player, "set_owner", owner)
	undo_redo.add_do_reference(player)
	undo_redo.add_undo_method(parent, "remove_child", player)
	undo_redo.commit_action()
