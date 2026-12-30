@tool
extends Node
## Decorates Godot's native FileSystem dock. Filenames and sorting/search are
## never changed: tree status letters use TreeItem suffixes, and folder dots use
## the native icon overlay (including its correct scrolling/sticky-row behavior).

const GitColors = preload("res://addons/git_source_control/ui/git_colors.gd")

var enabled := true
var _dock: FileSystemDock
var _tree: Tree
var _list: ItemList
var _overlay: Control
var _files: Dictionary = {}
var _directories: Dictionary = {}
var _dark_theme := true
var _tree_dot_textures: Dictionary = {}
var _attachment_timer := 0.0
var _tree_items_with_badges: Array[TreeItem] = []


func _exit_tree() -> void:
	dispose()


func dispose() -> void:
	set_process(false)
	set_enabled(false)
	if is_instance_valid(_tree) and _tree.item_collapsed.is_connected(_on_tree_changed):
		_tree.item_collapsed.disconnect(_on_tree_changed)
	if is_instance_valid(_list) and is_instance_valid(_overlay):
		if _list.item_selected.is_connected(_on_list_changed):
			_list.item_selected.disconnect(_on_list_changed)
		if _list.resized.is_connected(_overlay.queue_redraw):
			_list.resized.disconnect(_overlay.queue_redraw)
		if _list.get_v_scroll_bar().value_changed.is_connected(_overlay.queue_redraw):
			_list.get_v_scroll_bar().value_changed.disconnect(_overlay.queue_redraw)
		if _list.get_h_scroll_bar().value_changed.is_connected(_overlay.queue_redraw):
			_list.get_h_scroll_bar().value_changed.disconnect(_overlay.queue_redraw)
	if is_instance_valid(_overlay):
		if _overlay.get_parent() != null:
			_overlay.get_parent().remove_child(_overlay)
		_overlay.free()
	_overlay = null
	_tree_items_with_badges.clear()
	_tree_dot_textures.clear()
	_tree = null
	_list = null
	_dock = null


func setup(dock: FileSystemDock) -> void:
	_dock = dock
	_dark_theme = EditorInterface.get_editor_theme().get_color("font_color", "Editor").get_luminance() > 0.5
	_attach_views()


func set_snapshot(snapshot: Dictionary) -> void:
	_files = snapshot.get("files", {})
	_directories = snapshot.get("directories", {})
	_update_tree()
	if is_instance_valid(_overlay):
		_overlay.queue_redraw()


func set_enabled(value: bool) -> void:
	enabled = value
	_update_tree()
	if is_instance_valid(_overlay):
		_overlay.queue_redraw()


func _process(delta: float) -> void:
	_attachment_timer += delta
	if _attachment_timer >= 1.0:
		_attachment_timer = 0.0
		var dark_theme := EditorInterface.get_editor_theme().get_color("font_color", "Editor").get_luminance() > 0.5
		if dark_theme != _dark_theme:
			_dark_theme = dark_theme
			_tree_dot_textures.clear()
			_update_tree()
			if is_instance_valid(_overlay):
				_overlay.queue_redraw()
		if not is_instance_valid(_tree) or not is_instance_valid(_list) or not is_instance_valid(_overlay):
			_attach_views()
		if is_instance_valid(_tree):
			# The dock recreates TreeItems after filesystem scans, searches, and
			# display-mode changes. Decoration is idempotent and very cheap.
			_update_tree()


func _attach_views() -> void:
	if not is_instance_valid(_dock):
		return
	if not is_instance_valid(_tree) or not is_instance_valid(_list):
		for node in _dock.find_children("*", "Tree", true, false):
			if _is_filesystem_tree(node):
				_tree = node
				break
		for node in _dock.find_children("*", "ItemList", true, false):
			if node.is_class("FileSystemList"):
				_list = node
				break
	if is_instance_valid(_tree) and not _tree.item_collapsed.is_connected(_on_tree_changed):
		_tree.item_collapsed.connect(_on_tree_changed)
	if is_instance_valid(_list) and not is_instance_valid(_overlay):
		_overlay = ListBadgeOverlay.new()
		_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_overlay.clip_contents = true
		_overlay.badges = self
		_list.add_child(_overlay)
		_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		if not _list.item_selected.is_connected(_on_list_changed):
			_list.item_selected.connect(_on_list_changed)
			_list.resized.connect(_overlay.queue_redraw)
			_list.get_v_scroll_bar().value_changed.connect(_overlay.queue_redraw)
			_list.get_h_scroll_bar().value_changed.connect(_overlay.queue_redraw)
	_update_tree()


func _is_filesystem_tree(node: Node) -> bool:
	# FileSystemDock's C++ FileSystemTree is exposed as a plain Tree in 4.8.
	if node.is_class("FileSystemTree"):
		return true
	if not node is Tree or node.get_class() != "Tree":
		return false
	var margin := node.get_parent()
	if not margin is MarginContainer:
		return false
	var split := margin.get_parent()
	if not split is SplitContainer:
		return false
	# The primary dock tree is a direct child of the dock's main split, unlike
	# the trees in dependency, directory-creation, and resource-picker dialogs.
	if split.get_parent() == _dock.get_child(0):
		return true
	var tree := node as Tree
	var root := tree.get_root()
	return root != null and _root_has_project_items(root)


