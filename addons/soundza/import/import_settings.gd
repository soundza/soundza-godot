@tool
extends RefCounted
## Loop settings for a sound's import (format C2), written to its .import file
## before Godot first imports it, so it's imported once, already looping.
## Godot fills in the options left out with their defaults and keeps ours.

const Paths := preload("paths.gd")

## The WAV importer's edit/loop_mode for "Forward".
const WAV_LOOP_FORWARD := 2


## The import options for `path` (a WAV or OGG about to be imported), or {}
## when the defaults are right (a one-shot). `sample_rate` turns a WAV loop
## window from seconds into samples.
static func loop_options(sound: Dictionary, path: String, sample_rate: int) -> Dictionary:
	if not Paths.should_loop(sound):
		return {}
	var start := Paths.loop_start(sound)
	match path.get_extension().to_lower():
		"ogg", "mp3":
			return {"loop": true, "loop_offset": start}
		"wav":
			var options := {"edit/loop_mode": WAV_LOOP_FORWARD, "edit/loop_begin": 0, "edit/loop_end": -1}
			if sample_rate > 0:
				options["edit/loop_begin"] = roundi(start * sample_rate)
				if Paths.has_loop_window(sound):
					options["edit/loop_end"] = roundi(float(Paths.loop_info(sound).end_s) * sample_rate)
			return options
	return {}


## Writes `<path>.import` with `options`. Does nothing when `options` is empty.
static func write(path: String, options: Dictionary) -> Error:
	if options.is_empty():
		return OK
	var importer := ""
	var type := ""
	match path.get_extension().to_lower():
		"ogg":
			importer = "oggvorbisstr"
			type = "AudioStreamOggVorbis"
		"mp3":
			importer = "mp3"
			type = "AudioStreamMP3"
		"wav":
			importer = "wav"
			type = "AudioStreamWAV"
		_:
			return ERR_FILE_UNRECOGNIZED
	var cfg := ConfigFile.new()
	cfg.set_value("remap", "importer", importer)
	cfg.set_value("remap", "type", type)
	for key: String in options:
		cfg.set_value("params", key, options[key])
	return cfg.save(path + ".import")
