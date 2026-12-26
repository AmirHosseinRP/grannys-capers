extends Node

@export var life_time: float = 5.0


func _ready() -> void:
	await get_tree().create_timer(life_time, false).timeout
	GrannyUtils.print_with_parent(self, "life time over")
	get_parent().queue_free()
