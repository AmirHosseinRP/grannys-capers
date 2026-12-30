@tool
extends RefCounted
## One native CodeEdit gutter. All edits go through CodeEdit's own undo stack;
## rollback never writes a file or runs a destructive Git command.

signal notice(message: String, is_error: bool)

const LineDiff = preload("res://addons/git_source_control/core/line_diff.gd")
const GitColors = preload("res://addons/git_source_control/ui/git_colors.gd")
const GUTTER_NAME := "git_source_control"

var path := ""
var code_edit: CodeEdit
var repository: RefCounted
var enabled := true
var original_text := ""
var baseline_loaded := false
var baseline_is_new := false
var baseline_error := ""
var diff: Dictionary = {"hunks": [], "line_markers": {}, "deleted_markers": {}, "truncated": false}

var _gutter_index := -1
var _request_id := 0
var _requested_generation := -1
var _disposed := false
var _dirty := false
var _edit_timer := 0.0
var _dark_theme := true
var _visible_rects: Dictionary = {}
var _hover_line := -1
var _gutter_x := 0.0
var _gutter_width := 14.0
var _selected_hunk := -1
var _hover_button: Button
var _menu: PopupMenu
var _new_file_dialog: ConfirmationDialog
var _new_file_hunk := -1


func setup(editor: CodeEdit, repository_ref: RefCounted, resource_path: String) -> void:
	code_edit = editor
	repository = repository_ref
	path = resource_path
	_dark_theme = EditorInterface.get_editor_theme().get_color("font_color", "Editor").get_luminance() > 0.5
	_gutter_width = maxf(14.0, roundf(14.0 * EditorInterface.get_editor_scale()))
	_gutter_index = _find_gutter()
	if _gutter_index == -1:
		_gutter_index = _line_number_gutter()
		code_edit.add_gutter(_gutter_index)
	code_edit.set_gutter_name(_gutter_index, GUTTER_NAME)
	code_edit.set_gutter_type(_gutter_index, TextEdit.GUTTER_TYPE_CUSTOM)
	code_edit.set_gutter_clickable(_gutter_index, true)
	code_edit.set_gutter_overwritable(_gutter_index, false)
	code_edit.set_gutter_custom_draw(_gutter_index, _draw_line)
	code_edit.set_gutter_width(_gutter_index, int(_gutter_width if enabled else 0))
	code_edit.set_gutter_draw(_gutter_index, enabled)
	code_edit.gutter_clicked.connect(_on_gutter_clicked)
	code_edit.text_changed.connect(_on_text_changed)
	code_edit.gui_input.connect(_on_gui_input)
	code_edit.mouse_exited.connect(_clear_hover)
	code_edit.gutter_added.connect(_on_gutter_layout_changed)
	code_edit.gutter_removed.connect(_on_gutter_layout_changed)
	_create_controls()
	request_baseline()


func tick(delta: float) -> void:
	if _disposed:
		return
	if _dirty:
		_edit_timer += delta
		if _edit_timer >= 0.12:
			_recompute_diff()
	if is_instance_valid(_hover_button) and _hover_button.visible:
		if not is_instance_valid(code_edit) or not code_edit.is_visible_in_tree():
			_clear_hover()


func set_enabled(value: bool) -> void:
	if enabled == value:
		return
	enabled = value
	if not is_instance_valid(code_edit):
		return
	_sync_gutter_index()
	if _gutter_index < 0:
		return
	code_edit.set_gutter_draw(_gutter_index, enabled)
	code_edit.set_gutter_width(_gutter_index, int(_gutter_width if enabled else 0))
	if enabled:
		request_baseline()
	else:
		baseline_loaded = false
		baseline_error = ""
		diff = {"hunks": [], "line_markers": {}, "deleted_markers": {}, "truncated": false}
		_clear_hover()
		code_edit.queue_redraw()


func set_dark_theme(value: bool) -> void:
	if _dark_theme == value:
		return
	_dark_theme = value
	if is_instance_valid(code_edit):
		code_edit.queue_redraw()


func set_path(resource_path: String) -> void:
	if path == resource_path:
		return
	path = resource_path
	original_text = ""
	baseline_loaded = false
	baseline_is_new = false
	baseline_error = ""
	diff = {"hunks": [], "line_markers": {}, "deleted_markers": {}, "truncated": false}
	_clear_hover()
	_request_id += 1
	request_baseline()


