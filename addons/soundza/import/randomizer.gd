@tool
extends RefCounted
## A set of takes as one AudioStreamRandomizer, with the same settings
## as soundza's Godot kit export: no repeats,
## a little pitch drift and ±1 dB on effects, none on UI sounds.

## The pitch drift kits give effects.
const SFX_PITCH_VARIATION := 0.05
## Up to ±1 dB per play on effects that drift.
const VOLUME_OFFSET_DB := 1.0


## A randomizer over `streams`. `drift` is false for UI sounds.
static func build(streams: Array[AudioStream], drift: bool) -> AudioStreamRandomizer:
	var randomizer := AudioStreamRandomizer.new()
	randomizer.playback_mode = AudioStreamRandomizer.PLAYBACK_RANDOM_NO_REPEATS
	randomizer.random_pitch = 1.0 + SFX_PITCH_VARIATION if drift else 1.0
	randomizer.random_volume_offset_db = VOLUME_OFFSET_DB if drift else 0.0
	for stream in streams:
		randomizer.add_stream(-1, stream, 1.0)
	return randomizer
