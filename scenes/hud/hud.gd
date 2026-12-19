extends Control

@onready var gems_label: Label = $Panel/HBox/HBoxGem/GemsLabel
@onready var coins_label: Label = $Panel/HBox/HBoxCoin/CoinsLabel


func _enter_tree() -> void:
	SignalHub.pickup_score_updated.connect(_on_pickup_score_updated)


func _on_pickup_score_updated(scores: PickupScores) -> void:
	gems_label.text = "%d/%d" % [scores.gems_count, scores.total_gems]
	coins_label.text = "%d/%d" % [scores.coins_count, scores.total_coins]
