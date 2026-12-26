class_name Pumpkin
extends CharacterBody3D

@export var speed: float = 3.0
@export var gravity: float = -20.0
@export var jump_speed: float = 10.0
@export var jump_distance: float = 10.0

@onready var jump_timer: Timer = $JumpTimer
@onready var debug_label: Label3D = $DebugLabel
@onready var link_player: LinkPlayer = $LinkPlayer
@onready var effect: AudioStreamPlayer3D = $Effect

var can_jump: bool = true
var was_on_floor: bool = true


func _physics_process(delta: float) -> void:
	if !link_player:
		return

	velocity.y += gravity * delta

	try_jump()

	move_and_slide()

	handle_effect()


func handle_effect() -> void:
	if was_on_floor != is_on_floor():
		effect.play()
		was_on_floor = is_on_floor()


func try_jump() -> void:
	var direction: Vector3 = link_player.direction_to_granny(global_position)
	var flat_position: Vector3 = link_player.granny_pos_set_y(global_position.y)
	var distance_to_player: float = global_position.distance_to(flat_position)

	if !global_position.is_equal_approx(flat_position):
		look_at(flat_position, Vector3.UP)

	if can_jump && distance_to_player < jump_distance:
		can_jump = false
		velocity.y = jump_speed
		velocity.x = direction.x * speed
		velocity.z = direction.z * speed
		jump_timer.start()

	elif is_on_floor():
		velocity.x = 0
		velocity.z = 0


func _on_jump_timer_timeout() -> void:
	can_jump = true
