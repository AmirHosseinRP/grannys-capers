extends Node3D

const VAMPIRE = preload("res://scenes/vampire/vampire.tscn")

@onready var animation_player: AnimationPlayer = $AnimationPlayer
@onready var ray_cast_3d: RayCast3D = $RayCast3D
@onready var link_player: LinkPlayer = $LinkPlayer


func _physics_process(_delta: float) -> void:
	if !link_player.granny:
		return

	ray_cast_3d.look_at(link_player.granny_pos_set_y(ray_cast_3d.global_position.y), Vector3.UP)

	if ray_cast_3d.is_colliding() && ray_cast_3d.get_collider() is Granny:
		open_coffin()


func open_coffin() -> void:
	animation_player.play("rise")
	set_physics_process(false)


func instantiate_character() -> void:
	var vampire: Vampire = VAMPIRE.instantiate()
	SignalHub.emit_add_new_scene(vampire, global_position)
