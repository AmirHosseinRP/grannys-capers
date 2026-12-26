extends Node3D

@onready var effects: AudioStreamPlayer3D = $Effects
@onready var label_holder: Node3D = $LabelHolder
@onready var label_key: Label3D = $LabelHolder/LabelKey

var is_key_collected: bool = false


func _enter_tree() -> void:
	SignalHub.key_collected.connect(_on_key_collected)


func _ready() -> void:
	label_holder.hide()
	animate_label()


func animate_label() -> void:
	var tween: Tween = create_tween()
	tween.set_loops(0)
	tween.tween_property(label_key, "visible", true, 0.5)
	tween.tween_property(label_key, "visible", false, 0.1)


func _on_key_collected() -> void:
	is_key_collected = true


func _on_area_3d_body_entered(body: Node3D) -> void:
	if body is Granny:
		if is_key_collected:
			SignalHub.emit_level_completed()
		else:
			label_holder.show()
			effects.play()


func _on_area_3d_body_exited(body: Node3D) -> void:
	if body is Granny:
		label_holder.hide()
