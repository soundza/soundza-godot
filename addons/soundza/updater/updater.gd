@tool
extends RefCounted
## Installs the update the config offers (`update`: version, url, sha256).
##
## 1. Downloads the zip through the API client. The link is a GitHub release,
##    not the API, so the client sends it no headers (no key, no install id).
## 2. Checks the zip's sha256 against the one from the config.
## 3. Checks every entry in the zip: each must be under addons/soundza/, with
##    no "..", no absolute path and no drive letter. One bad entry refuses the
##    whole update, before anything is written.
## 4. Checks the zip's plugin.cfg is the version the config promised.
## 5. Unzips into a temp folder, then swaps that folder in for
##    res://addons/soundza/ with two renames, putting the old one back if the
##    second rename fails.
##
## Any failure leaves the installed plugin exactly as it was. If putting the
## old folder back fails too, the old copy is kept in the temp folder and the
## message says where. A plugin folder that is a link (a developer's checkout)
## is never updated: links are never followed or emptied.
## The editor side
## (confirming, turning the plugin off and on, suggesting a restart) is in
## update_ui.gd.

signal finished(result: Result)

const Client := preload("../api/client.gd")
const Config := preload("../config.gd")

## Every entry in an update zip must start with this.
const ADDON_PREFIX := "addons/soundza/"
## A release is a few hundred KB. These only stop a broken or hostile zip from
## filling the disk.
const MAX_FILES := 2000
const MAX_UNZIPPED_BYTES := 50 * 1024 * 1024


class Result extends RefCounted:
	var ok := false
	## "" when ok. Otherwise "busy", "no_update", "not_newer", "linked",
	## "wrong_folder", "download_failed",
	## "bad_sha256", "not_a_zip", "unsafe_zip", "wrong_version", "too_big" or
	## "write_failed".
	var error_code := ""
	var message := ""
	var version := ""
	## True when any .gd file was added, removed or changed: the editor keeps
	## the old scripts loaded until it restarts.
	var scripts_changed := false


var busy := false

var _client: Client
var _installed: String
var _addon_dir: String
var _work_dir: String


## `addon_dir` is the installed plugin's folder; `work_dir` is a scratch folder
## on the same drive, so the swap is a rename. The defaults are the real ones;
## the tests pass their own.
func _init(client: Client, installed_version: String, addon_dir := "res://addons/soundza", work_dir := "res://.godot/soundza_update") -> void:
	_client = client
	_installed = installed_version
	_addon_dir = ProjectSettings.globalize_path(addon_dir).trim_suffix("/")
	_work_dir = ProjectSettings.globalize_path(work_dir).trim_suffix("/")


## Downloads, checks and installs `update` ({"version", "url", "sha256"}).
func install(update: Dictionary) -> Result:
	if busy:
		return _fail("busy", "An update is already running.")
	busy = true
	var result := await _install(update)
	_clean_work_dir()
	busy = false
	finished.emit(result)
	return result


func _install(update: Dictionary) -> Result:
	var version := Config.str_or_empty(update.get("version"))
	var url := Config.str_or_empty(update.get("url"))
	var sha256 := Config.str_or_empty(update.get("sha256")).to_lower()
	if version.is_empty() or url.is_empty() or not _is_sha256(sha256):
		return _fail("no_update", "There's no update to install right now.")
	if Config.compare_versions(version, _installed) <= 0:
		return _fail("not_newer", "You already have version %s." % _installed)
	if _is_link(_addon_dir):
		return _fail("linked", "This plugin's folder is a link to another folder, so it isn't updated here. Update the folder it links to instead.")
	if _stranded_old():
		return _fail("write_failed", "An earlier update didn't finish. The old plugin is in %s: move it back to %s." % [_work_dir.path_join("old"), _addon_dir])

	_clean_work_dir()
	var err := DirAccess.make_dir_recursive_absolute(_work_dir)
	if err != OK:
		return _fail("write_failed", "Couldn't create %s (error %d)." % [_work_dir, err])

	var zip_path := _work_dir.path_join("update.zip")
	var download := await _client.download_to(url, zip_path)
	if not download.ok:
		if download.error_code == "write_failed":
			return _fail("write_failed", download.error_message)
		if download.status == 0:
			return _fail("download_failed", "Couldn't download the update. Check your connection and try again.")
		# The status is for Output; the person gets plain words.
		push_warning("soundza: the update download failed (HTTP %d) from %s" % [download.status, url])
		return _fail("download_failed", "Couldn't download the update. Try again in a bit.")
	if FileAccess.get_sha256(zip_path) != sha256:
		return _fail("bad_sha256", "The downloaded file doesn't match the update's checksum, so it wasn't installed.")

	var staged := _work_dir.path_join("new")
	var unpacked := _unpack(zip_path, staged, version)
	if not unpacked.ok:
		return unpacked

	unpacked.scripts_changed = _scripts_differ(_addon_dir, staged)
	_keep_uids(_addon_dir, staged)
	var swapped := _swap(staged)
	if not swapped.ok:
		return swapped
	unpacked.version = version
	return unpacked