func _root_has_project_items(item: TreeItem) -> bool:
	if str(item.get_metadata(0)) in ["res://", "Favorites"]:
		return true
	var child := item.get_first_child()
	while child != null:
		if _root_has_project_items(child):
			return true
		child = child.get_next()
	return false


func _on_tree_changed(_item: TreeItem) -> void:
	_update_tree()


func _on_list_changed(_index: int) -> void:
	if is_instance_valid(_overlay):
		_overlay.queue_redraw()


func _update_tree() -> void:
	if not is_instance_valid(_tree):
		return
	var changed := false
	var root := _tree.get_root()
	if root != null:
		changed = _decorate_tree_item(root) or changed
	# Godot can remove an old tree's items without a signal to this add-on.
	# Remove invalid references so the list stays bounded after repeated scans.
	var valid_items: Array[TreeItem] = []
	for item in _tree_items_with_badges:
		if is_instance_valid(item) and item.get_tree() == _tree:
			valid_items.append(item)
	_tree_items_with_badges = valid_items
	if changed:
		_tree.queue_redraw()


func _decorate_tree_item(item: TreeItem) -> bool:
	var changed := false
	var status := _status_for_path(str(item.get_metadata(0)))
	var desired_key := _status_key(status) if enabled else ""
	var applied_key := str(item.get_meta("_git_source_control_status", ""))
	if desired_key != applied_key:
		if item.get_meta("_git_source_control_applied", false):
			_restore_tree_item(item)
		if not desired_key.is_empty():
			_remember_tree_item(item)
			if item.get_metadata(0) == "Favorites":
				pass
			elif str(item.get_metadata(0)).ends_with("/"):
				_apply_folder_dot(item, status)
			else:
				_apply_file_status(item, status)
			if not item.get_meta("_git_source_control_applied", false):
				item.set_meta("_git_source_control_applied", true)
				_tree_items_with_badges.append(item)
		item.set_meta("_git_source_control_status", desired_key)
		changed = true
	var child := item.get_first_child()
	while child != null:
		changed = _decorate_tree_item(child) or changed
		child = child.get_next()
	return changed


func _remember_tree_item(item: TreeItem) -> void:
	if item.has_meta("_git_source_control_original"):
		return
	var original_color := item.get_custom_color(0)
	var original := {
		"suffix": item.get_suffix(0),
		"color": original_color if original_color != Color.BLACK else Color(0, 0, 0, 0),
		"icon_overlay": item.get_icon_overlay(0),
	}
	item.set_meta("_git_source_control_original", original)


func _restore_tree_item(item: TreeItem) -> void:
	var original: Dictionary = item.get_meta("_git_source_control_original", {})
	if original.is_empty():
		return
	item.set_suffix(0, str(original.get("suffix", "")))
	var color: Color = original.get("color", Color.BLACK)
	if color.a == 0.0:
		item.clear_custom_color(0)
	else:
		item.set_custom_color(0, color)
	item.set_icon_overlay(0, original.get("icon_overlay", null))
	item.set_meta("_git_source_control_applied", false)
	item.remove_meta("_git_source_control_original")


func _apply_folder_dot(item: TreeItem, status: Dictionary) -> void:
	var icon := item.get_icon(0)
	if icon == null:
		return
	var key := _status_key(status)
	item.set_icon_overlay(0, _folder_dot(icon.get_size(), GitColors.for_status(status, _dark_theme), key))


func _apply_file_status(item: TreeItem, status: Dictionary) -> void:
	var code := str(status.get("display_code", ""))
	if code.is_empty():
		return
	item.set_suffix(0, code)
	item.set_custom_color(0, GitColors.for_status(status, _dark_theme))


func _folder_dot(icon_size: Vector2, color: Color, key: String) -> Texture2D:
	var size := Vector2i(maxi(8, int(ceil(icon_size.x))), maxi(8, int(ceil(icon_size.y))))
	var cache_key := key + ":" + str(size)
	if _tree_dot_textures.has(cache_key):
		return _tree_dot_textures[cache_key]
	var image := Image.create_empty(size.x, size.y, false, Image.FORMAT_RGBA8)
	var center := Vector2(size.x - 3.5, 3.0)
	var radius := clampf(minf(size.x, size.y) * 0.23, 2.0, 4.0)
	for y in range(size.y):
		for x in range(size.x):
			var distance := Vector2(x + 0.5, y + 0.5).distance_to(center)
			var outline_alpha := clampf(radius + 1.0 - distance, 0.0, 1.0)
			var fill_alpha := clampf(radius - distance, 0.0, 1.0)
			if outline_alpha > 0.0:
				var pixel := Color(0.07, 0.09, 0.12, outline_alpha * 0.95)
				pixel = pixel.lerp(color, fill_alpha)
				pixel.a = maxf(outline_alpha * 0.95, fill_alpha)
				image.set_pixel(x, y, pixel)
	var texture := ImageTexture.create_from_image(image)
	_tree_dot_textures[cache_key] = texture
	return texture