func on_repository_refreshed(snapshot: Dictionary) -> void:
	if not enabled:
		return
	if not snapshot.get("available", false):
		baseline_loaded = false
		baseline_error = str(snapshot.get("error", "No Git repository."))
		original_text = ""
		diff = {"hunks": [], "line_markers": {}, "deleted_markers": {}, "truncated": false}
		_clear_hover()
		code_edit.queue_redraw()
		return
	var generation := int(snapshot.get("baseline_generation", 0))
	if generation != _requested_generation or not baseline_loaded:
		request_baseline()


func apply_baseline(request_id: int, result: Dictionary) -> void:
	if _disposed or request_id != _request_id:
		return
	if not result.get("available", false):
		baseline_loaded = false
		baseline_is_new = false
		baseline_error = str(result.get("error", "No Git baseline is available for this file."))
		original_text = ""
		diff = {"hunks": [], "line_markers": {}, "deleted_markers": {}, "truncated": false}
		_clear_hover()
		code_edit.queue_redraw()
		return
	original_text = str(result.get("text", "")).trim_prefix("﻿")
	baseline_loaded = true
	baseline_is_new = bool(result.get("is_new", false))
	baseline_error = ""
	_recompute_diff()


func request_baseline() -> void:
	if _disposed or not enabled or not is_instance_valid(code_edit):
		return
	if path.is_empty():
		apply_baseline(_request_id, {"available": false, "error": "Save this script to compare it with Git."})
		return
	_request_id += 1
	_requested_generation = int(repository.get_snapshot().get("baseline_generation", 0))
	baseline_error = ""
	repository.request_baseline(path, _request_id)


func get_status_text() -> String:
	if not enabled:
		return "Gutter disabled"
	if not baseline_loaded:
		return baseline_error if not baseline_error.is_empty() else "Loading Git baseline…"
	if diff.get("truncated", false):
		return "Large diff: showing a whole-file modified marker"
	var count: int = diff.get("line_markers", {}).size() + diff.get("deleted_markers", {}).size()
	var baseline_name := "HEAD" if repository.baseline == "head" else "Git index"
	if baseline_is_new:
		return "%d changed line%s · no Git baseline" % [count, "" if count == 1 else "s"]
	if count == 0:
		return "No line changes against " + baseline_name
	return "%d changed line%s against %s" % [count, "" if count == 1 else "s", baseline_name]


func revert_at_caret() -> Dictionary:
	if not is_instance_valid(code_edit):
		return {"ok": false, "error": "The editor is no longer open."}
	return revert_hunk_at_line(code_edit.get_caret_line())


func revert_hunk_at_line(line: int) -> Dictionary:
	var hunk_index := _hunk_at_line(line)
	if hunk_index < 0:
		return {"ok": false, "error": "There is no Git change at the caret."}
	return revert_hunk(hunk_index)


func revert_hunk(hunk_index: int) -> Dictionary:
	if not enabled or not baseline_loaded or hunk_index < 0 or hunk_index >= diff.get("hunks", []).size():
		return {"ok": false, "error": "No Git baseline is available for this change."}
	if not is_instance_valid(code_edit):
		return {"ok": false, "error": "The editor is no longer open."}
	var current_raw := code_edit.text
	var had_bom := current_raw.begins_with("﻿")
	var result: Dictionary = LineDiff.rollback(original_text, current_raw.trim_prefix("﻿"), diff["hunks"][hunk_index])
	if not result.get("ok", false):
		_recompute_diff()
		return {"ok": false, "error": str(result.get("error", "This change has moved; no text was changed."))}
	var restored := str(result.get("text", ""))
	if had_bom:
		restored = "﻿" + restored
	var caret_line := code_edit.get_caret_line()
	var caret_column := code_edit.get_caret_column()
	var vertical_scroll := code_edit.scroll_vertical
	code_edit.begin_complex_operation()
	code_edit.remove_secondary_carets()
	code_edit.select(0, 0, code_edit.get_line_count() - 1, code_edit.get_line(code_edit.get_line_count() - 1).length())
	if restored.is_empty():
		code_edit.delete_selection()
	else:
		code_edit.insert_text_at_caret(restored)
	code_edit.deselect()
	var last_line := code_edit.get_line_count() - 1
	code_edit.set_caret_line(clampi(caret_line, 0, last_line), false)
	code_edit.set_caret_column(clampi(caret_column, 0, code_edit.get_line(code_edit.get_caret_line()).length()), false)
	code_edit.scroll_vertical = vertical_scroll
	code_edit.end_complex_operation()
	_clear_hover()
	_recompute_diff()
	var message := "Rolled back the change. Press Ctrl+Z to undo."
	notice.emit(message, false)
	return {"ok": true, "error": "", "message": message}


