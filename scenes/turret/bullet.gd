class_name Bullet
extends Node3D

@onready var link_player: LinkPlayer = $LinkPlayer

var speed: float = 5.0
var direction: Vector3 = Vector3.ZERO
var y_offset: float = 1.0


func _ready() -> void:
	call_deferred("setup")


func _physics_process(delta: float) -> void:
	position += direction * speed * delta


func setup() -> void:
	var player_position: Vector3 = link_player.granny_pos
	look_at(Vector3(player_position.x, player_position.y + y_offset, player_position.z))
	direction = -transform.basis.z.normalized()