## Checks every entry, then writes the files under addons/soundza/ to `staged`.
func _unpack(zip_path: String, staged: String, version: String) -> Result:
	var reader := ZIPReader.new()
	if reader.open(zip_path) != OK:
		return _fail("not_a_zip", "The update isn't a zip file.")

	var entries := reader.get_files()
	if entries.size() > MAX_FILES:
		reader.close()
		return _fail("too_big", "The update has more than %d files." % MAX_FILES)
	var files := {}
	for entry in entries:
		if entry.ends_with("/") and ADDON_PREFIX.begins_with(entry):
			continue  # The "addons/" and "addons/soundza/" folder entries.
		var relative := safe_entry(entry)
		if relative.is_empty():
			reader.close()
			return _fail("unsafe_zip", "The update has a file outside addons/soundza/ (%s), so it wasn't installed." % entry)
		if not relative.ends_with("/"):
			files[relative] = entry

	if not files.has("plugin.cfg"):
		reader.close()
		return _fail("wrong_version", "The update has no plugin.cfg.")
	var cfg := ConfigFile.new()
	cfg.parse(reader.read_file(files["plugin.cfg"]).get_string_from_utf8())
	var zip_version := str(cfg.get_value("plugin", "version", ""))
	if zip_version != version:
		reader.close()
		return _fail("wrong_version", "The update says it's version %s, not %s." % [zip_version, version])

	var total := 0
	for relative: String in files:
		var bytes := reader.read_file(files[relative])
		total += bytes.size()
		if total > MAX_UNZIPPED_BYTES:
			reader.close()
			return _fail("too_big", "The update unzips to more than %d MB." % (MAX_UNZIPPED_BYTES / 1024 / 1024))
		var path := staged.path_join(relative)
		DirAccess.make_dir_recursive_absolute(path.get_base_dir())
		var file := FileAccess.open(path, FileAccess.WRITE)
		if file == null:
			reader.close()
			return _fail("write_failed", "Couldn't write %s (error %d)." % [path, FileAccess.get_open_error()])
		file.store_buffer(bytes)
		file.close()
	reader.close()

	var result := Result.new()
	result.ok = true
	return result


## Moves the installed folder aside and the staged one into its place.
func _swap(staged: String) -> Result:
	var old := _work_dir.path_join("old")
	var had_old := DirAccess.dir_exists_absolute(_addon_dir)
	if had_old:
		var err := DirAccess.rename_absolute(_addon_dir, old)
		if err != OK:
			return _fail("write_failed", "Couldn't move the old plugin aside (error %d). Nothing was changed." % err)
	var moved := DirAccess.rename_absolute(staged, _addon_dir)
	if moved != OK:
		if had_old and DirAccess.rename_absolute(old, _addon_dir) != OK:
			return _fail("write_failed", "Couldn't move the new plugin into place (error %d), or the old one back. The old plugin is in %s: move it back to %s." % [moved, old, _addon_dir])
		return _fail("write_failed", "Couldn't move the new plugin into place (error %d). Nothing was changed." % moved)
	var result := Result.new()
	result.ok = true
	return result


## The entry's path relative to addons/soundza/, or "" when it would land
## anywhere else. Backslashes count as separators, so a Windows-style
## "addons\soundza\..\..\x" is caught too.
static func safe_entry(entry: String) -> String:
	var path := entry.replace("\\", "/")
	if not path.begins_with(ADDON_PREFIX) or path.contains(":"):
		return ""
	var relative := path.substr(ADDON_PREFIX.length())
	if relative.is_empty():
		return ""
	var parts := relative.trim_suffix("/").split("/")
	for part in parts:
		if part.is_empty() or part == "." or part == "..":
			return ""
	return relative


## Empties the temp folder, unless it holds the only copy of the old plugin
## (a swap whose rollback failed, or one cut off between its two renames).
func _clean_work_dir() -> void:
	if not _stranded_old():
		_remove_tree(_work_dir)


## The old plugin is in the temp folder and nothing is installed in its place.
func _stranded_old() -> bool:
	return DirAccess.dir_exists_absolute(_work_dir.path_join("old")) and not DirAccess.dir_exists_absolute(_addon_dir)


static func _is_link(path: String) -> bool:
	var parent := DirAccess.open(path.get_base_dir())
	return parent != null and parent.is_link(path.get_file())


static func _is_sha256(value: String) -> bool:
	return value.length() == 64 and value.is_valid_hex_number()


## Whether the .gd files differ between two plugin folders.
static func _scripts_differ(a: String, b: String) -> bool:
	return _script_hashes(a) != _script_hashes(b)


static func _script_hashes(dir: String) -> Dictionary:
	var out := {}
	for relative in _list_files(dir):
		if relative.get_extension() == "gd":
			out[relative] = FileAccess.get_sha256(dir.path_join(relative))
	return out


## Godot 4.4+ writes a .uid file next to each script. Keeping the old ones
## (when the zip has none) keeps the scripts' ids stable across the update.
static func _keep_uids(old_dir: String, new_dir: String) -> void:
	for relative in _list_files(old_dir):
		if relative.get_extension() != "uid":
			continue
		var target := new_dir.path_join(relative)
		if FileAccess.file_exists(target.get_basename()) and not FileAccess.file_exists(target):
			DirAccess.copy_absolute(old_dir.path_join(relative), target)


## Every file under `dir`, hidden ones included, as paths relative to it.
static func _list_files(dir: String, prefix := "") -> PackedStringArray:
	var out := PackedStringArray()
	var access := DirAccess.open(dir.path_join(prefix))
	if access == null:
		return out
	access.include_hidden = true
	for file in access.get_files():
		out.append(prefix.path_join(file))
	for sub in access.get_directories():
		if not access.is_link(sub):  # Never follow a link out of the folder.
			out.append_array(_list_files(dir, prefix.path_join(sub)))
	return out


static func _remove_tree(dir: String) -> void:
	var access := DirAccess.open(dir)
	if access == null:
		return
	access.include_hidden = true
	for file in access.get_files():
		DirAccess.remove_absolute(dir.path_join(file))
	for sub in access.get_directories():
		if access.is_link(sub):
			access.remove(sub)  # Removes the link itself, not what it points to.
		else:
			_remove_tree(dir.path_join(sub))
	DirAccess.remove_absolute(dir)


static func _fail(code: String, message: String) -> Result:
	var result := Result.new()
	result.error_code = code
	result.message = message
	return result
