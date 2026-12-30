@tool
extends VBoxContainer
## A deliberately small Source Control panel: status, legend, and the options
## needed by the two requested features. Staging/commit UI is future work.

signal refresh_requested
signal settings_requested
signal quick_setting_changed(key: String, value: bool)

const GitColors = preload("res://addons/git_source_control/ui/git_colors.gd")
const SettingsDialog = preload("res://addons/git_source_control/ui/settings_dialog.gd")

var _branch_label: Label
var _status_label: Label
var _details_label: Label
var _gutter_toggle: CheckBox
var _filesystem_toggle: CheckBox
var _settings := {}
var _snapshot: Dictionary = {}
var _editor_status := "Open a saved script to see Git line changes."
var _updating_toggles := false


func _ready() -> void:
	name = "GitSourceControlPanel"
	add_theme_constant_override("separation", 6)
	custom_minimum_size = Vector2(0, 108)
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 6)
	var branch_icon := TextureRect.new()
	branch_icon.texture = load("res://addons/git_source_control/icons/git.svg")
	branch_icon.custom_minimum_size = Vector2(18, 18)
	branch_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	branch_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	header.add_child(branch_icon)
	_branch_label = Label.new()
	_branch_label.text = "Git Source Control"
	_branch_label.add_theme_font_size_override("font_size", 16)
	_branch_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(_branch_label)
	var refresh := Button.new()
	refresh.text = "Refresh"
	refresh.tooltip_text = "Refresh Git status and all open editor gutters"
	refresh.icon = EditorInterface.get_editor_theme().get_icon("Reload", "EditorIcons")
	refresh.pressed.connect(_on_refresh_pressed)
	header.add_child(refresh)
	var settings_button := Button.new()
	settings_button.text = "Settings"
	settings_button.tooltip_text = "Git Source Control settings"
	settings_button.icon = EditorInterface.get_editor_theme().get_icon("Tools", "EditorIcons")
	settings_button.pressed.connect(_on_settings_pressed)
	header.add_child(settings_button)
	add_child(header)
	_status_label = Label.new()
	_status_label.text = "Looking for a Git repository…"
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_status_label)
	_details_label = Label.new()
	_details_label.text = _editor_status
	_details_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_details_label.modulate = Color(0.74, 0.78, 0.85, 1.0)
	add_child(_details_label)
	var options := HBoxContainer.new()
	options.add_theme_constant_override("separation", 14)
	_gutter_toggle = CheckBox.new()
	_gutter_toggle.text = "Gutter indicators"
	_gutter_toggle.toggled.connect(_on_gutter_toggled)
	options.add_child(_gutter_toggle)
	_filesystem_toggle = CheckBox.new()
	_filesystem_toggle.text = "FileSystem badges"
	_filesystem_toggle.toggled.connect(_on_filesystem_toggled)
	options.add_child(_filesystem_toggle)
	var legend := RichTextLabel.new()
	legend.bbcode_enabled = true
	legend.fit_content = true
	legend.scroll_active = false
	legend.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	legend.text = _legend_text()
	options.add_child(legend)
	add_child(options)


func set_settings(settings: Dictionary) -> void:
	_settings = settings.duplicate(true)
	if not is_node_ready():
		return
	_updating_toggles = true
	_gutter_toggle.button_pressed = bool(settings.get("gutters_enabled", true))
	_filesystem_toggle.button_pressed = bool(settings.get("filesystem_enabled", true))
	_updating_toggles = false
	_update_labels()


func set_snapshot(snapshot: Dictionary) -> void:
	_snapshot = snapshot
	_update_labels()


func set_editor_status(message: String) -> void:
	_editor_status = message
	if is_instance_valid(_details_label):
		_details_label.text = _editor_status


func _update_labels() -> void:
	if not is_instance_valid(_status_label):
		return
	if not _snapshot.get("available", false):
		_branch_label.text = "Git Source Control"
		_status_label.text = str(_snapshot.get("error", "Looking for a Git repository…"))
		_status_label.modulate = Color(0.95, 0.72, 0.43, 1.0)
	else:
		var branch := str(_snapshot.get("branch", ""))
		if branch.is_empty():
			branch = "detached HEAD" if _snapshot.get("detached", false) else "unknown branch"
		_branch_label.text = "Git · " + branch
		var count := int(_snapshot.get("changed_count", 0))
		var branch_extra := ""
		if int(_snapshot.get("ahead", 0)) > 0:
			branch_extra += " · ↑%d" % int(_snapshot["ahead"])
		if int(_snapshot.get("behind", 0)) > 0:
			branch_extra += " · ↓%d" % int(_snapshot["behind"])
		_status_label.text = "%d changed file%s%s · %s baseline" % [count, "" if count == 1 else "s", branch_extra, "HEAD" if _snapshot.get("baseline") == "head" else "Git index"]
		_status_label.modulate = Color(1, 1, 1, 1)
	_details_label.text = _editor_status


func _legend_text() -> String:
	var dark := EditorInterface.get_editor_theme().get_color("font_color", "Editor").get_luminance() > 0.5
	var added := GitColors.color_for("added", dark).to_html(false)
	var modified := GitColors.color_for("modified", dark).to_html(false)
	var deleted := GitColors.color_for("deleted", dark).to_html(false)
	var untracked := GitColors.color_for("untracked", dark).to_html(false)
	var conflict := GitColors.color_for("conflict", dark).to_html(false)
	return "[color=#%s]A[/color] Added  [color=#%s]M[/color] Modified  [color=#%s]D[/color] Deleted  [color=#%s]U[/color] Untracked  [color=#%s]C[/color] Conflict" % [added, modified, deleted, untracked, conflict]


func _on_refresh_pressed() -> void:
	refresh_requested.emit()


func _on_settings_pressed() -> void:
	settings_requested.emit()


func _on_gutter_toggled(value: bool) -> void:
	if not _updating_toggles:
		quick_setting_changed.emit("gutters_enabled", value)


func _on_filesystem_toggled(value: bool) -> void:
	if not _updating_toggles:
		quick_setting_changed.emit("filesystem_enabled", value)
