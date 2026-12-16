@tool
extends RefCounted
## Guesses a search from a name: a node's ("JumpSound" -> "jump") or an audio
## file's ("coin_pickup_02.wav" -> "coin pickup").
##
## Splits CamelCase, snake_case, kebab-case and numbers, drops the words that
## only say "this is audio" (Sound, Sfx, Player, Audio…), and keeps the rest
## in order, lowercased. "Stream" is dropped only after "Audio"
## (AudioStreamPlayer), since a stream is also something you can hear.

## Words that say what kind of node or file it is, not what it sounds like.
const NOISE := [
	"audio", "player", "sound", "sounds", "sfx", "snd", "fx", "se",
	"node", "effect", "effects", "asp", "wav", "ogg", "mp3", "2d", "3d",
]
## Short names people use, with what to search for instead.
const SYNONYMS := {"bgm": "music", "amb": "ambience"}
## Parent names that say where a player is, not what it sounds like: a
## default-named player under one of these gets no guess ("Main", "Level1").
const PLACES := ["main", "level", "world", "game", "root", "scene", "stage", "map"]
## Words that say a name in code is about a sound (`jump_sound`, `HitSfx`),
## for the script editor's right-click. "Player" isn't one: it's usually the
## character.
const AUDIO_WORDS := ["sound", "sounds", "sfx", "snd", "audio", "music", "bgm", "amb", "ambience", "jingle"]

static var _camel: RegEx
static var _acronym: RegEx
static var _letter_digit: RegEx
static var _digit_letter: RegEx


## The search for a node called `node_name`. When the name is only noise
## ("AudioStreamPlayer2D"), uses `parent_name` the same way ("Door"), unless
## the parent is named after its class ("Node2D") or a place ("Level1").
## "" when neither helps.
static func for_node(node_name: String, parent_name := "") -> String:
	var query := from_name(node_name)
	if query.is_empty() and not parent_name.is_empty() and not ClassDB.class_exists(parent_name):
		query = from_name(parent_name)
		if query in PLACES:
			query = ""
	return query


## Whether `text` (a word in code) names a sound: one of its words is in
## AUDIO_WORDS. "jump_sound" and "$JumpSound" do; "velocity" doesn't.
static func names_a_sound(text: String) -> bool:
	for word in split_words(text):
		if word.to_lower() in AUDIO_WORDS:
			return true
	return false


## The search for an audio file at `path` (the file name without extension).
static func for_file(path: String) -> String:
	return from_name(path.get_file().get_basename())


## The words in `text`, without the noise, lowercased and space-separated.
static func from_name(text: String) -> String:
	var words := PackedStringArray()
	var previous := ""
	for word in split_words(text):
		var lower := word.to_lower()
		var after_audio := previous == "audio"
		previous = lower
		if lower in NOISE or lower.is_valid_int() or (lower == "stream" and after_audio):
			continue
		lower = SYNONYMS.get(lower, lower)
		if not lower in words:
			words.append(lower)
	return " ".join(words)


## "UIClickSound_02" -> ["UI", "Click", "Sound", "02"]. "Player2D" keeps
## "2D" as one word so it can be dropped as noise.
static func split_words(text: String) -> PackedStringArray:
	if _camel == null:
		_camel = RegEx.create_from_string("([a-z])([A-Z])")
		_acronym = RegEx.create_from_string("([A-Z]+)([A-Z][a-z])")
		_letter_digit = RegEx.create_from_string("([A-Za-z])(\\d)")
		# "2D" and "3D" stay whole; "2Down" splits.
		_digit_letter = RegEx.create_from_string("(\\d)([A-CE-Za-z]|D[a-z])")
	var spaced := text
	for separator in ["_", "-", ".", "(", ")", "[", "]"]:
		spaced = spaced.replace(separator, " ")
	spaced = _camel.sub(spaced, "$1 $2", true)
	spaced = _acronym.sub(spaced, "$1 $2", true)
	spaced = _letter_digit.sub(spaced, "$1 $2", true)
	spaced = _digit_letter.sub(spaced, "$1 $2", true)
	return spaced.split(" ", false)
