class_name Pickup
extends Area3D

const GROUP_NAME = "Pickup"

enum PickupType { Gem, Key, Coin }

@onready var effects: AudioStreamPlayer3D = $Effects

@export var pickup_type: PickupType = PickupType.Gem


func _enter_tree() -> void:
	add_to_group(GROUP_NAME)


func disable() -> void:
	set_deferred("monitoring", false)
	hide()


func collect() -> void:
	effects.play()
	await effects.finished
	queue_free()


func _on_body_entered(body: Node3D) -> void:
	if body is Granny:
		disable()
		SignalHub.emit_pickup_collected(self)
		collect()
