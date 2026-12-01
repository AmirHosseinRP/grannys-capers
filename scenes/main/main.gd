extends Control

var is_menu_loaded: bool = false


func _unhandled_input(event: InputEvent) -> void:
	if is_menu_loaded && event.is_action_pressed("shoot"):
		GameManager.load_next_level()


func _ready() -> void:
	get_tree().paused = false


func set_is_menu_loaded(is_loaded: bool) -> void:
	is_menu_loaded = is_loaded
