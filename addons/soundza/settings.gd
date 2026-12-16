@tool
extends RefCounted
## The plugin's settings.
##
## Per-user values (API key, install id, base URL) live in a user store, which
## is EditorSettings in the editor: they never go in the project, so a key is
## never committed. Per-project options live in ProjectSettings under soundza/.

## The stored key changed: signed in, signed out, or dropped after the server
## rejected it (the account line listens).
signal key_changed

const DEFAULT_BASE_URL := "https://api.soundza.com/v1"

const API_KEY := "soundza/api_key"
## The key's name from sign-in ("Godot plugin on <machine>"), for the header.
const KEY_NAME := "soundza/key_name"
const INSTALL_ID := "soundza/install_id"
const BASE_URL := "soundza/base_url"

## Project options and their defaults. Registered with set_initial_value, so
## project.godot only gains a line when someone changes one.
const PROJECT_DEFAULTS := {
	# Empty: automatic (import/audio_folder.gd picks it from the project).
	"soundza/audio_folder": "",
	"soundza/music_format": "ogg",
	"soundza/set_volume_from_mix": true,
	"soundza/use_buses": true,
	"soundza/license_file": "SOUNDZA_LICENSE.txt",
}

## EditorSettings, or any object with has_setting/get_setting/set_setting
## (the tests pass an in-memory one).
var _store: Object


func _init(store: Object) -> void:
	_store = store
	if not _store.has_setting(INSTALL_ID) or String(_store.get_setting(INSTALL_ID)).is_empty():
		_store.set_setting(INSTALL_ID, Crypto.new().generate_random_bytes(16).hex_encode())
	if not _store.has_setting(BASE_URL):
		_store.set_setting(BASE_URL, DEFAULT_BASE_URL)
	if not _store.has_setting(API_KEY):
		_store.set_setting(API_KEY, "")
	if not _store.has_setting(KEY_NAME):
		_store.set_setting(KEY_NAME, "")
	if _store is EditorSettings:
		_store.set_initial_value(BASE_URL, DEFAULT_BASE_URL, false)
		_store.set_initial_value(API_KEY, "", false)
		_store.set_initial_value(KEY_NAME, "", false)


## Adds the project options to Project Settings › Soundza, keeping any values
## the project already has.
static func register_project_settings() -> void:
	for key: String in PROJECT_DEFAULTS:
		var default: Variant = PROJECT_DEFAULTS[key]
		if not ProjectSettings.has_setting(key):
			ProjectSettings.set_setting(key, default)
		ProjectSettings.set_initial_value(key, default)
		ProjectSettings.set_as_basic(key, true)
	ProjectSettings.add_property_info({"name": "soundza/audio_folder", "type": TYPE_STRING, "hint": PROPERTY_HINT_DIR})
	ProjectSettings.add_property_info({"name": "soundza/music_format", "type": TYPE_STRING, "hint": PROPERTY_HINT_ENUM, "hint_string": "ogg,wav"})


## The key to send. SOUNDZA_API_KEY in the environment wins over the stored one.
func api_key() -> String:
	var from_env := OS.get_environment("SOUNDZA_API_KEY").strip_edges()
	if not from_env.is_empty():
		return from_env
	return String(_store.get_setting(API_KEY)).strip_edges()


func set_api_key(key: String) -> void:
	_store.set_setting(API_KEY, key.strip_edges())
	_store.set_setting(KEY_NAME, "")
	key_changed.emit()


## Stores the key a sign-in returned, and its name for the header.
func sign_in(key: String, key_name: String) -> void:
	_store.set_setting(API_KEY, key.strip_edges())
	_store.set_setting(KEY_NAME, key_name.strip_edges())
	key_changed.emit()


## Forgets the stored key. It stays on the account (soundza.com/developers/keys
## lists and revokes it); there's no call to revoke a key with itself.
## SOUNDZA_API_KEY can't be dropped from here, so with it set this only clears
## the stored key and the plugin stays signed in.
func sign_out() -> void:
	_store.set_setting(API_KEY, "")
	_store.set_setting(KEY_NAME, "")
	key_changed.emit()


func is_signed_in() -> bool:
	return not api_key().is_empty()


## True when SOUNDZA_API_KEY is set: it wins, and signing out can't remove it.
func key_from_env() -> bool:
	return not OS.get_environment("SOUNDZA_API_KEY").strip_edges().is_empty()


## The signed-in key's name, or "" (a key pasted into Editor Settings has none).
func key_name() -> String:
	if key_from_env():
		return ""
	var value: Variant = _store.get_setting(KEY_NAME) if _store.has_setting(KEY_NAME) else ""
	return value if value is String else ""


## Forgets the stored key after the server rejected `sent_key`, but only if
## that's the key we sent: not when SOUNDZA_API_KEY was used (it can't be
## dropped from here), and not when someone stored a new key mid-request.
func drop_rejected_key(sent_key: String) -> void:
	if not OS.get_environment("SOUNDZA_API_KEY").strip_edges().is_empty():
		return
	if not sent_key.is_empty() and String(_store.get_setting(API_KEY)).strip_edges() == sent_key:
		_store.set_setting(API_KEY, "")
		_store.set_setting(KEY_NAME, "")
		key_changed.emit()


func install_id() -> String:
	return String(_store.get_setting(INSTALL_ID))


## The API's base URL. SOUNDZA_BASE_URL in the environment wins over the
## stored one and is never saved (the tests point the plugin at their mock with
## it); without either, production.
func base_url() -> String:
	var url := OS.get_environment("SOUNDZA_BASE_URL").strip_edges().trim_suffix("/")
	if url.is_empty():
		url = String(_store.get_setting(BASE_URL)).strip_edges().trim_suffix("/")
	return url if not url.is_empty() else DEFAULT_BASE_URL


func project_setting(key: String) -> Variant:
	return ProjectSettings.get_setting(key, PROJECT_DEFAULTS.get(key))