func _status_for_path(path: String) -> Dictionary:
	if not enabled or not path.begins_with("res://") or path == "Favorites":
		return {}
	if path.ends_with("/") or path == "res://":
		var directory_key := path if path == "res://" else path.trim_suffix("/")
		return _directories.get(directory_key, {})
	return _files.get(path, {})


func _status_key(status: Dictionary) -> String:
	if status.is_empty():
		return ""
	return str(status.get("code", status.get("display_code", ""))) + ":" + str(status.get("color_key", "modified"))


func _list_path_status(index: int) -> Dictionary:
	if not is_instance_valid(_list) or index < 0 or index >= _list.get_item_count():
		return {}
	var path := str(_list.get_item_metadata(index))
	return _status_for_path(path)


class ListBadgeOverlay extends Control:
	var badges: Node
	var _last_state := ""

	func _ready() -> void:
		set_process(true)

	func _process(_delta: float) -> void:
		if not is_instance_valid(badges):
			return
		var list: ItemList = badges._list
		if not is_instance_valid(list) or not is_visible_in_tree():
			return
		var state := str(list.item_count) + ":" + str(list.icon_mode) + ":" + str(list.size) + ":" + str(list.get_v_scroll_bar().value) + ":" + str(list.get_h_scroll_bar().value)
		if state != _last_state:
			_last_state = state
			queue_redraw()

	func _draw() -> void:
		if not is_instance_valid(badges) or not badges.enabled:
			return
		var list: ItemList = badges._list
		if not is_instance_valid(list):
			return
		var font := list.get_theme_font("font")
		var font_size := list.get_theme_font_size("font_size")
		var panel_style := list.get_theme_stylebox("panel")
		var panel_offset := panel_style.get_offset() if panel_style != null else Vector2.ZERO
		var fixed_icon_size := Vector2(list.get_fixed_icon_size()) * list.icon_scale
		var dark: bool = badges._dark_theme
		for index in range(list.get_item_count()):
			var status: Dictionary = badges._list_path_status(index)
			if status.is_empty():
				continue
			var rect := list.get_item_rect(index)
			rect.position -= panel_offset
			if rect.end.y < 0.0 or rect.position.y > size.y:
				continue
			var color: Color = GitColors.for_status(status, dark)
			var is_folder: bool = str(list.get_item_metadata(index)).ends_with("/") or list.get_item_metadata(index) == "res://"
			if is_folder:
				var center := Vector2.ZERO
				if list.icon_mode == ItemList.ICON_MODE_TOP:
					var icon_size := fixed_icon_size
					if icon_size.x <= 0.0 or icon_size.y <= 0.0:
						var icon := list.get_item_icon(index)
						icon_size = icon.get_size() * list.icon_scale if icon != null else Vector2(16, 16)
					center = rect.position + Vector2((rect.size.x + icon_size.x) * 0.5 - 2.0, 3.0)
				else:
					var icon_size := fixed_icon_size
					if icon_size.x <= 0.0 or icon_size.y <= 0.0:
						var icon := list.get_item_icon(index)
						icon_size = icon.get_size() * list.icon_scale if icon != null else Vector2(16, 16)
					center = rect.position + Vector2(4.0 + icon_size.x - 1.0, (rect.size.y - icon_size.y) * 0.5 + 3.0)
				_draw_dot(center, 3.0, color)
			else:
				var code := str(status.get("display_code", ""))
				if code.is_empty():
					continue
				var code_width := font.get_string_size(code, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
				var x := rect.end.x - code_width - 5.0
				var baseline_y := rect.position.y + (rect.size.y - font.get_height(font_size)) * 0.5 + font.get_ascent(font_size)
				if list.icon_mode == ItemList.ICON_MODE_LEFT:
					var text_width := font.get_string_size(list.get_item_text(index), HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
					var left_icon_size := fixed_icon_size
					if left_icon_size.x <= 0.0 or left_icon_size.y <= 0.0:
						var icon := list.get_item_icon(index)
						left_icon_size = icon.get_size() * list.icon_scale if icon != null else Vector2(16, 16)
					x = minf(rect.position.x + 4.0 + left_icon_size.x + 4.0 + text_width + 6.0, x)
				if x < rect.position.x:
					continue
				draw_string_outline(font, Vector2(x, baseline_y), code, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, 3, Color(0.06, 0.08, 0.11, 0.9))
				draw_string(font, Vector2(x, baseline_y), code, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)

	func _draw_dot(center: Vector2, radius: float, color: Color) -> void:
		draw_circle(center, radius + 1.2, Color(0.06, 0.08, 0.11, 0.95))
		draw_circle(center, radius, color)
