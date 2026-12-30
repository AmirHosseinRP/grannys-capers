@tool
extends RefCounted

const PREFIX := "git_source_control/"
const DEFAULTS := {
	"gutters_enabled": true,
	"filesystem_enabled": true,
	"show_untracked": true,
	"show_ignored": false,
	"baseline": "index",
	"git_binary": "git",
	"project_root": "",
	"poll_interval": 2.0,
}
const PROJECT_KEYS := {
	"gutters_enabled": "gutter/enabled",
	"filesystem_enabled": "filesystem/enabled",
	"show_untracked": "gutter/show_untracked",
	"show_ignored": "filesystem/show_ignored",
	"baseline": "gutter/baseline",
	"git_binary": "git/executable",
	"project_root": "git/project_path",
	"poll_interval": "git/poll_interval_seconds",
}


static func load_settings() -> Dictionary:
	var settings := DEFAULTS.duplicate(true)
	for key in DEFAULTS:
		var project_key: String = PREFIX + PROJECT_KEYS[key]
		if ProjectSettings.has_setting(project_key):
			settings[key] = ProjectSettings.get_setting(project_key)
		else:
			ProjectSettings.set_setting(project_key, DEFAULTS[key])
	return validate(settings)


static func validate(input: Dictionary) -> Dictionary:
	var settings := DEFAULTS.duplicate(true)
	for key in settings:
		if input.has(key):
			settings[key] = input[key]
	settings["gutters_enabled"] = bool(settings["gutters_enabled"])
	settings["filesystem_enabled"] = bool(settings["filesystem_enabled"])
	settings["show_untracked"] = bool(settings["show_untracked"])
	settings["show_ignored"] = bool(settings["show_ignored"])
	settings["baseline"] = str(settings["baseline"])
	if settings["baseline"] not in ["index", "head"]:
		settings["baseline"] = "index"
	settings["git_binary"] = str(settings["git_binary"]).strip_edges()
	if settings["git_binary"].is_empty():
		settings["git_binary"] = "git"
	settings["project_root"] = str(settings["project_root"]).strip_edges()
	settings["poll_interval"] = clampf(float(settings["poll_interval"]), 0.5, 30.0)
	return settings


static func save_settings(input: Dictionary) -> Error:
	var settings := validate(input)
	for key in settings:
		ProjectSettings.set_setting(PREFIX + PROJECT_KEYS[key], settings[key])
	return ProjectSettings.save()


static func repository_settings(settings: Dictionary) -> Dictionary:
	return {
		"project_root": settings.get("project_root", ""),
		"git_binary": settings.get("git_binary", "git"),
		"baseline": settings.get("baseline", "index"),
		"include_ignored": settings.get("show_ignored", false),
		"show_untracked": settings.get("show_untracked", true),
		"poll_interval": settings.get("poll_interval", 2.0),
	}
