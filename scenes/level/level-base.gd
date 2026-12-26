extends Node

@onready var music: AudioStreamPlayer = $Music


func _enter_tree() -> void:
	SignalHub.level_completed.connect(_on_level_completed)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("exit"):
		GameManager.change_to_main()


func _on_level_completed() -> void:
	music.stop()
