extends SceneTree
## Updater tests (G8). Needs the mock API (tests/mock_api.py, which serves the
## zips from tests/mock_updates.py); tests/updater/check.sh runs this with:
## godot --headless --path <copy> -s res://tests/updater/run.gd
##
## Each case installs over a fake "installed" plugin in user://, never the
## real addons/soundza/. Exits 1 if any check failed.

const Run := preload("res://tests/run.gd")
const Settings := preload("res://addons/soundza/settings.gd")
const Client := preload("res://addons/soundza/api/client.gd")
const Updater := preload("res://addons/soundza/updater/updater.gd")

const TEST_DIR := "user://soundza_update_tests"
const DEAD_URL := "http://127.0.0.1:9/v1"

var _mock: String
## The API base the client uses. Update links go to `localhost` instead of
## 127.0.0.1: another host, like a GitHub release link.
var _api: String
var _zips: String
var _manifest := {}
var _client: Client
var _failed := 0
var _passed := 0


func _initialize() -> void:
	_mock = OS.get_environment("SOUNDZA_MOCK_URL")
	if _mock.is_empty():
		_mock = "http://127.0.0.1:8787"
	_api = _mock + "/current/v1"
	_zips = _api.replace("127.0.0.1", "localhost") + "/updates/"
	_run.call_deferred()