func dispose() -> void:
	if _disposed:
		return
	_disposed = true
	_request_id += 1
	if is_instance_valid(_hover_button):
		_hover_button.queue_free()
	if is_instance_valid(_menu):
		_menu.queue_free()
	if is_instance_valid(_new_file_dialog):
		_new_file_dialog.queue_free()
	if is_instance_valid(code_edit):
		if code_edit.gutter_clicked.is_connected(_on_gutter_clicked):
			code_edit.gutter_clicked.disconnect(_on_gutter_clicked)
		if code_edit.text_changed.is_connected(_on_text_changed):
			code_edit.text_changed.disconnect(_on_text_changed)
		if code_edit.gui_input.is_connected(_on_gui_input):
			code_edit.gui_input.disconnect(_on_gui_input)
		if code_edit.mouse_exited.is_connected(_clear_hover):
			code_edit.mouse_exited.disconnect(_clear_hover)
		if code_edit.gutter_added.is_connected(_on_gutter_layout_changed):
			code_edit.gutter_added.disconnect(_on_gutter_layout_changed)
		if code_edit.gutter_removed.is_connected(_on_gutter_layout_changed):
			code_edit.gutter_removed.disconnect(_on_gutter_layout_changed)
		var gutter := _find_gutter()
		if gutter != -1:
			code_edit.set_gutter_custom_draw(gutter, Callable())
			code_edit.remove_gutter(gutter)
			code_edit.queue_redraw()


func _create_controls() -> void:
	_menu = PopupMenu.new()
	_menu.name = "GitSourceControlRollbackMenu"
	_menu.add_item("Rollback this change", 0)
	_menu.id_pressed.connect(_on_menu_pressed)
	_menu.popup_hide.connect(_on_menu_hidden)
	code_edit.add_child(_menu)
	_hover_button = Button.new()
	_hover_button.name = "GitSourceControlRollbackButton"
	_hover_button.flat = true
	_hover_button.focus_mode = Control.FOCUS_NONE
	_hover_button.z_index = 1
	_hover_button.icon = EditorInterface.get_editor_theme().get_icon("Reload", "EditorIcons")
	_hover_button.expand_icon = true
	_hover_button.custom_minimum_size = Vector2(_gutter_width, _gutter_width)
	_hover_button.add_theme_constant_override("icon_max_width", 12)
	_hover_button.tooltip_text = "Rollback this Git change (Ctrl+Z to undo)"
	_hover_button.pressed.connect(_on_hover_button_pressed)
	_hover_button.mouse_exited.connect(_on_hover_button_exited)
	_hover_button.hide()
	code_edit.add_child(_hover_button)
	_new_file_dialog = ConfirmationDialog.new()
	_new_file_dialog.name = "GitSourceControlNewFileRollback"
	_new_file_dialog.title = "No Git baseline"
	_new_file_dialog.dialog_text = "This file is untracked and has no Git baseline.\n\nRemove these added lines from the editor buffer?\nThe file on disk will not be deleted. You can undo with Ctrl+Z."
	_new_file_dialog.ok_button_text = "Remove added lines"
	_new_file_dialog.confirmed.connect(_confirm_new_file_revert)
	code_edit.add_child(_new_file_dialog)


func _recompute_diff() -> void:
	_dirty = false
	_edit_timer = 0.0
	if not enabled or not baseline_loaded or not is_instance_valid(code_edit):
		code_edit.queue_redraw()
		return
	diff = LineDiff.diff(original_text, code_edit.text.trim_prefix("﻿"))
	_clear_hover()
	code_edit.queue_redraw()


func _draw_line(line: int, _gutter: int, rect: Rect2) -> void:
	if not is_instance_valid(code_edit) or not enabled:
		return
	_visible_rects[line] = rect
	_gutter_x = rect.position.x
	if rect.size.x > 0.0:
		_gutter_width = rect.size.x
	var canvas: RID = code_edit.get_canvas_item()
	var scale_factor := EditorInterface.get_editor_scale()
	var marker: Dictionary = diff.get("line_markers", {}).get(line, {})
	if not marker.is_empty():
		var color := GitColors.color_for(str(marker.get("kind", "modified")), _dark_theme)
		var strip_width := maxf(2.0, 3.0 * scale_factor)
		RenderingServer.canvas_item_add_rect(canvas, Rect2(rect.position.x + 2.0 * scale_factor, rect.position.y, strip_width, rect.size.y), color)
	if diff.get("deleted_markers", {}).has(line):
		var color := GitColors.color_for("deleted", _dark_theme)
		var x := rect.position.x + 2.0 * scale_factor
		var y := rect.position.y + 2.0 * scale_factor
		var triangle := PackedVector2Array([Vector2(x, y), Vector2(x + 8.0 * scale_factor, y), Vector2(x + 4.0 * scale_factor, y + 5.0 * scale_factor)])
		RenderingServer.canvas_item_add_polygon(canvas, triangle, PackedColorArray([color]))
	if _hover_line == line:
		_draw_rollback_icon(canvas, rect, scale_factor)


