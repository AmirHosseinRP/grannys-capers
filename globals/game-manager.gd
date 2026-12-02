extends Node

const MAIN_SCENE = preload("res://scenes/main/main.tscn")

const LEVELS: Dictionary[int, PackedScene] = {
	1: preload("res://scenes/level/level-base.tscn")
}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS


func _exit_tree() -> void:
	pass


func change_to_main() -> void:
	get_tree().change_scene_to_packed(MAIN_SCENE)


func load_next_level() -> void:
	get_tree().change_scene_to_packed(LEVELS[1])
