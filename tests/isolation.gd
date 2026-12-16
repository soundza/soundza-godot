@tool
extends RefCounted
## Test only. The editor checks write Soundza's editor settings (the key, the
## dock options, project metadata) and files in user://. They must never do
## that in the developer's own Godot config, so tests/run.sh and
## tests/isolated.sh run them with a throwaway HOME and XDG dirs and set
## SOUNDZA_TEST_HOME to that throwaway root. Every check calls refuse() first
## and stops when it returns true.
##
## The checks point the plugin at the mock with SOUNDZA_BASE_URL, which is
## never saved, rather than with the soundza/base_url setting.


## True, after printing why, when the editor's config or data dir isn't inside
## SOUNDZA_TEST_HOME. `check` names the check in the message.
static func refuse(check: String) -> bool:
	var problem := _problem()
	if problem.is_empty():
		return false
	printerr("%s: not running: %s. Run it through tests/run.sh, or by hand through tests/isolated.sh." % [check, problem])
	print("%s FAILED" % check)
	return true


static func _problem() -> String:
	var root := OS.get_environment("SOUNDZA_TEST_HOME").simplify_path()
	if root.is_empty() or not root.is_absolute_path():
		return "SOUNDZA_TEST_HOME isn't set"
	var paths := EditorInterface.get_editor_paths()
	for dir: String in [paths.get_config_dir(), paths.get_data_dir(), OS.get_user_data_dir()]:
		var path := dir.simplify_path()
		if path != root and not path.begins_with(root + "/"):
			return "%s isn't inside SOUNDZA_TEST_HOME (%s), so this would change your own Godot settings" % [path, root]
	return ""
