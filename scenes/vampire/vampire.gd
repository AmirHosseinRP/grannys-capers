class_name Vampire
extends CharacterBody3D

@export var gravity: float = -20.0
@export var speed: float = 2.0

@onready var run_effect: AudioStreamPlayer3D = $RunEffect
@onready var link_player: LinkPlayer = $LinkPlayer
@onready var vampire_model: VampireModel = $VampireModel


func _physics_process(delta: float) -> void:
	velocity.y += gravity * delta

	chase_player(delta)

	move_and_slide()


func chase_player(delta: float) -> void:
	var flat_position: Vector3 = link_player.granny_pos_set_y(global_position.y)
	var direction: Vector3 = link_player.direction_to_granny(global_position)

	if !global_position.is_equal_approx(flat_position):
		look_at(link_player.granny_pos_set_y(global_position.y))

	position.x += direction.x * speed * delta
	position.z += direction.z * speed * delta

	vampire_model.walk()


func _on_run_timer_timeout() -> void:
	run_effect.stop()
	run_effect.play()
