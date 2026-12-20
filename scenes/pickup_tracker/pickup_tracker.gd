class_name PickupTracker
extends Node

var pickup_scores: PickupScores = PickupScores.new()


func _enter_tree() -> void:
	SignalHub.pickup_collected.connect(_on_pickup_collected)


func _ready() -> void:
	for child in get_tree().get_nodes_in_group(Pickup.GROUP_NAME):
		if child is Pickup:
			match child.pickup_type:
				Pickup.PickupType.Gem:
					pickup_scores.total_gems += 1

				Pickup.PickupType.Coin:
					pickup_scores.total_coins += 1

	SignalHub.emit_pickup_score_updated(pickup_scores)


func _on_pickup_collected(pickup: Pickup) -> void:
	match pickup.pickup_type:
		Pickup.PickupType.Gem:
			pickup_scores.gems_count += 1

			if pickup_scores.all_gems_collected():
				SignalHub.emit_all_gems_collected()

		Pickup.PickupType.Coin:
			pickup_scores.coins_count += 1

		Pickup.PickupType.Key:
			SignalHub.emit_key_collected()

	SignalHub.emit_pickup_score_updated(pickup_scores)
