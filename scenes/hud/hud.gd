extends Control

@onready var gems_label: Label = $Panel/HBox/HBoxGem/GemsLabel
@onready var coins_label: Label = $Panel/HBox/HBoxCoin/CoinsLabel
@onready var key_image: TextureRect = $Panel/KeyImage
@onready var exit_label: Label = $Panel/ExitLabel


func _enter_tree() -> void:
	SignalHub.pickup_score_updated.connect(_on_pickup_score_updated)
	SignalHub.all_gems_collected.connect(_on_all_gems_collected)
	SignalHub.key_collected.connect(_on_key_collected)


func _ready() -> void:
	key_image.hide()


func _on_pickup_score_updated(scores: PickupScores) -> void:
	gems_label.text = "%d/%d" % [scores.gems_count, scores.total_gems]
	coins_label.text = "%d/%d" % [scores.coins_count, scores.total_coins]


func _on_all_gems_collected() -> void:
	key_image.show()

	var tween: Tween = create_tween()

	tween.set_loops(0)
	tween.tween_property(key_image, "modulate", Color(1, 1, 1, 0), 0.5)
	tween.tween_property(key_image, "modulate", Color(1, 1, 1, 1), 0.5)


func _on_key_collected() -> void:
	key_image.hide()
	exit_label.show()
