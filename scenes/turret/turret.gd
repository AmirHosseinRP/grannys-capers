class_name Turret
extends Node3D

@onready var shoot_timer: Timer = $ShootTimer
@onready var link_player: LinkPlayer = $LinkPlayer
@onready var pivot: Node3D = $Pivot
@onready var effect: AudioStreamPlayer3D = $Effect

var is_in_range: bool = false


func _process(_delta: float) -> void:
	if !link_player.granny:
		return

	if is_in_range:
		pivot.look_at(
			link_player.granny_pos_set_y(pivot.global_position.y)
		)


func shoot() -> void:
	effect.play()


func _on_player_detector_body_entered(body: Node3D) -> void:
	if body is Granny:
		is_in_range = true
		shoot_timer.start()


func _on_player_detector_body_exited(body: Node3D) -> void:
	if body is Granny:
		is_in_range = false
		shoot_timer.stop()


func _on_shoot_timer_timeout() -> void:
	shoot()
