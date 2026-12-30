@tool
extends ConfirmationDialog

signal settings_changed(settings: Dictionary)

var _settings := {}
var _gutters: CheckBox
var _filesystem: CheckBox
var _untracked: CheckBox
var _ignored: CheckBox
var _baseline: OptionButton
var _binary: LineEdit
var _project_root: LineEdit
var _interval: SpinBox


func _init() -> void:
	title = "Git Source Control settings"
	ok_button_text = "Apply"
	min_size = Vector2i(510, 0)
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", 8)
	add_child(content)
	var introduction := Label.new()
	introduction.text = "Git gutter and FileSystem status — Godot 4.8"
	introduction.add_theme_font_size_override("font_size", 18)
	content.add_child(introduction)
	_gutters = CheckBox.new()
	_gutters.text = "Show changed-line indicators in the script gutter"
	content.add_child(_gutters)
	_filesystem = CheckBox.new()
	_filesystem.text = "Show status badges in the FileSystem dock"
	content.add_child(_filesystem)
	_untracked = CheckBox.new()
	_untracked.text = "Show untracked files as added lines (U)"
	content.add_child(_untracked)
	_ignored = CheckBox.new()
	_ignored.text = "Show ignored files as I in the FileSystem"
	content.add_child(_ignored)
	var baseline_label := Label.new()
	baseline_label.text = "Compare editor changes against"
	content.add_child(baseline_label)
	_baseline = OptionButton.new()
	_baseline.add_item("Git index — working changes (VS Code-style)", 0)
	_baseline.add_item("HEAD — both staged and unstaged changes", 1)
	content.add_child(_baseline)
	var binary_label := Label.new()
	binary_label.text = "Git executable"
	content.add_child(binary_label)
	_binary = LineEdit.new()
	_binary.placeholder_text = "git"
	content.add_child(_binary)
	var project_label := Label.new()
	project_label.text = "Project folder (Git repository is discovered automatically)"
	project_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	content.add_child(project_label)
	_project_root = LineEdit.new()
	_project_root.placeholder_text = "res:// — leave empty for this project"
	content.add_child(_project_root)
	var interval_row := HBoxContainer.new()
	var interval_label := Label.new()
	interval_label.text = "Refresh every (seconds)"
	interval_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	interval_row.add_child(interval_label)
	_interval = SpinBox.new()
	_interval.min_value = 0.5
	_interval.max_value = 30.0
	_interval.step = 0.5
	_interval.custom_minimum_size.x = 90.0
	interval_row.add_child(_interval)
	content.add_child(interval_row)
	var help := Label.new()
	help.text = "Install Git and keep it on PATH, or set its full path above. The project can be anywhere inside a Git working tree.\n\nRollback changes only the editor buffer and supports Ctrl+Z. It never runs git reset or git checkout, and never stages or commits files."
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	help.modulate = Color(0.75, 0.78, 0.84, 1.0)
	content.add_child(help)
	confirmed.connect(_on_confirmed)


func configure(settings: Dictionary) -> void:
	_settings = settings.duplicate(true)
	_gutters.button_pressed = bool(settings.get("gutters_enabled", true))
	_filesystem.button_pressed = bool(settings.get("filesystem_enabled", true))
	_untracked.button_pressed = bool(settings.get("show_untracked", true))
	_ignored.button_pressed = bool(settings.get("show_ignored", false))
	_baseline.select(1 if settings.get("baseline", "index") == "head" else 0)
	_binary.text = str(settings.get("git_binary", "git"))
	_project_root.text = str(settings.get("project_root", ""))
	_interval.value = float(settings.get("poll_interval", 2.0))


func popup_settings() -> void:
	reset_size()
	popup_centered()


func _on_confirmed() -> void:
	_settings["gutters_enabled"] = _gutters.button_pressed
	_settings["filesystem_enabled"] = _filesystem.button_pressed
	_settings["show_untracked"] = _untracked.button_pressed
	_settings["show_ignored"] = _ignored.button_pressed
	_settings["baseline"] = "head" if _baseline.selected == 1 else "index"
	_settings["git_binary"] = _binary.text.strip_edges()
	_settings["project_root"] = _project_root.text.strip_edges()
	_settings["poll_interval"] = _interval.value
	settings_changed.emit(_settings.duplicate(true))
