@tool
extends RefCounted
## Which folder imports go in (docs/godot-plugin-ux.md, Importing). Chosen
## from the project alone, so everyone on a team gets the same answer, with
## no question and nothing stored per person:
## 1. Project Settings › Soundza › Audio folder, when it's set (empty, the
##    default, means automatic);
## 2. else res://audio/ when it exists (Soundza's own, or the project's);
## 3. else the project's own audio folder (res://sounds/,
##    res://assets/audio/, …) when there's exactly one that already holds
##    audio files (so a res://sfx/ of visual effects doesn't count);
## 4. else res://audio/.
## Sounds go in sfx/, ui/, music/ and ambience/ under it. The first import
## in a project says where it went (importer.gd). Existing files never move.

const DEFAULT := "res://audio/"
## Folder names that say "sounds live here", lowercased.
const AUDIO_NAMES := ["audio", "sounds", "sound", "sfx"]
## Top-level folders that often hold the assets, lowercased.
const ASSET_PARENTS := ["assets", "asset", "resources", "res", "content", "data", "game"]
## Audio file extensions that make a folder an audio folder.
const AUDIO_EXTENSIONS := ["wav", "ogg", "mp3"]
## How deep, and how many entries, holds_audio() looks before giving up.
const SCAN_DEPTH := 3
const SCAN_ENTRIES := 500


## The audio folder for the Project Settings value `setting`, under `root`
## ("res://" in the plugin; the tests pass a scratch folder). Ends with "/".
static func folder(setting: Variant, root := "res://") -> String:
	var value := String(setting if setting != null else "").strip_edges()
	if not value.is_empty():
		return value.trim_suffix("/") + "/"
	var ours := root.path_join("audio")
	if DirAccess.dir_exists_absolute(ours):
		return ours + "/"
	var own := Array(find_all(root)).filter(holds_audio)
	if own.size() == 1:
		return String(own[0]) + "/"
	return ours + "/"


## Whether `path` has an audio file in it, looking SCAN_DEPTH folders deep
## and at SCAN_ENTRIES entries at most.
static func holds_audio(path: String) -> bool:
	var left := [SCAN_ENTRIES]
	return _holds_audio(path, SCAN_DEPTH, left)


static func _holds_audio(path: String, depth: int, left: Array) -> bool:
	var dir := DirAccess.open(path)
	if dir == null:
		return false
	for name in dir.get_files():
		left[0] -= 1
		if name.get_extension().to_lower() in AUDIO_EXTENSIONS:
			return true
		if left[0] <= 0:
			return false
	if depth <= 1:
		return false
	for name in dir.get_directories():
		if name.begins_with("."):
			continue
		left[0] -= 1
		if left[0] <= 0:
			return false
		if _holds_audio(path.path_join(name), depth - 1, left):
			return true
	return false


## Every folder under `root` that looks like the project's audio folder:
## <root>/<audio name>, then <root>/<assets>/<audio name>. Names keep their
## case ("res://Assets/Sounds"). res://audio counts like any other.
static func find_all(root: String) -> PackedStringArray:
	var out := PackedStringArray()
	var top := _dirs(root)
	for name in top:
		if name.to_lower() in AUDIO_NAMES:
			out.append(root.path_join(name))
	for parent in top:
		if not parent.to_lower() in ASSET_PARENTS:
			continue
		for name in _dirs(root.path_join(parent)):
			if name.to_lower() in AUDIO_NAMES:
				out.append(root.path_join(parent).path_join(name))
	return out


## Subfolders of `path`, sorted, without hidden ones and addons/.
static func _dirs(path: String) -> PackedStringArray:
	var out := PackedStringArray()
	var dir := DirAccess.open(path)
	if dir == null:
		return out
	for name in dir.get_directories():
		if not name.begins_with(".") and name != "addons":
			out.append(name)
	out.sort()
	return out
