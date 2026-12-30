class_name Ghost
extends Node3D

const EXIT = preload("res://assets/audio/enemies/exit.wav")
const GHOST = preload("res://assets/audio/enemies/ghost.wav")

@export var chase_distance: float = 4.0
@export var speed: float = 2.0
@export var frozen_limit: float = 3.0
@export var teleport_radias: float = 10.0

@onready var effects: AudioStreamPlayer3D = $Effects
@onready var link_player: LinkPlayer = $LinkPlayer

var is_on_screen: bool = false
var frozen_timer: float = 0.0


func _physics_process(delta: float) -> void:
	if !link_player.granny:
		return

	chase_player(delta)


func chase_player(delta: float) -> void:
	var flat_position: Vector3 = link_player.granny_pos_set_y(global_position.y)
	var direction: Vector3 = link_player.direction_to_granny(global_position)
	var distance_to_player: float = global_position.distance_to(flat_position)

	if !global_position.is_equal_approx(flat_position):
		look_at(flat_position, Vector3.UP)

	if !is_on_screen || distance_to_player < chase_distance:
		frozen_timer = 0.0

		position.x += direction.x * speed * delta
		position.z += direction.z * speed * delta

	else:
		frozen_timer += delta

		if frozen_timer >= frozen_limit:
			teleport()


func teleport() -> void:
	var random_offset := Vector3(
		randf_range(-teleport_radias, teleport_radias),
		0,
		randf_range(-teleport_radias, teleport_radias)
	)

	global_position += random_offset
	frozen_timer = 0

	GrannyUtils.play_clip(effects, EXIT)


func _on_visible_notifier_screen_entered() -> void:
	is_on_screen = true
	GrannyUtils.play_clip(effects, GHOST)


func _on_visible_notifier_screen_exited() -> void:
	is_on_screen = false
