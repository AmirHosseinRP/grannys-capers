extends Node

signal pickup_collected(pickup: Pickup)
signal pickup_score_updated(scores: PickupScores)


func emit_pickup_collected(pickup: Pickup) -> void:
	pickup_collected.emit(pickup)


func emit_pickup_score_updated(scores: PickupScores) -> void:
	pickup_score_updated.emit(scores)
