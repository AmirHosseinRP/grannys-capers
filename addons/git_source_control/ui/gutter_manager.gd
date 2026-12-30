@tool
extends Node
## Tracks every open CodeEdit, including script-editor tabs and native shader editors.

signal status_changed(message: String)
signal notice(message: String, is_error: bool)

const Session = preload("res://addons/git_source_control/ui/gutter_session.gd")

var repository: RefCounted
var gutters_enabled := true
var _script_editor: ScriptEditor
var _sessions: Dictionary = {}
var _known_paths: Dictionary = {}
var _scan_timer := 0.0
var _dark_theme := true
var _disposed := false


func setup(repository_ref: RefCounted) -> void:
	repository = repository_ref
	_dark_theme = EditorInterface.get_editor_theme().get_color("font_color", "Editor").get_luminance() > 0.5
	_script_editor = EditorInterface.get_script_editor()
	repository.refreshed.connect(_on_repository_refreshed)
	repository.baseline_ready.connect(_on_baseline_ready)
	if not _script_editor.editor_script_changed.is_connected(_on_script_changed):
		_script_editor.editor_script_changed.connect(_on_script_changed)
		_script_editor.script_close.connect(_on_script_closed)
	_scan_editors()


func set_gutters_enabled(value: bool) -> void:
	gutters_enabled = value
	for session in _sessions.values():
		session.set_enabled(value)
	_emit_status()


func set_baseline() -> void:
	for session in _sessions.values():
		session.baseline_loaded = false
		session.request_baseline()
	_emit_status()


func refresh_all() -> void:
	if repository != null:
		repository.request_refresh(true)
	_scan_timer = 0.0


func revert_at_caret() -> void:
	var editor := _current_code_edit()
	if editor == null:
		notice.emit("Open a saved script in the script editor first.", true)
		return
	var key := editor.get_instance_id()
	if not _sessions.has(key):
		notice.emit("There is no Git gutter for this editor.", true)
		return
	var result: Dictionary = _sessions[key].revert_at_caret()
	if not result.get("ok", false):
		notice.emit(str(result.get("error", "Could not roll back this change.")), true)
	_emit_status()


func _process(delta: float) -> void:
	if _disposed:
		return
	_scan_timer += delta
	if _scan_timer >= 0.3:
		_scan_timer = 0.0
		_scan_editors()
	for session in _sessions.values():
		session.tick(delta)


func _scan_editors() -> void:
	if not is_instance_valid(_script_editor):
		return
	var open_editors: Array = _script_editor.get_open_script_editors()
	var active_ids: Dictionary = {}
	var script_editors: Array = []
	for editor in open_editors:
		if not is_instance_valid(editor):
			continue
		var base: Control = editor.get_base_editor()
		if not base is CodeEdit:
			continue
		if editor.get_class() == "ScriptTextEditor":
			script_editors.append(editor)
		var resource_path := _editor_resource_path(editor)
		if resource_path.is_empty():
			continue
		_attach(base, resource_path)
		active_ids[base.get_instance_id()] = true
	# Some Godot builds expose the script resource only through the ordered
	# open-script list, not as a ScriptEditorBase property.
	var scripts: Array = _script_editor.get_open_scripts()
	if script_editors.size() == scripts.size():
		for index in range(scripts.size()):
			var editor = script_editors[index]
			var base: Control = editor.get_base_editor()
			if not base is CodeEdit:
				continue
			var resource_path := _resource_path(scripts[index])
			if not resource_path.is_empty():
				_attach(base, resource_path)
				active_ids[base.get_instance_id()] = true
	# Godot 4.8's Shader Editor is a separate EditorDock. Its ShaderTextEditor
	# derives from ScriptEditorBase but is absent from get_open_script_editors(),
	# so discover it independently while keeping the GDScript mapping above intact.
	for value in _shader_editors():
		var shader_editor: ScriptEditorBase = value as ScriptEditorBase
		var shader_base: Control = shader_editor.get_base_editor()
		if not shader_base is CodeEdit:
			continue
		var shader_path: String = _editor_resource_path(shader_editor)
		if not shader_path.is_empty():
			_attach(shader_base, shader_path)
			active_ids[shader_base.get_instance_id()] = true
	var dark_theme := EditorInterface.get_editor_theme().get_color("font_color", "Editor").get_luminance() > 0.5
	if dark_theme != _dark_theme:
		_dark_theme = dark_theme
		for session in _sessions.values():
			session.set_dark_theme(dark_theme)
	var to_remove: Array = []
	for key in _sessions:
		var session = _sessions[key]
		if not is_instance_valid(session.code_edit) or not active_ids.has(key):
			session.dispose()
			_known_paths.erase(key)
			to_remove.append(key)
	for key in to_remove:
		_sessions.erase(key)
	_emit_status()


func _attach(editor: CodeEdit, resource_path: String) -> void:
	var key := editor.get_instance_id()
	_known_paths[key] = resource_path
	if _sessions.has(key):
		_sessions[key].set_path(resource_path)
		_sessions[key].set_enabled(gutters_enabled)
		return
	var session := Session.new()
	session.enabled = gutters_enabled
	session.notice.connect(_on_notice)
	session.setup(editor, repository, resource_path)
	_sessions[key] = session


