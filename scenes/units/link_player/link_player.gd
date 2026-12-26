class_name LinkPlayer
extends Node

var granny_ref: Granny

var granny: Granny:
	get:
		return granny_ref

var granny_x: float:
	get:
		return granny_ref.global_position.x if granny_ref else 0.0

var granny_y: float:
	get:
		return granny_ref.global_position.y if granny_ref else 0.0

var granny_z: float:
	get:
		return granny_ref.global_position.z if granny_ref else 0.0

var granny_pos: Vector3:
	get:
		return granny_ref.global_position if granny_ref else Vector3.ZERO


func _enter_tree() -> void:
	SignalHub.player_died.connect(_on_player_died)


func _ready() -> void:
	find_ref()


func granny_pos_set_y(y: float) -> Vector3:
	return Vector3(granny_ref.global_position.x, y, granny_ref.global_position.z)


func direction_to_granny(our_pos: Vector3) -> Vector3:
	return our_pos.direction_to(granny_ref.global_position)


func granny_too_close(our_pos: Vector3) -> bool:
	return our_pos.distance_to(granny_ref.global_position) < 0.2


func find_ref() -> void:
	granny_ref = get_tree().get_first_node_in_group(Granny.GROUP_NAME)


func _on_player_died() -> void:
	granny_ref = null