func _draw_rollback_icon(canvas: RID, rect: Rect2, scale_factor: float) -> void:
	# Draw into the native gutter canvas as well as showing the hit-area Button.
	# This keeps the arrow visible above CodeEdit's own text canvas in 4.8.
	var color := code_edit.get_theme_color("font_color")
	var icon_size := Vector2(12.0, 12.0) * scale_factor
	var position := Vector2(rect.position.x + 3.0 * scale_factor, rect.position.y + (rect.size.y - icon_size.y) * 0.5)
	if is_instance_valid(_hover_button) and _hover_button.icon != null:
		RenderingServer.canvas_item_add_texture_rect(canvas, Rect2(position, icon_size), _hover_button.icon.get_rid(), false, color)
		return
	var center := position + icon_size * 0.5
	var curve := PackedVector2Array([
		center + Vector2(-4.0, 1.0) * scale_factor,
		center + Vector2(-1.0, -3.0) * scale_factor,
		center + Vector2(3.0, -2.0) * scale_factor,
		center + Vector2(4.0, 2.0) * scale_factor,
		center + Vector2(2.0, 4.0) * scale_factor,
	])
	RenderingServer.canvas_item_add_polyline(canvas, curve, PackedColorArray([color]), 1.5 * scale_factor, true)
	var arrow := PackedVector2Array([
		center + Vector2(-5.0, -1.0) * scale_factor,
		center + Vector2(-4.0, 2.0) * scale_factor,
		center + Vector2(-1.0, 1.0) * scale_factor,
	])
	RenderingServer.canvas_item_add_polyline(canvas, arrow, PackedColorArray([color]), 1.5 * scale_factor, true)


func _on_text_changed() -> void:
	_dirty = true
	_edit_timer = 0.0
	_clear_hover()


func _on_gui_input(event: InputEvent) -> void:
	if not enabled or not is_instance_valid(code_edit):
		return
	if event is InputEventMouseMotion:
		var position: Vector2 = event.position
		var line_position := code_edit.get_line_column_at_pos(Vector2i(position), true, false)
		var line := line_position.y
		var rect: Rect2 = _visible_rects.get(line, Rect2())
		if rect.size.x > 0.0 and position.x >= rect.position.x and position.x <= rect.end.x and position.y >= rect.position.y and position.y <= rect.end.y and _hunk_at_line(line) >= 0:
			_show_hover(line)
		elif not _mouse_over_hover_button() and not _menu.visible:
			_clear_hover()
	elif event is InputEventMouseButton:
		_clear_hover()


func _show_hover(line: int) -> void:
	if not is_instance_valid(_hover_button) or not is_instance_valid(code_edit):
		return
	var rect: Rect2 = _visible_rects.get(line, Rect2())
	if rect.size.x <= 0.0:
		return
	_hover_line = line
	_hover_button.position = Vector2(rect.position.x, rect.position.y + 1.0)
	_hover_button.size = Vector2(maxf(_gutter_width, rect.size.x), maxf(14.0, rect.size.y - 2.0))
	_hover_button.tooltip_text = "Remove added lines (no Git baseline; Ctrl+Z to undo)" if baseline_is_new else "Rollback this change to " + ("HEAD" if repository.baseline == "head" else "Git index") + " (Ctrl+Z to undo)"
	_hover_button.show()
	_hover_button.move_to_front()
	code_edit.queue_redraw()


func _clear_hover() -> void:
	_hover_line = -1
	if is_instance_valid(_hover_button) and (not is_instance_valid(_menu) or not _menu.visible):
		_hover_button.hide()
	if is_instance_valid(code_edit):
		code_edit.queue_redraw()


func _on_hover_button_exited() -> void:
	if not is_instance_valid(_menu) or not _menu.visible:
		_clear_hover()