func _editor_resource_path(editor: ScriptEditorBase) -> String:
	var base := editor.get_base_editor()
	var key := base.get_instance_id() if is_instance_valid(base) else 0
	if _known_paths.has(key) and FileAccess.file_exists(str(_known_paths[key])):
		return str(_known_paths[key])
	var properties := editor.get_property_list()
	for property_name in ["script", "shader", "text_file", "edited_resource"]:
		for property in properties:
			if property.name == property_name:
				var value: Variant = editor.get(property_name)
				if value is Resource:
					var resource_path := _resource_path(value)
					if not resource_path.is_empty():
						_known_paths[key] = resource_path
						return resource_path
	# The current script is public API and also covers the active tab.
	if editor == _script_editor.get_current_editor():
		var current_path := _resource_path(_script_editor.get_current_script())
		if not current_path.is_empty():
			_known_paths[key] = current_path
			return current_path
		var inspected: Variant = EditorInterface.get_inspector().get_edited_object()
		if inspected is Resource:
			var inspected_path := _resource_path(inspected)
			if not inspected_path.is_empty() and _name_matches_editor(inspected_path, editor):
				_known_paths[key] = inspected_path
				return inspected_path
	# Shader and text-file editors do not expose their edited resource through
	# the public ScriptEditorBase API. Resolve their tab basename once and cache
	# the result; prefer an exact buffer/disk match when names are duplicated.
	var guessed_path := _path_from_editor_name(editor, base)
	if not guessed_path.is_empty():
		_known_paths[key] = guessed_path
	return guessed_path


func _name_matches_editor(resource_path: String, editor: ScriptEditorBase) -> bool:
	return resource_path.get_file().replace(".", "_") == str(editor.name)


func _path_from_editor_name(editor: ScriptEditorBase, base: Control) -> String:
	if not is_instance_valid(base):
		return ""
	var candidates: Array[String] = []
	_collect_path_candidates(EditorInterface.get_resource_filesystem().get_filesystem(), str(editor.name), candidates)
	if candidates.size() == 1:
		return candidates[0]
	if candidates.is_empty():
		return ""
	var current_text: String = base.text.replace("\r\n", "\n").replace("\r", "\n")
	var matching: Array[String] = []
	for candidate in candidates:
		var disk_text := FileAccess.get_file_as_string(candidate).replace("\r\n", "\n").replace("\r", "\n")
		if disk_text == current_text:
			matching.append(candidate)
	return matching[0] if matching.size() == 1 else ""


func _collect_path_candidates(directory: EditorFileSystemDirectory, editor_name: String, result: Array[String]) -> void:
	if directory == null:
		return
	for index in range(directory.get_file_count()):
		var candidate := str(directory.get_file_path(index))
		if candidate.get_file().replace(".", "_") == editor_name and candidate.begins_with("res://"):
			result.append(candidate)
	for index in range(directory.get_subdir_count()):
		_collect_path_candidates(directory.get_subdir(index), editor_name, result)


func _shader_editors() -> Array:
	var result: Array = []
	var search_root: Node = EditorInterface.get_dock_by_name("Shader Editor")
	if not is_instance_valid(search_root):
		search_root = EditorInterface.get_base_control()
	if not is_instance_valid(search_root):
		return result
	for node in search_root.find_children("*", "ShaderTextEditor", true, false):
		if node is ScriptEditorBase:
			result.append(node)
	return result


func _current_code_edit() -> CodeEdit:
	# The native Shader Editor dock and the Script main screen can be visible
	# together. Honor the focused visible CodeEdit, including shader sessions.
	var base_control: Control = EditorInterface.get_base_control()
	if is_instance_valid(base_control):
		var viewport: Viewport = base_control.get_viewport()
		var focused: Control = viewport.gui_get_focus_owner()
		if focused is CodeEdit and focused.is_visible_in_tree() \
				and (_sessions.has(focused.get_instance_id()) or _known_paths.has(focused.get_instance_id())):
			return focused as CodeEdit
	if not is_instance_valid(_script_editor):
		return null
	var editor := _script_editor.get_current_editor()
	if not is_instance_valid(editor):
		return null
	var base := editor.get_base_editor()
	return base if base is CodeEdit else null


func _resource_path(resource: Variant) -> String:
	if not resource is Resource:
		return ""
	var resource_path := str(resource.resource_path).replace("\\", "/").simplify_path()
	if not resource_path.begins_with("res://") or "::" in resource_path:
		return ""
	return resource_path


func _on_repository_refreshed(snapshot: Dictionary) -> void:
	for session in _sessions.values():
		session.on_repository_refreshed(snapshot)
	_emit_status()


func _on_baseline_ready(path: String, request_id: int, result: Dictionary) -> void:
	var changed := false
	for session in _sessions.values():
		if session.path == path:
			session.apply_baseline(request_id, result)
			changed = true
	if changed:
		_emit_status()


func _on_script_changed(_script: Script) -> void:
	_scan_timer = 0.0


func _on_script_closed(_script: Script) -> void:
	_scan_timer = 0.0


func _on_notice(message: String, is_error: bool) -> void:
	notice.emit(message, is_error)


func _emit_status() -> void:
	var editor := _current_code_edit()
	if editor != null and _sessions.has(editor.get_instance_id()):
		status_changed.emit(_sessions[editor.get_instance_id()].get_status_text())
	elif not gutters_enabled:
		status_changed.emit("Gutter disabled")
	else:
		status_changed.emit("Open a saved script to see Git line changes.")


func dispose() -> void:
	if _disposed:
		return
	_disposed = true
	for session in _sessions.values():
		session.dispose()
	_sessions.clear()
	if repository != null:
		if repository.refreshed.is_connected(_on_repository_refreshed):
			repository.refreshed.disconnect(_on_repository_refreshed)
		if repository.baseline_ready.is_connected(_on_baseline_ready):
			repository.baseline_ready.disconnect(_on_baseline_ready)
	if is_instance_valid(_script_editor):
		if _script_editor.editor_script_changed.is_connected(_on_script_changed):
			_script_editor.editor_script_changed.disconnect(_on_script_changed)
		if _script_editor.script_close.is_connected(_on_script_closed):
			_script_editor.script_close.disconnect(_on_script_closed)
