@tool
extends EditorPlugin
## Git Source Control — editor-only add-on for Godot 4.8.
## Features in this version:
## 1. Git line indicators and safe, undoable per-hunk rollback in CodeEdit.
## 2. Native FileSystem M/U/D/A/R/C/T/I badges and inherited folder dots.

const GitRepository = preload("res://addons/git_source_control/core/git_repository.gd")
const Settings = preload("res://addons/git_source_control/core/plugin_settings.gd")
const GutterManager = preload("res://addons/git_source_control/ui/gutter_manager.gd")
const FilesystemBadges = preload("res://addons/git_source_control/ui/filesystem_badges.gd")
const SourceControlPanel = preload("res://addons/git_source_control/ui/source_control_panel.gd")
const SettingsDialog = preload("res://addons/git_source_control/ui/settings_dialog.gd")

var _settings: Dictionary = {}
var _repository: RefCounted
var _gutter_manager: Node
var _filesystem_badges: Node
var _panel: VBoxContainer
var _settings_dialog: ConfirmationDialog
var _dock: FileSystemDock


func _enter_tree() -> void:
	_settings = Settings.load_settings()
	_repository = GitRepository.new()
	_repository.start(Settings.repository_settings(_settings))
	_dock = EditorInterface.get_file_system_dock()
	_gutter_manager = GutterManager.new()
	_gutter_manager.name = "GitSourceControlGutters"
	_gutter_manager.gutters_enabled = bool(_settings["gutters_enabled"])
	add_child(_gutter_manager)
	_gutter_manager.setup(_repository)
	_gutter_manager.notice.connect(_show_notice)
	_gutter_manager.status_changed.connect(_on_editor_status_changed)
	_filesystem_badges = FilesystemBadges.new()
	_filesystem_badges.name = "GitSourceControlFileSystem"
	_filesystem_badges.enabled = bool(_settings["filesystem_enabled"])
	add_child(_filesystem_badges)
	if is_instance_valid(_dock):
		_filesystem_badges.setup(_dock)
		_filesystem_badges.set_snapshot(_repository.get_snapshot())
	_panel = SourceControlPanel.new()
	add_control_to_bottom_panel(_panel, "Git")
	_panel.refresh_requested.connect(_on_refresh)
	_panel.settings_requested.connect(_show_settings)
	_panel.quick_setting_changed.connect(_on_quick_setting_changed)
	_panel.set_settings(_settings)
	_settings_dialog = SettingsDialog.new()
	_settings_dialog.settings_changed.connect(_on_settings_changed)
	_panel.add_child(_settings_dialog)
	_settings_dialog.configure(_settings)
	_repository.refreshed.connect(_on_repository_refreshed)
	EditorInterface.get_resource_filesystem().filesystem_changed.connect(_on_filesystem_changed)
	resource_saved.connect(_on_resource_saved)
	add_tool_menu_item("Git Source Control: Refresh", _on_refresh)
	add_tool_menu_item("Git Source Control: Rollback Change at Caret", _on_rollback_at_caret)
	add_tool_menu_item("Git Source Control: Settings…", _show_settings)


func _exit_tree() -> void:
	if is_instance_valid(_filesystem_badges):
		_filesystem_badges.dispose()
	if is_instance_valid(_gutter_manager):
		_gutter_manager.dispose()
	if is_instance_valid(_panel):
		remove_control_from_bottom_panel(_panel)
		_panel.free()
		_panel = null
	if _repository != null:
		_repository.shutdown()
	if is_instance_valid(EditorInterface.get_resource_filesystem()) and EditorInterface.get_resource_filesystem().filesystem_changed.is_connected(_on_filesystem_changed):
		EditorInterface.get_resource_filesystem().filesystem_changed.disconnect(_on_filesystem_changed)
	if resource_saved.is_connected(_on_resource_saved):
		resource_saved.disconnect(_on_resource_saved)
	remove_tool_menu_item("Git Source Control: Refresh")
	remove_tool_menu_item("Git Source Control: Rollback Change at Caret")
	remove_tool_menu_item("Git Source Control: Settings…")


func _process(_delta: float) -> void:
	if _repository != null:
		_repository.poll()


func _get_plugin_name() -> String:
	return "Git Source Control"


func _get_plugin_icon() -> Texture2D:
	return load("res://addons/git_source_control/icons/git.svg")


func _on_repository_refreshed(snapshot: Dictionary) -> void:
	if is_instance_valid(_filesystem_badges):
		_filesystem_badges.set_snapshot(snapshot)
	if is_instance_valid(_panel):
		_panel.set_snapshot(snapshot)


func _on_editor_status_changed(message: String) -> void:
	if is_instance_valid(_panel):
		_panel.set_editor_status(message)


func _on_refresh() -> void:
	if _repository != null:
		_repository.request_refresh(true)
	if is_instance_valid(_gutter_manager):
		_gutter_manager.refresh_all()


func _on_rollback_at_caret() -> void:
	if is_instance_valid(_gutter_manager):
		_gutter_manager.revert_at_caret()


func _show_settings() -> void:
	if is_instance_valid(_settings_dialog):
		_settings_dialog.configure(_settings)
		_settings_dialog.popup_settings()


func _on_settings_changed(settings: Dictionary) -> void:
	_apply_settings(settings)


func _on_quick_setting_changed(key: String, value: bool) -> void:
	var settings := _settings.duplicate(true)
	settings[key] = value
	_apply_settings(settings)


func _apply_settings(input: Dictionary) -> void:
	_settings = Settings.validate(input)
	var error := Settings.save_settings(_settings)
	if error != OK:
		_show_notice("Could not save Git Source Control settings: " + error_string(error), true)
	if _repository != null:
		_repository.configure(Settings.repository_settings(_settings))
	if is_instance_valid(_gutter_manager):
		_gutter_manager.set_gutters_enabled(bool(_settings["gutters_enabled"]))
	if is_instance_valid(_filesystem_badges):
		_filesystem_badges.set_enabled(bool(_settings["filesystem_enabled"]))
	if is_instance_valid(_panel):
		_panel.set_settings(_settings)


func _on_filesystem_changed() -> void:
	if _repository != null:
		_repository.request_refresh()


func _on_resource_saved(_resource: Resource) -> void:
	if _repository != null:
		_repository.request_refresh(true)


func _show_notice(message: String, is_error: bool = false) -> void:
	var severity := EditorToaster.SEVERITY_ERROR if is_error else EditorToaster.SEVERITY_INFO
	EditorInterface.get_editor_toaster().push_toast(message, severity)
