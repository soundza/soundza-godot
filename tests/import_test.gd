extends SceneTree
## Import tests that need no editor: paths, loop import options, the
## license file and .soundza.json, Use on's properties, the randomizer, and
## downloads against the mock API. tests/run.sh runs this after run.gd; the
## editor side (Godot importing the files, the randomizer .tres, Use on with
## undo) is tests/import_check.
##
##   godot --headless --path <copy> -s res://tests/import_test.gd

const Settings := preload("res://addons/soundza/settings.gd")
const Client := preload("res://addons/soundza/api/client.gd")
const Config := preload("res://addons/soundza/config.gd")
const MainScreen := preload("res://addons/soundza/ui/main_screen.gd")
const Importer := preload("res://addons/soundza/import/importer.gd")
const Paths := preload("res://addons/soundza/import/paths.gd")
const ImportSettings := preload("res://addons/soundza/import/import_settings.gd")
const Records := preload("res://addons/soundza/import/records.gd")
const Randomizer := preload("res://addons/soundza/import/randomizer.gd")
const UseOn := preload("res://addons/soundza/import/use_on.gd")
const SignIn := preload("res://addons/soundza/ui/sign_in/sign_in.gd")
const Notify := preload("res://addons/soundza/editor/notify.gd")

## Where the downloads go: a folder of the throwaway project copy.
const AUDIO := "res://soundza_unit_audio"
const TEST_DIR := "user://soundza_import_tests"

const COINS := "cmwx9eplk00em08jpj1lh18wc"
const BOSS := "cmv1bu89o001106l251tgztu9"
const FOREST := "cmw7s360ii4nd3k00icvkfc8y"


class FakeStore extends RefCounted:
	var values := {}

	func has_setting(key: String) -> bool:
		return values.has(key)

	func get_setting(key: String) -> Variant:
		return values.get(key)

	func set_setting(key: String, value: Variant) -> void:
		values[key] = value


var _mock: String
var _failed := 0
var _passed := 0
var _fixtures := {}


func _initialize() -> void:
	_mock = OS.get_environment("SOUNDZA_MOCK_URL")
	if _mock.is_empty():
		_mock = "http://127.0.0.1:8787"
	_run.call_deferred()


