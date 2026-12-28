class_name VampireModel
extends Node3D

@onready var animation_player: AnimationPlayer = $AnimationPlayer


func walk() -> void:
	animation_player.play("walk")