func _mouse_over_hover_button() -> bool:
	if not is_instance_valid(_hover_button) or not _hover_button.visible or not is_instance_valid(code_edit):
		return false
	return _hover_button.get_rect().has_point(code_edit.get_local_mouse_position())


func _on_hover_button_pressed() -> void:
	var line := _hover_line if _hover_line >= 0 else code_edit.get_caret_line()
	var hunk_index := _hunk_at_line(line)
	if hunk_index >= 0:
		_open_rollback_menu(hunk_index)


func _on_gutter_clicked(line: int, gutter: int) -> void:
	if not enabled or gutter != _find_gutter():
		return
	var hunk_index := _hunk_at_line(line)
	if hunk_index >= 0:
		_show_hover(line)
		_open_rollback_menu(hunk_index)


func _open_rollback_menu(hunk_index: int) -> void:
	if hunk_index < 0 or hunk_index >= diff.get("hunks", []).size() or not is_instance_valid(_menu):
		return
	_selected_hunk = hunk_index
	var hunk: Dictionary = diff["hunks"][hunk_index]
	var kind := str(hunk.get("kind", "modified"))
	var new_count := int(hunk.get("new_count", 0))
	var old_count := int(hunk.get("old_count", 0))
	var label := "Rollback this change"
	if baseline_is_new:
		label = "Remove added lines (no Git baseline)"
	elif kind == "deleted":
		label = "Restore %d deleted line%s" % [old_count, "" if old_count == 1 else "s"]
	elif kind == "added":
		label = "Rollback %d added line%s" % [new_count, "" if new_count == 1 else "s"]
	else:
		label = "Rollback this change to " + ("HEAD" if repository.baseline == "head" else "Git index")
	_menu.set_item_text(0, label)
	_menu.reset_size()
	var position := code_edit.get_screen_position() + Vector2(_gutter_x, 0.0)
	if is_instance_valid(_hover_button) and _hover_button.visible:
		position.y = _hover_button.get_screen_position().y + _hover_button.size.y
	else:
		var line := int(hunk.get("new_start", 0))
		position.y += float(code_edit.get_pos_at_line_column(line, 0).y + code_edit.get_line_height())
	_menu.position = Vector2i(position)
	_menu.popup()


func _on_menu_pressed(id: int) -> void:
	if id != 0 or _selected_hunk < 0:
		return
	if baseline_is_new and is_instance_valid(_new_file_dialog):
		_new_file_hunk = _selected_hunk
		_new_file_dialog.popup_centered()
	else:
		revert_hunk(_selected_hunk)


func _confirm_new_file_revert() -> void:
	if _new_file_hunk >= 0:
		revert_hunk(_new_file_hunk)
	_new_file_hunk = -1


func _on_menu_hidden() -> void:
	_selected_hunk = -1
	if not _mouse_over_hover_button():
		_clear_hover()


func _hunk_at_line(line: int) -> int:
	if line < 0 or not enabled or not baseline_loaded:
		return -1
	var marker: Dictionary = diff.get("line_markers", {}).get(line, {})
	if not marker.is_empty():
		return int(marker.get("hunk", -1))
	if diff.get("deleted_markers", {}).has(line):
		return int(diff["deleted_markers"][line])
	return -1


func _on_gutter_layout_changed(_gutter: int) -> void:
	_sync_gutter_index.call_deferred()


func _sync_gutter_index() -> void:
	if _disposed or not is_instance_valid(code_edit):
		return
	var index := _find_gutter()
	if index == -1 and enabled:
		_gutter_index = _line_number_gutter()
		code_edit.add_gutter(_gutter_index)
		code_edit.set_gutter_name(_gutter_index, GUTTER_NAME)
		code_edit.set_gutter_type(_gutter_index, TextEdit.GUTTER_TYPE_CUSTOM)
		code_edit.set_gutter_clickable(_gutter_index, true)
		code_edit.set_gutter_overwritable(_gutter_index, false)
		code_edit.set_gutter_custom_draw(_gutter_index, _draw_line)
		code_edit.set_gutter_width(_gutter_index, int(_gutter_width))
		code_edit.set_gutter_draw(_gutter_index, true)
	else:
		_gutter_index = index


func _find_gutter() -> int:
	for index in range(code_edit.get_gutter_count()):
		if code_edit.get_gutter_name(index) == GUTTER_NAME:
			return index
	return -1


func _line_number_gutter() -> int:
	for index in range(code_edit.get_gutter_count()):
		if code_edit.get_gutter_name(index) == "line_numbers":
			return index
	return 0
