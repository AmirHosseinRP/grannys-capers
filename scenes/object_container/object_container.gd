extends Node


func _enter_tree() -> void:
	SignalHub.add_new_scene.connect(_on_add_new_scene)


func place_object(object: Node3D, position: Vector3) -> void:
	add_child(object)
	object.global_position = position


func _on_add_new_scene(object: Node3D, position: Vector3) -> void:
	call_deferred("place_object", object, position)