func _run() -> void:
	# The license file and .soundza.json go in AUDIO here, not the project root.
	Records.home_override = AUDIO
	_remove_tree(AUDIO)
	_remove_tree(TEST_DIR)
	DirAccess.make_dir_recursive_absolute(TEST_DIR)
	Settings.register_project_settings()
	ProjectSettings.set_setting("soundza/audio_folder", AUDIO + "/")
	var json := JSON.new()
	json.parse(FileAccess.get_file_as_string("res://tests/fixtures/search_sounds.json"))
	for sound: Dictionary in json.data:
		_fixtures[sound.id] = sound

	_test_paths()
	_test_formats()
	_test_unique_names()
	_test_wav_sample_rate()
	_test_loop_options()
	_test_license_entries()
	_test_license_file()
	_test_record()
	_test_merge_legacy()
	_test_use_on_properties()
	_test_randomizer()
	await _test_row_actions()
	await _test_downloads()
	await _test_guest_limit()
	await _test_guest_files_off()
	await _test_cancelled()

	_remove_tree(AUDIO)
	_remove_tree(TEST_DIR)
	print("\n%d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


## Records from before they lived at the project root (older versions kept them in
## the audio folder) are merged in once, then removed.
func _test_merge_legacy() -> void:
	_section("moving old records to the project root")
	var home := TEST_DIR.path_join("merge_home")
	var old := TEST_DIR.path_join("merge_home/audio")
	DirAccess.make_dir_recursive_absolute(old)
	_write(old.path_join(".soundza.json"), JSON.stringify({"version": 1, "sounds": [
		{"id": "a", "file": "res://audio/sfx/a.wav", "title": "A"},
		{"id": "b", "file": "res://audio/sfx/b.wav", "title": "B"},
	]}, "\t"))
	_write(old.path_join("SOUNDZA_LICENSE.txt"), "Old header\n\nSounds:\n- sfx/a.wav — \"A\" — https://soundza.com/sound/a\n- sfx/b.wav — \"B\" — https://soundza.com/sound/b\n")
	# Already at home: b (imported again since) and its line.
	_write(home.path_join(".soundza.json"), JSON.stringify({"version": 1, "sounds": [
		{"id": "b", "file": "res://audio/sfx/b.wav", "title": "B"},
		{"id": "c", "file": "res://audio/sfx/c.wav", "title": "C"},
	]}, "\t"))
	_write(home.path_join("SOUNDZA_LICENSE.txt"), "Header\n\nSounds:\n- audio/sfx/b.wav — \"B\" — https://soundza.com/sound/b\n")
	var err := Records.merge_legacy(home, old, "SOUNDZA_LICENSE.txt")
	var ids: Array = Records.read_record(home).sounds.map(func(entry: Dictionary) -> String: return entry.id)
	_check(err == OK and ids == ["a", "b", "c"], "old entries come first, without duplicates (%s)" % [ids])
	var license := FileAccess.get_file_as_string(home.path_join("SOUNDZA_LICENSE.txt"))
	_check(license == "Header\n\nSounds:\n- audio/sfx/b.wav — \"B\" — https://soundza.com/sound/b\n- audio/sfx/a.wav — \"A\" — https://soundza.com/sound/a\n",
		"license lines are moved once, naming files from the root (%s)" % license.c_escape())
	_check(not FileAccess.file_exists(old.path_join(".soundza.json")) and not FileAccess.file_exists(old.path_join("SOUNDZA_LICENSE.txt")), "and the old files are removed")
	_check(Records.merge_legacy(home, old, "SOUNDZA_LICENSE.txt") == OK and Records.read_record(home).sounds.size() == 3, "a second run changes nothing")

	# Nothing at home yet: the old license's header comes along.
	var fresh := TEST_DIR.path_join("merge_fresh")
	DirAccess.make_dir_recursive_absolute(fresh.path_join("audio"))
	_write(fresh.path_join("audio/SOUNDZA_LICENSE.txt"), "Old header\n\nSounds:\n- sfx/a.wav — \"A\" — https://soundza.com/sound/a\n")
	_check(Records.merge_legacy(fresh, fresh.path_join("audio"), "SOUNDZA_LICENSE.txt") == OK
		and FileAccess.get_file_as_string(fresh.path_join("SOUNDZA_LICENSE.txt")) == "Old header\n\nSounds:\n- audio/sfx/a.wav — \"A\" — https://soundza.com/sound/a\n", "into a new license file, with the old header")

	# An old record we can't read stays, untouched, and nothing is removed.
	var broken := TEST_DIR.path_join("merge_broken")
	DirAccess.make_dir_recursive_absolute(broken.path_join("audio"))
	_write(broken.path_join("audio/.soundza.json"), "{not json")
	_write(broken.path_join("audio/SOUNDZA_LICENSE.txt"), "Header\n")
	_check(Records.merge_legacy(broken, broken.path_join("audio"), "SOUNDZA_LICENSE.txt") == ERR_FILE_CORRUPT
		and FileAccess.get_file_as_string(broken.path_join("audio/.soundza.json")) == "{not json" and FileAccess.file_exists(broken.path_join("audio/SOUNDZA_LICENSE.txt")),
		"an unreadable old record is left as it is, and so is its license file")


func _test_paths() -> void:
	_section("paths")
	_check(Paths.stem("Coins Pickup") == "coins_pickup", "a title becomes a snake_case stem")
	_check(Paths.stem("Boss Battle 5 V1") == "boss_battle_5_v1", "numbers stay")
	_check(Paths.stem("  Hit -- (Heavy)! ") == "hit_heavy", "punctuation and spaces collapse to one _")
	_check(Paths.stem("!!!") == "sound", "a title with no letters gets \"sound\"")
	_check(Paths.stem("x".repeat(100)).length() == Paths.MAX_STEM, "long titles are cut")
	_check(Paths.stem("../../etc/passwd") == "etc_passwd" and Paths.stem("C:\\x\\..\\y") == "c_x_y", "path parts can't leave the folder")
	_check(Paths.stem("AUX") == "aux_sound" and Paths.stem("com1") == "com1_sound", "names Windows keeps for devices get a suffix")
	_check(Paths.stem_for({"title": "Гром", "url": "https://soundza.com/sound/thunder-clap"}) == "thunder_clap", "a title with no Latin letters takes the url's slug")
	_check(Paths.stem_for({"title": "Гром"}) == "sound", "or \"sound\" with no url")
	_check(Paths.folder_for({"mix": {"role": "ui"}, "type": "sound_effect"}) == "ui", "mix role ui -> ui/")
	_check(Paths.folder_for({"mix": {"role": "footsteps"}}) == "sfx", "other effect roles -> sfx/")
	_check(Paths.folder_for({"type": "music"}) == "music" and Paths.folder_for({"type": "ambience"}) == "ambience", "without mix, music and ambience come from type")
	_check(Paths.folder_for({"type": "sound_effect"}) == "sfx", "and anything else is sfx/")
	_check(Paths.bus_for({"mix": {"role": "impact"}}) == "SFX" and Paths.bus_for({"mix": {"role": "ui"}}) == "UI"
		and Paths.bus_for({"type": "music"}) == "Music" and Paths.bus_for({"type": "ambience"}) == "Ambience", "buses match the audio bus names")
	_check(Paths.audio_root("res://audio/") == "res://audio" and Paths.audio_root("sounds") == "res://sounds" and Paths.audio_root("") == "res://audio", "the audio folder setting is normalised")
	_check(Paths.relative_to("res://", "res://audio/sfx/coin.wav") == "audio/sfx/coin.wav", "license lines name files from the project root, where the license file is")


func _test_formats() -> void:
	_section("which file and whether it loops")
	var music := {"type": "music", "duration": 50.0, "file_extension": "wav"}
	var window := {"type": "ambience", "loop": {"seamless": true, "start_s": 0.25, "end_s": 1.75}, "file_extension": "wav"}
	_check(Paths.format_for(music, "ogg") == "ogg", "music comes as OGG by default")
	_check(Paths.format_for(music, "wav") == "", "unless the project prefers WAV")
	_check(Paths.format_for(window, "ogg") == "", "a loop window comes as WAV: the OGG is the whole file")
	_check(Paths.format_for({"type": "music", "duration": 400.0}, "ogg") == "", "sounds too long for an OGG copy come as listed")
	_check(Paths.format_for({"type": "sound_effect"}, "ogg") == "", "effects come as listed")
	_check(Paths.extension_for(music, "ogg") == "ogg" and Paths.extension_for(music, "") == "wav" and Paths.extension_for({}, "") == "wav", "the extension follows the format")
	for ext in ["wav", "ogg", "mp3", "flac", "WAV", "Mp3", ".flac"]:
		_check(Paths.extension_for({"file_extension": ext}, "") == ext.to_lower().trim_prefix("."), "an audio extension (%s) is kept" % ext)
	for ext in ["exe", "gd", "tscn", "import", "zip", "wav.exe", "../x", "wav/../x", "", 7]:
		_check(Paths.extension_for({"file_extension": ext}, "") == "wav", "anything else from the server (%s) falls back to wav" % str(ext))
	_check(Paths.should_loop(window) and Paths.has_loop_window(window), "a loop window loops")
	_check(Paths.should_loop({"type": "music", "loop": {"seamless": true}}), "seamless: true loops")
	_check(not Paths.should_loop({"type": "music", "loop": {"seamless": false}}), "seamless: false doesn't")
	_check(Paths.should_loop({"type": "ambience"}), "music and ambience loop when the API doesn't say")
	_check(not Paths.should_loop({"type": "sound_effect"}), "effects don't")
	_check(not Paths.has_loop_window({"loop": {"seamless": true, "start_s": 2.0, "end_s": 1.0}}), "an end before the start isn't a window")


func _test_unique_names() -> void:
	_section("name clashes get _2")
	var folder := TEST_DIR.path_join("names")
	DirAccess.make_dir_recursive_absolute(folder)
	_check(Paths.unique_path(folder, "coin", "wav") == folder.path_join("coin.wav"), "a free name is kept")
	_touch(folder.path_join("coin.wav"))
	_check(Paths.unique_path(folder, "coin", "wav") == folder.path_join("coin_2.wav"), "a taken name gets _2")
	_touch(folder.path_join("coin_2.wav.import"))
	_check(Paths.unique_path(folder, "coin", "wav") == folder.path_join("coin_3.wav"), "a name with only a .import left is taken too")
	_check(Paths.unique_path(folder, "coin", "ogg") == folder.path_join("coin.ogg"), "another extension is another name")
	_touch(folder.path_join("drum.wav.part"))
	_check(Paths.unique_path(folder, "drum", "wav") == folder.path_join("drum_2.wav"), "a name another import is downloading to is taken")
	_check(Paths.unique_set_stem(folder, "steps", "wav", 3) == "steps", "a free set keeps its stem")
	_touch(folder.path_join("steps_03.wav"))
	_check(Paths.unique_set_stem(folder, "steps", "wav", 3) == "steps_2", "any taken take moves the whole set to _2")
	_touch(folder.path_join("steps_2.tres"))
	_check(Paths.unique_set_stem(folder, "steps", "wav", 3) == "steps_3", "and a taken .tres does too")
	_check(Paths.take_name("steps", 0, "wav") == "steps_01.wav" and Paths.take_name("steps", 11, "wav") == "steps_12.wav", "takes are numbered _01 like the kit export")


func _test_wav_sample_rate() -> void:
	_section("WAV sample rate")
	var path := TEST_DIR.path_join("rate.wav")
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer("RIFF".to_ascii_buffer())
	file.store_32(36 + 4)
	file.store_buffer("WAVE".to_ascii_buffer())
	file.store_buffer("LIST".to_ascii_buffer())
	file.store_32(3)
	file.store_buffer(PackedByteArray([1, 2, 3, 0]))  # odd size: padded
	file.store_buffer("fmt ".to_ascii_buffer())
	file.store_32(16)
	file.store_16(1)
	file.store_16(2)
	file.store_32(22050)
	file.store_32(22050 * 4)
	file.store_16(4)
	file.store_16(16)
	file.close()
	_check(Paths.wav_sample_rate(path) == 22050, "read from the fmt chunk, after other chunks")
	_touch(TEST_DIR.path_join("not.wav"))
	_check(Paths.wav_sample_rate(TEST_DIR.path_join("not.wav")) == 0, "0 for a file that isn't a WAV")


func _test_loop_options() -> void:
	_section("loop import options")
	var window := {"type": "ambience", "loop": {"seamless": true, "start_s": 0.25, "end_s": 1.75}}
	var wav := ImportSettings.loop_options(window, "res://a/bed.wav", 22050)
	_check(wav == {"edit/loop_mode": 2, "edit/loop_begin": 5513, "edit/loop_end": 38588}, "a WAV window loops forward between its points, in samples (%s)" % wav)
	var seamless_wav := ImportSettings.loop_options({"type": "music", "loop": {"seamless": true}}, "res://a/song.wav", 44100)
	_check(seamless_wav == {"edit/loop_mode": 2, "edit/loop_begin": 0, "edit/loop_end": -1}, "a seamless WAV loops the whole file")
	var ogg := ImportSettings.loop_options({"type": "music", "loop": {"seamless": true}}, "res://a/song.ogg", 0)
	_check(ogg == {"loop": true, "loop_offset": 0.0}, "a seamless OGG loops from the start")
	_check(ImportSettings.loop_options({"type": "music", "loop": {"seamless": true, "start_s": 1.5}}, "res://a/song.ogg", 0).loop_offset == 1.5, "an OGG loop offset comes from start_s")
	_check(ImportSettings.loop_options({"type": "sound_effect"}, "res://a/hit.wav", 44100).is_empty(), "one-shots keep Godot's defaults")
	_check(ImportSettings.loop_options({"type": "music", "loop": {"seamless": false}}, "res://a/song.ogg", 0).is_empty(), "so does a track that doesn't loop")

	var path := TEST_DIR.path_join("bed.wav")
	_check(ImportSettings.write(path, wav) == OK, "the .import file is written")
	var cfg := ConfigFile.new()
	cfg.load(path + ".import")
	_check(cfg.get_value("remap", "importer") == "wav" and cfg.get_value("remap", "type") == "AudioStreamWAV"
		and cfg.get_value("params", "edit/loop_end") == 38588, "with the WAV importer and our options")
	ImportSettings.write(TEST_DIR.path_join("song.ogg"), ogg)
	cfg.load(TEST_DIR.path_join("song.ogg.import"))
	_check(cfg.get_value("remap", "importer") == "oggvorbisstr" and cfg.get_value("params", "loop") == true, "an OGG gets the Ogg Vorbis importer")
	var mp3 := ImportSettings.loop_options({"type": "music"}, "res://a/song.mp3", 0)
	ImportSettings.write(TEST_DIR.path_join("song.mp3"), mp3)
	cfg.load(TEST_DIR.path_join("song.mp3.import"))
	_check(mp3 == {"loop": true, "loop_offset": 0.0} and cfg.get_value("remap", "importer") == "mp3" and cfg.get_value("remap", "type") == "AudioStreamMP3",
		"an MP3 music track loops too, with the MP3 importer")
	ImportSettings.write(TEST_DIR.path_join("hit.wav"), {})
	_check(not FileAccess.file_exists(TEST_DIR.path_join("hit.wav.import")), "no .import file for a one-shot")


func _test_license_entries() -> void:
	_section("license lines")
	var api := {"title": "Coins Pickup", "url": "https://soundza.com/sound/coins-pickup", "optional_license_file": {
		"entry": "\n- coins-pickup.wav — \"Coins Pickup\" by Someone — https://soundza.com/sound/coins-pickup [made with some AI]"}}
	_check(Records.license_entry(api, "sfx/coins_pickup.wav") == "\n- sfx/coins_pickup.wav — \"Coins Pickup\" by Someone — https://soundza.com/sound/coins-pickup [made with some AI]",
		"the API's line, with the file we saved")
	var built := Records.license_entry(_fixtures[FOREST], "ambience/forest.wav")
	_check(built == "\n- ambience/forest.wav — \"Forest Birdsong Ambience\" by Field Notes — https://soundza.com/sound/forest-birdsong-ambience", "without one, the same line from the sound (%s)" % built.c_escape())
	_check(Records.license_entry(_fixtures["cmai0gen00000000000000001"], "sfx/zap.wav").ends_with("[AI-generated]"), "AI sounds are labelled")
	_check(Records.license_entry(api, "sfx/coins_04.wav", true).ends_with(" [AI-generated]"), "and so are AI takes in a set")
	var some_ai := {"title": "Pad", "url": "https://soundza.com/sound/pad", "ai_content": "some_ai"}
	_check(Records.license_entry(some_ai, "music/pad.ogg").ends_with(" [made with some AI]"), "some-AI sounds are labelled as such")


func _test_license_file() -> void:
	_section("license file")
	var path := TEST_DIR.path_join("SOUNDZA_LICENSE.txt")
	var sound := {"optional_license_file": {"header": "Header\n\nSounds:"}}
	Records.append_license(path, sound, PackedStringArray(["\n- a.wav — A", "\n- b.wav — B"]))
	Records.append_license(path, sound, PackedStringArray(["\n- c.wav — C"]))
	_check(FileAccess.get_file_as_string(path) == "Header\n\nSounds:\n- a.wav — A\n- b.wav — B\n- c.wav — C\n", "the header once, then one line per file (got %s)" % FileAccess.get_file_as_string(path).c_escape())
	var other := TEST_DIR.path_join("other.txt")
	Records.append_license(other, {}, PackedStringArray(["\n- a.wav — A"]))
	_check(FileAccess.get_file_as_string(other).begins_with(Records.DEFAULT_HEADER), "without the API's header, the same header from the plugin")
	if OS.get_name() != "Windows":
		var locked := TEST_DIR.path_join("locked.txt")
		_write(locked, "My own notes")
		OS.execute("chmod", ["000", ProjectSettings.globalize_path(locked)])
		var err := Records.append_license(locked, {}, PackedStringArray(["\n- a.wav — A"]))
		OS.execute("chmod", ["644", ProjectSettings.globalize_path(locked)])
		_check(err == ERR_FILE_CANT_READ and FileAccess.get_file_as_string(locked) == "My own notes", "a license file that can't be read is left as it is")


func _test_record() -> void:
	_section(".soundza.json")
	var root := TEST_DIR.path_join("record")
	Records.append_record(root, _fixtures[FOREST], "res://audio/ambience/forest.wav")
	Records.append_record(root, _fixtures["cmai0gen00000000000000001"], "res://audio/sfx/zap.tres", [{"id": "a", "file": "res://audio/sfx/zap_01.wav", "ai": false}])
	var record := Records.read_record(root)
	_check(record.version == 1 and record.sounds.size() == 2, "each import adds an entry")
	var first: Dictionary = record.sounds[0]
	_check(first.id == FOREST and first.file == "res://audio/ambience/forest.wav" and first.title == "Forest Birdsong Ambience"
		and first.creator == "Field Notes" and first.ai == false and first.url == "https://soundza.com/sound/forest-birdsong-ambience"
		and first.license == "https://soundza.com/license" and String(first.imported).length() >= 19, "with id, file, title, url, creator, ai, license and date")
	_check(record.sounds[1].ai == true and record.sounds[1].creator == null and record.sounds[1].takes.size() == 1, "AI, no creator, and a set's takes")
	_check(not first.has("ai_content") and record.sounds[1].get("ai_content") == "ai", "ai_content as the API gives it, absent when not AI")
	var some_root := TEST_DIR.path_join("record_some_ai")
	Records.append_record(some_root, {"id": "pad1", "title": "Pad", "ai_content": "some_ai"}, "res://audio/music/pad.ogg")
	var pad: Dictionary = Records.read_record(some_root).sounds[0]
	_check(pad.ai == true and pad.ai_content == "some_ai", "a some-AI sound keeps some_ai (and the old ai flag)")
	var broken := TEST_DIR.path_join("broken")
	DirAccess.make_dir_recursive_absolute(broken)
	_write(broken.path_join(".soundza.json"), "{not json")
	var err := Records.append_record(broken, _fixtures[FOREST], "res://x.wav")
	_check(err == ERR_FILE_CORRUPT and FileAccess.get_file_as_string(broken.path_join(".soundza.json")) == "{not json",
		"a file we can't read (a merge conflict) is left exactly as it was")
	_check(Records.read_record(broken).get("unreadable", false), "and reads as unreadable")
	var edited := TEST_DIR.path_join("edited")
	DirAccess.make_dir_recursive_absolute(edited)
	_write(edited.path_join(".soundza.json"), '{"version": 1, "sounds": [], "zz_mine": 1733800000, "aa_note": "kept"}')
	Records.append_record(edited, _fixtures[FOREST], "res://x.wav")
	var text := FileAccess.get_file_as_string(edited.path_join(".soundza.json"))
	_check(text.contains("1733800000") and not text.contains("1733800000.0") and text.find("zz_mine") < text.find("aa_note"),
		"a hand edit keeps its whole numbers and key order (%s)" % text.c_escape())
	_check(not FileAccess.file_exists(edited.path_join(".soundza.json.tmp")) and not FileAccess.file_exists(edited.path_join(".soundza.json.soundza-old")), "and no .tmp or backup is left behind")
	for start in ["", "{}"]:
		var fresh := TEST_DIR.path_join("fresh_%d" % start.length())
		DirAccess.make_dir_recursive_absolute(fresh)
		_write(fresh.path_join(".soundza.json"), start)
		_check(Records.append_record(fresh, _fixtures[FOREST], "res://x.wav") == OK and Records.read_record(fresh).sounds.size() == 1,
			"a %s .soundza.json counts as empty, not unreadable" % ("0-byte" if start.is_empty() else "{}"))

	# find_existing in the editor: only a file Godot imported, in the wanted format.
	var found := TEST_DIR.path_join("found")
	DirAccess.make_dir_recursive_absolute(found)
	_write(found.path_join("a.wav"), "x")
	Records.append_record(found, {"id": "a"}, found.path_join("a.wav"))
	_check(not Records.find_existing(found, "a", PackedStringArray(["wav"]), false).is_empty(), "a recorded file that's there is found")
	_check(Records.find_existing(found, "a", PackedStringArray(["ogg"]), false).is_empty(), "but not when another format is wanted now")
	_check(Records.find_existing(found, "a", PackedStringArray(["wav"]), false, true).is_empty(), "nor, in the editor, before Godot has imported it")
	_write(found.path_join("a.wav.import"), "[remap]\nimporter=\"wav\"\nvalid=false\n")
	_check(Records.find_existing(found, "a", PackedStringArray(["wav"]), false, true).is_empty(), "nor when Godot couldn't import it")
	_write(found.path_join("a.wav.import"), "[remap]\nimporter=\"wav\"\npath=\"res://.godot/imported/a.sample\"\n")
	_check(not Records.find_existing(found, "a", PackedStringArray(["wav"]), false, true).is_empty(), "once imported, it's found")


func _test_use_on_properties() -> void:
	_section("Use on: what it sets")
	var stream := AudioStreamWAV.new()
	var sound := {"mix": {"role": "impact", "gain_db": -4}}
	_check(UseOn.properties(sound, stream, true, true) == {"stream": stream, "volume_db": -4.0}, "stream and volume_db from mix.gain_db; no SFX bus in this project, so no bus")
	AudioServer.add_bus()
	AudioServer.set_bus_name(AudioServer.bus_count - 1, "SFX")
	_check(UseOn.properties(sound, stream, true, true).get("bus") == "SFX", "the bus once the project has it")
	_check(not UseOn.properties(sound, stream, true, false).has("bus"), "no bus when buses are off in Project Settings")
	_check(not UseOn.properties(sound, stream, false, true).has("volume_db"), "no volume_db when set volume from mix is off")
	_check(not UseOn.properties({"mix": {"role": "music"}}, stream, true, true).has("volume_db"), "no volume_db when the API has no gain_db")
	_check(not UseOn.properties({"type": "music"}, stream, true, true).has("bus"), "Music bus missing -> no bus")
	AudioServer.remove_bus(AudioServer.bus_count - 1)
	var player := AudioStreamPlayer2D.new()
	var plain := Node2D.new()
	_check(UseOn.is_player(player) and not UseOn.is_player(plain), "only audio players qualify")
	player.free()
	plain.free()


func _test_randomizer() -> void:
	_section("randomizer (kit export settings)")
	var streams: Array[AudioStream] = [AudioStreamWAV.new(), AudioStreamWAV.new(), AudioStreamWAV.new()]
	var sfx := Randomizer.build(streams, true)
	_check(sfx.streams_count == 3 and sfx.get_stream(2) == streams[2], "one stream per take")
	_check(sfx.playback_mode == AudioStreamRandomizer.PLAYBACK_RANDOM_NO_REPEATS, "no repeats")
	_check(is_equal_approx(sfx.random_pitch, 1.05) and is_equal_approx(sfx.random_volume_offset_db, 1.0), "effects drift in pitch (1.05) and ±1 dB")
	var ui := Randomizer.build(streams, false)
	_check(ui.random_pitch == 1.0 and ui.random_volume_offset_db == 0.0, "UI sounds don't drift")


func _test_row_actions() -> void:
	_section("row actions hook")
	var screen := await _screen("guest")
	var importer := Importer.new(null, screen._config._client, screen._config._client._settings, screen)
	root.add_child(importer)
	var coins: Dictionary = _fixtures[COINS]
	var labels := screen.row_actions.for_sound(coins).map(func(action: Dictionary) -> String: return action.label)
	_check(labels == ["Add"], "a guest gets Add; no Use on without a selected player, no set without a key (got %s)" % [labels])
	screen._config._client._settings.set_api_key("sk_test")
	labels = screen.row_actions.for_sound(coins).map(func(action: Dictionary) -> String: return action.label)
	_check(labels == ["Add just this one", "Add set (4 takes)"], "signed in, a sound with variations gets Add set, and Add says it's just the one (got %s)" % [labels])
	labels = screen.row_actions.for_sound(_fixtures[BOSS]).map(func(action: Dictionary) -> String: return action.label)
	_check(labels == ["Add"], "and one without doesn't")
	importer.queue_free()
	await process_frame
	_check(not screen.row_actions.has("add") and not screen.row_actions.has("use_on"), "the actions go when the importer does (plugin disabled)")
	await _free_screen(screen)


func _test_downloads() -> void:
	_section("downloads (guest)")
	var screen := await _screen("guest")
	var importer := Importer.new(null, screen._config._client, screen._config._client._settings, screen)
	root.add_child(importer)

	var result: Dictionary = await importer.import_sound(_fixtures[BOSS])
	_check(result.ok and result.file == AUDIO + "/music/boss_battle_5_v1.ogg", "a music loop comes as OGG into music/ (%s %s)" % [result.file, result.error])
	var last := await _last()
	var query: Dictionary = last.file_queries[-1]
	_check(query.get("format") == "ogg" and query.get("for") == "godot", "asked for ?format=ogg&for=godot")
	_check(last.sound_query.get("for") == "godot", "and looked it up with ?for=godot")
	var headers: Dictionary = last.storage_headers
	_check(not headers.has("authorization") and not headers.has("x-soundza-client") and not headers.has("x-soundza-install"), "the signed storage link got none of our headers")
	_check(FileAccess.get_file_as_bytes(result.file).slice(0, 4).get_string_from_ascii() == "OggS", "the file is the OGG")
	var cfg := ConfigFile.new()
	_check(cfg.load(result.file + ".import") == OK and cfg.get_value("params", "loop") == true, "and its import options loop it")
	_check(screen.search_view().guest_text() == "", "nothing counts down")

	result = await importer.import_sound(_fixtures[FOREST])
	_check(result.ok and result.file == AUDIO + "/ambience/forest_birdsong_ambience.wav", "a loop window comes as WAV into ambience/ (%s)" % result.file)
	_check(not (await _last()).file_queries[-1].has("format"), "without ?format")
	cfg.load(result.file + ".import")
	_check(cfg.get_value("params", "edit/loop_begin") == 5513 and cfg.get_value("params", "edit/loop_end") == 38588,
		"loop points from the WAV's own sample rate (22050), not the listed one")

	# Someone else's file with the same name: ours gets _2.
	DirAccess.make_dir_recursive_absolute(AUDIO + "/sfx")
	_write(AUDIO + "/sfx/coins_pickup.wav", "mine")
	result = await importer.import_sound(_fixtures[COINS])
	_check(result.file == AUDIO + "/sfx/coins_pickup_2.wav" and FileAccess.get_file_as_string(AUDIO + "/sfx/coins_pickup.wav") == "mine",
		"a one-shot goes to sfx/, and a name taken by an unrelated file gets _2, leaving that file alone (%s)" % result.file)
	var license_before := FileAccess.get_file_as_string(AUDIO + "/SOUNDZA_LICENSE.txt")
	var hits_before: int = (await _last()).file_queries.size()
	var again: Dictionary = await importer.import_sound(_fixtures[COINS])
	_check(again.ok and again.get("reused", false) and again.file == result.file, "adding it again reuses the copy already in the project (%s)" % again.file)
	_check(FileAccess.get_file_as_string(AUDIO + "/SOUNDZA_LICENSE.txt") == license_before and (await _last()).file_queries.size() == hits_before
		and not FileAccess.file_exists(AUDIO + "/sfx/coins_pickup_3.wav"), "with no download, no new file and no new license line")
	_check(not FileAccess.file_exists(result.file + ".import"), "a one-shot keeps Godot's import defaults")

	var license := FileAccess.get_file_as_string(AUDIO + "/SOUNDZA_LICENSE.txt")
	_check(license.begins_with(Records.DEFAULT_HEADER) and license.count("Sounds from Soundza") == 1, "the license file has the header once")
	_check(license.contains("\n- music/boss_battle_5_v1.ogg — \"Boss Battle 5 V1\" — https://soundza.com/sound/boss-battle-5-v1\n")
		and license.contains("\n- sfx/coins_pickup_2.wav — ") and license.count("\n- ") == 3, "and a line per file, naming the file we saved")
	var record := Records.read_record(AUDIO)
	_check(record.sounds.size() == 3 and record.sounds[0].file == AUDIO + "/music/boss_battle_5_v1.ogg", ".soundza.json has every import")

	# The recorded copy was deleted: a fresh import, as the first time.
	DirAccess.remove_absolute(AUDIO + "/sfx/coins_pickup_2.wav")
	var fresh: Dictionary = await importer.import_sound(_fixtures[COINS])
	_check(fresh.ok and not fresh.get("reused", false) and FileAccess.file_exists(fresh.file), "if the recorded file is gone, it's downloaded again (%s)" % fresh.file)
	_check(Records.read_record(AUDIO).sounds.size() == 4, "and recorded again")

	var set_result: Dictionary = await importer.import_set(_fixtures[COINS])
	_check(not set_result.ok and set_result.error_code == "no_variations", "a guest gets no variation ids, so no set")
	importer.queue_free()
	await _free_screen(screen)


## Production with guest mode off: a guest's file answers 401 missing_key.
## Add opens the sign-up pop-up with Add waiting, says so in the view (not
## only in Output), and carries on once signed in, also when the pop-up was
## closed and the person signed in from the line's Sign in.
func _test_guest_files_off() -> void:
	_section("guest files refused (guest mode off)")
	var screen := await _screen("keyless")
	var client: Client = screen._config._client
	var settings: Settings = client._settings
	var sign_in := SignIn.new(client, settings)
	sign_in.open_url = func(_url: String) -> void: pass
	root.add_child(sign_in)
	var importer := Importer.new(null, client, settings, screen, sign_in)
	root.add_child(importer)
	var finished: Array = []
	importer.finished.connect(func(result: Dictionary) -> void: finished.append(result))
	var coins := {"id": "cmukc8kdxfng4cdvohnilvz9l", "title": "Coins Pickup", "type": "sound_effect"}
	Notify.last = {}
	await importer._on_add(coins, null)
	_check(finished.size() == 1 and finished[0].error_code == "missing_key", "a guest's file is refused with missing_key (%s)" % [finished.map(func(r: Dictionary) -> String: return r.error_code)])
	_check(sign_in.panel.visible and sign_in.panel.step == "sign_up", "the sign-up pop-up opens")
	_check(sign_in.waiting_count() == 1 and sign_in.panel.resume_text() == "Coins Pickup goes into your project as soon as you're in.", "with Add waiting (%s)" % sign_in.panel.resume_text())
	_check(Notify.last.get("kind") == "line" and String(Notify.last.get("message")) == "Adding sounds needs a free account.", "and the view says what happened, beside its Sign in (%s)" % Notify.last.get("message"))
	var sign_in_button := Notify.button_in(Notify.last.get("actions"), "Sign in")
	_check(sign_in_button != null, "with a Sign in button")
	_check(importer._states.get("add:cmukc8kdxfng4cdvohnilvz9l") == null, "the row's Add is back to Add")

	sign_in.cancel()
	_check(sign_in.waiting_count() == 0, "closing the pop-up drops the wait")
	if sign_in_button != null:
		sign_in_button.pressed.emit()
	_check(sign_in.waiting_count() == 1 and sign_in.panel.visible, "the line's Sign in opens it again, with Add waiting again")

	finished.clear()
	settings.sign_in("sk_test_files_off", "test key")
	var deadline := Time.get_ticks_msec() + 5000
	while finished.is_empty() and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(finished.size() == 1 and finished[0].ok and sign_in.waiting_count() == 0, "once signed in, the Add carries on and the sound is added (%s)" % [finished.map(func(r: Dictionary) -> String: return r.error)])
	settings.sign_out()
	# What a busy button says while a long track comes in (busy_label()).
	importer._stages["slow"] = {"path": "res://nothing_downloading.ogg", "ogg": true}
	_check(importer.busy_label("slow") == "Adding…", "a busy button says Adding… before the download starts")
	importer._stages["slow"] = {"importing": true}
	_check(importer.busy_label("slow") == "Importing…", "and Importing… while Godot imports it")
	importer._stages.clear()
	sign_in.cancel()
	sign_in.queue_free()
	importer.queue_free()
	await _free_screen(screen)


func _test_guest_limit() -> void:
	_section("guest limit on import")
	var screen := await _screen("guest")
	var client: Client = screen._config._client
	var settings: Settings = client._settings
	var sign_in := SignIn.new(client, settings)
	sign_in.open_url = func(_url: String) -> void: pass
	root.add_child(sign_in)
	var importer := Importer.new(null, client, settings, screen, sign_in)
	root.add_child(importer)
	var got: Array = []
	screen._config._client.guest_limit.connect(func(response: Client.Response) -> void: got.append(response))
	var finished: Array = []
	importer.finished.connect(func(result: Dictionary) -> void: finished.append(result))
	var limited := {"id": "limited", "title": "Limited", "type": "sound_effect"}
	var result: Dictionary = await importer.import_sound(limited)
	_check(not result.ok and result.error_code == "guest_limit", "a 429 guest_limit fails the import")
	_check(got.size() == 1 and got[0] == result.response, "and goes out through the Sounds tab's guest_limit")
	_check(not FileAccess.file_exists(AUDIO + "/sfx/limited.wav") and not FileAccess.file_exists(AUDIO + "/sfx/limited.wav.part"), "and leaves no file behind")
	_check(sign_in.waiting_count() == 0, "a direct import_sound() call registers nothing with sign-in")

	await importer._on_add(limited, null)
	_check(sign_in.waiting_count() == 1, "the Add button registers itself with sign-in")
	_check(sign_in.panel.resume_text() == "Limited goes into your project as soon as you're in.", "with what will carry on (%s)" % sign_in.panel.resume_text())
	await importer._on_add(limited, null)
	_check(sign_in.waiting_count() == 1, "pressing Add again while blocked still waits once (id import:add:limited)")
	# Two blocked imports of the same title, retried together, must not pick the same file.
	await importer._run_from(Importer.ACTION_ADD_SET, limited, importer.import_sound.bind(limited), ["Limited goes into your project again"])
	_check(sign_in.waiting_count() == 2, "another action on the sound waits as its own entry")

	# Use on blocked on two different players: both wait.
	var node_a := AudioStreamPlayer.new()
	var node_b := AudioStreamPlayer.new()
	root.add_child(node_a)
	root.add_child(node_b)
	await importer._use_on_from_row(limited, [{"node": node_a, "property": "stream"}])
	await importer._use_on_from_row(limited, [{"node": node_b, "property": "stream"}])
	await importer._use_on_from_row(limited, [{"node": node_b, "property": "stream"}])
	_check(sign_in.waiting_count() == 4, "Use on on two players waits twice, once per player (%d)" % sign_in.waiting_count())
	# Both players are deleted before sign-in: their retries download nothing.
	node_a.free()
	node_b.free()

	finished.clear()
	var queries_before: int = (await _last()).file_queries.size()
	settings.sign_in("sk_test_retry", "test key")
	sign_in.run_waiting_if_signed_in()
	var deadline := Time.get_ticks_msec() + 5000
	while finished.size() < 2 and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(sign_in.waiting_count() == 0 and finished.size() == 2 and finished.all(func(r: Dictionary) -> bool: return r.ok), "after sign-in, both run again and finish (%s)" % [finished.map(func(r: Dictionary) -> String: return r.error)])
	var shown := [importer._states.get("add:limited"), importer._states.get("add_set:limited")]
	shown.sort()
	_check(shown == ["done", "reused"], "one button shows Added, the other Already in your project (%s)" % [shown])
	var files := finished.map(func(r: Dictionary) -> String: return r.file)
	_check(files.size() == 2 and files[0] == files[1] and finished.filter(func(r: Dictionary) -> bool: return r.get("reused", false)).size() == 1,
		"running at once on one sound, the second waits and reuses the first's copy (%s)" % [files])
	_check((await _last()).file_queries.size() - queries_before == 1, "it's downloaded once after sign-in, and not for the deleted players")

	# Signed in already, a guest_limit (a key changed mid-request) runs nothing
	# again; nor does a retry that hits the limit again.
	var runs := []
	var limited_work := func() -> Dictionary:
		runs.append(1)
		return {"ok": false, "error_code": "guest_limit", "error": "", "file": ""}
	await importer._run_from(Importer.ACTION_ADD, {"id": "x"}, limited_work, ["x"])
	_check(runs.size() == 1 and sign_in.waiting_count() == 0, "signed in, a guest_limit isn't registered to run again")
	settings.sign_out()
	await importer._run_from(Importer.ACTION_ADD, {"id": "x"}, limited_work, ["x"], "", true)
	_check(runs.size() == 2 and sign_in.waiting_count() == 0, "a retry that hits the limit again isn't registered a second time")
	sign_in.cancel()
	sign_in.queue_free()
	importer.queue_free()
	await _free_screen(screen)


func _test_cancelled() -> void:
	_section("turning the plugin off mid-import")
	var screen := await _screen("guest")
	var client: Client = screen._config._client
	var importer := Importer.new(null, client, client._settings, screen)
	root.add_child(importer)
	var sound := {"id": COINS, "title": "Coins Pickup", "type": "sound_effect"}
	var running := []
	importer._run_from(Importer.ACTION_ADD, sound, importer.import_sound.bind(sound), ["x"])
	running.append(1)
	client.close()
	var deadline := Time.get_ticks_msec() + 5000
	while importer._states.has(Importer.ACTION_ADD + ":" + COINS) and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(not importer._states.has(Importer.ACTION_ADD + ":" + COINS), "an Add in flight ends when the client closes")
	_check(importer._busy_sounds.is_empty() and importer._taken.is_empty(), "and lets go of its sound and file names")
	var after: Dictionary = await importer.import_sound(sound)
	_check(not after.ok and after.error_code == "cancelled", "a new import after close is cancelled too (%s)" % after.error_code)
	importer.queue_free()
	await _free_screen(screen)


func _screen(scenario: String) -> MainScreen:
	var store := FakeStore.new()
	store.set_setting(Settings.BASE_URL, "%s/%s/v1" % [_mock, scenario])
	var settings := Settings.new(store)
	var client := Client.new(settings, "1.0.0")
	root.add_child(client)
	var config := Config.new(client, settings, TEST_DIR.path_join("screen_%s.json" % scenario), "1.0.0")
	var screen := MainScreen.new(config, client, settings)
	root.add_child(screen)
	await config.refresh(true)
	return screen


func _free_screen(screen: MainScreen) -> void:
	var client: Node = screen._config._client
	screen.queue_free()
	client.queue_free()
	await process_frame


func _last() -> Dictionary:
	var store := FakeStore.new()
	store.set_setting(Settings.BASE_URL, _mock)
	var client := Client.new(Settings.new(store), "1.0.0")
	root.add_child(client)
	var response := await client.request_json(HTTPClient.METHOD_GET, "/_mock/last")
	client.queue_free()
	return response.data if response.ok else {}


func _touch(path: String) -> void:
	_write(path, "")


func _write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func _remove_tree(dir: String) -> void:
	var access := DirAccess.open(dir)
	if access == null:
		return
	access.include_hidden = true
	for sub in access.get_directories():
		_remove_tree(dir.path_join(sub))
	for file in access.get_files():
		DirAccess.remove_absolute(dir.path_join(file))
	DirAccess.remove_absolute(dir)


func _section(title: String) -> void:
	print("\n# " + title)


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
		print("  ok    " + what)
	else:
		_failed += 1
		print("  FAIL  " + what)