func _run() -> void:
	var store := Run.FakeStore.new()
	store.set_setting(Settings.BASE_URL, _api)
	var settings := Settings.new(store)
	# With a key set, any header reaching the zip host would make the mock
	# answer 400, so every passing download also proves none was sent.
	settings.set_api_key("sk_secret")
	_client = Client.new(settings, "1.0.0")
	root.add_child(_client)

	var manifest := await _client.request_json(HTTPClient.METHOD_GET, "/updates/manifest.json")
	if not manifest.ok:
		print("FAIL: couldn't load the mock's update manifest (%s)" % manifest.error_code)
		quit(1)
		return
	_manifest = manifest.data

	_test_safe_entry()
	await _test_good_update()
	await _test_scripts_unchanged()
	await _test_bad_sha()
	await _test_zip_slip()
	await _test_interrupted_download()
	await _test_other_failures()
	await _test_busy()
	await _test_links()
	await _test_stranded_old()

	Updater._remove_tree(ProjectSettings.globalize_path(TEST_DIR))
	_client.queue_free()
	print("\n%d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func _test_safe_entry() -> void:
	_section("which zip entries are allowed")
	for case: Array in [
		["addons/soundza/plugin.cfg", "plugin.cfg"],
		["addons/soundza/ui/main_screen.gd", "ui/main_screen.gd"],
		["addons/soundza/ui/", "ui/"],
		["addons/soundza/", ""],
		["addons/soundza/../../evil.gd", ""],
		["addons/soundza/ui/../../../evil.gd", ""],
		["addons/soundza/./plugin.cfg", ""],
		["addons/soundza//plugin.cfg", ""],
		["addons\\soundza\\..\\..\\evil.gd", ""],
		["addons\\soundza\\plugin.cfg", "plugin.cfg"],
		["/tmp/evil.gd", ""],
		["/addons/soundza/plugin.cfg", ""],
		["C:/addons/soundza/plugin.cfg", ""],
		["addons/soundza/C:evil.gd", ""],
		["addons/other/evil.gd", ""],
		["addons/soundza_evil/evil.gd", ""],
		["addons/soundza", ""],
		["evil.gd", ""],
		["", ""],
	]:
		_check(Updater.safe_entry(case[0]) == case[1], "%s -> %s (got %s)" % [case[0], "refused" if case[1] == "" else case[1], Updater.safe_entry(case[0])])


func _test_good_update() -> void:
	_section("a good update")
	var updater := _fresh_install()
	var result := await updater.install(_update("good"))
	_check(result.ok, "installs (%s %s)" % [result.error_code, result.message])
	_check(result.version == "1.0.1", "reports the new version")
	_check(result.scripts_changed, "reports that scripts changed")
	_check(_read("plugin.cfg").contains('version="1.0.1"'), "plugin.cfg is the new one")
	_check(_read("plugin.gd").contains("# 1.0.1"), "plugin.gd is the new one")
	_check(_read("ui/new.gd").contains("new in 1.0.1"), "a file added in the update is there")
	_check(not FileAccess.file_exists(_addon().path_join("ui/gone.gd")), "a file the update dropped is gone")
	_check(_read("icon.txt") == "new", "a changed non-script file is replaced")
	_check(_read("plugin.gd.uid") == "uid://keepme", "the script's .uid from Godot 4.4+ is kept")
	_check(not FileAccess.file_exists(_addon().path_join(".DS_Store")), "stray files in the old folder don't carry over")
	_check(not DirAccess.dir_exists_absolute(_work()), "the temp folder is removed")


func _test_scripts_unchanged() -> void:
	_section("an update that changes no scripts")
	var updater := _fresh_install()
	var result := await updater.install(_update("same_scripts"))
	_check(result.ok, "installs (%s %s)" % [result.error_code, result.message])
	_check(not result.scripts_changed, "reports no script changes, so no restart is suggested")
	_check(_read("icon.txt") == "new", "the other files are updated")


func _test_bad_sha() -> void:
	_section("a zip that doesn't match its sha256")
	var updater := _fresh_install()
	var before := _snapshot()
	var update := _update("good")
	update.sha256 = _manifest.sha256.same_scripts
	var result := await updater.install(update)
	_check(not result.ok and result.error_code == "bad_sha256", "is refused (%s)" % result.error_code)
	_check(not result.message.is_empty(), "with a message")
	_check(_snapshot() == before, "the installed plugin is untouched")
	_check(not DirAccess.dir_exists_absolute(_work()), "the download is deleted")

	update.sha256 = _manifest.sha256.good.to_upper()
	result = await updater.install(update)
	_check(result.ok, "an uppercase sha256 for the right zip is accepted")


func _test_zip_slip() -> void:
	_section("zip entries outside addons/soundza/")
	for name: String in _manifest.sha256:
		if not name.begins_with("slip_"):
			continue
		var updater := _fresh_install()
		var before := _snapshot()
		var result := await updater.install(_update(name))
		_check(not result.ok and result.error_code == "unsafe_zip", "%s is refused (%s)" % [name, result.error_code])
		_check(_snapshot() == before, "%s: the installed plugin is untouched" % name)
		_check(not DirAccess.dir_exists_absolute(_work()), "%s: nothing is left in the temp folder" % name)
		for path in [TEST_DIR.path_join("evil.gd"), TEST_DIR.path_join("addons/evil.gd"), "user://evil.gd", TEST_DIR.path_join("addons/other/evil.gd"), "/tmp/soundza_evil.gd"]:
			if FileAccess.file_exists(path):
				_check(false, "%s: wrote %s" % [name, path])


func _test_interrupted_download() -> void:
	_section("an interrupted download")
	var updater := _fresh_install()
	var before := _snapshot()
	var result := await updater.install(_update("interrupted", "good"))
	_check(not result.ok and result.error_code in ["download_failed", "bad_sha256"], "is refused (%s: %s)" % [result.error_code, result.message])
	_check(_snapshot() == before, "the installed plugin is untouched")
	_check(not DirAccess.dir_exists_absolute(_work()), "the partial download is deleted")

	result = await updater.install(_update("good"))
	_check(result.ok, "the next try installs")


func _test_other_failures() -> void:
	_section("other failures leave the plugin as it was")
	for case: Array in [
		["missing", "download_failed", _update("missing", "good")],
		["offline", "download_failed", {"version": "1.0.1", "url": DEAD_URL + "/x.zip", "sha256": _manifest.sha256.good}],
		["not a zip", "not_a_zip", _update("not_a_zip")],
		["plugin.cfg says another version", "wrong_version", _update("wrong_version")],
		["no plugin.cfg", "wrong_version", _update("no_cfg")],
		["same version as installed", "not_newer", _update("good").merged({"version": "1.0.0"}, true)],
		["older version", "not_newer", _update("good").merged({"version": "0.9.0"}, true)],
		["no url", "no_update", _update("good").merged({"url": ""}, true)],
		["sha256 isn't 64 hex", "no_update", _update("good").merged({"sha256": "abc"}, true)],
		["no update at all", "no_update", {}],
	]:
		var updater := _fresh_install()
		var before := _snapshot()
		var result := await updater.install(case[2])
		_check(not result.ok and result.error_code == case[1], "%s -> %s (got %s)" % [case[0], case[1], result.error_code])
		_check(not result.message.is_empty(), "%s has a message" % case[0])
		_check(_snapshot() == before, "%s: the installed plugin is untouched" % case[0])


func _test_busy() -> void:
	_section("one update at a time")
	var updater := _fresh_install()
	var first_done := [false]
	updater.finished.connect(func(_r: Updater.Result) -> void: first_done[0] = true, CONNECT_ONE_SHOT)
	updater.install(_update("good"))
	var second := await updater.install(_update("good"))
	_check(not second.ok and second.error_code == "busy", "a second install while one runs is refused (%s)" % second.error_code)
	while not first_done[0]:
		await process_frame
	_check(_read("plugin.cfg").contains('version="1.0.1"'), "the first one still finishes")
	_check(not updater.busy, "and the updater is free again")


func _test_links() -> void:
	_section("links are never followed")
	var updater := _fresh_install()
	var real := ProjectSettings.globalize_path(TEST_DIR.path_join("checkout"))
	DirAccess.rename_absolute(_addon(), real)
	if DirAccess.open(real.get_base_dir()).create_link(real, _addon()) != OK:
		print("  skip  can't make links here")
		return
	var before := Updater._list_files(real)
	var result := await updater.install(_update("good"))
	_check(not result.ok and result.error_code == "linked", "a plugin folder that is a link is refused (%s)" % result.error_code)
	_check(Updater._list_files(real) == before, "the folder it links to is untouched")

	var holder := ProjectSettings.globalize_path(TEST_DIR.path_join("holder"))
	DirAccess.make_dir_recursive_absolute(holder)
	DirAccess.open(holder).create_link(real, holder.path_join("link"))
	_check(not Updater._list_files(holder).has("link/plugin.cfg"), "listing a folder doesn't go through a link in it")
	Updater._remove_tree(holder)
	_check(not DirAccess.dir_exists_absolute(holder), "removing a folder with a link in it removes the folder")
	_check(Updater._list_files(real) == before, "but not what the link points to")
	DirAccess.remove_absolute(_addon())


func _test_stranded_old() -> void:
	_section("an update cut off between its two renames")
	var updater := _fresh_install()
	DirAccess.make_dir_recursive_absolute(_work())
	DirAccess.rename_absolute(_addon(), _work().path_join("old"))
	var result := await updater.install(_update("good"))
	_check(not result.ok and result.error_code == "write_failed", "the next update is refused (%s)" % result.error_code)
	_check(result.message.contains(_work().path_join("old")), "and says where the old plugin is: %s" % result.message)
	_check(FileAccess.file_exists(_work().path_join("old/plugin.cfg")), "the old plugin is kept, not cleaned up")


## An updater over a fresh copy of the mock's "installed" 1.0.0 plugin.
func _fresh_install() -> Updater:
	Updater._remove_tree(ProjectSettings.globalize_path(TEST_DIR))
	for relative: String in _manifest.old:
		_write(relative, _manifest.old[relative])
	_write("plugin.gd.uid", "uid://keepme")
	_write(".DS_Store", "junk")
	return Updater.new(_client, "1.0.0", TEST_DIR.path_join("addons/soundza"), TEST_DIR.path_join("work"))


## The config's `update` for one of the mock's zips. `sha_of` names the zip
## whose sha256 to send, when the link serves something else.
func _update(name: String, sha_of := "") -> Dictionary:
	return {
		"version": _manifest.version,
		"url": _zips + name + ".zip",
		"sha256": _manifest.sha256.get(sha_of if not sha_of.is_empty() else name, ""),
		"notes": "",
	}


func _addon() -> String:
	return ProjectSettings.globalize_path(TEST_DIR.path_join("addons/soundza"))


func _work() -> String:
	return ProjectSettings.globalize_path(TEST_DIR.path_join("work"))


func _write(relative: String, text: String) -> void:
	var path := _addon().path_join(relative)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	FileAccess.open(path, FileAccess.WRITE).store_string(text)


func _read(relative: String) -> String:
	return FileAccess.get_file_as_string(_addon().path_join(relative))


## Every file in the installed plugin, with its sha256.
func _snapshot() -> Dictionary:
	var out := {}
	for relative in Updater._list_files(_addon()):
		out[relative] = FileAccess.get_sha256(_addon().path_join(relative))
	return out


func _section(title: String) -> void:
	print("\n# " + title)


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
		print("  ok    " + what)
	else:
		_failed += 1
		print("  FAIL  " + what)
