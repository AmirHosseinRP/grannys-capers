class_name Fireball
extends Node3D

var velocity: Vector3 = Vector3.ZERO
var gravity: float = -10.0


func _physics_process(delta: float) -> void:
	if velocity != Vector3.ZERO:
		velocity.y += gravity * delta
		global_translate(velocity * delta)


func setup(speed: float, direction: Vector3, start_speed: float = 0.3) -> void:
	velocity = direction.normalized() * speed
	velocity.y = start_speed
