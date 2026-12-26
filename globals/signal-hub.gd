extends Node

signal pickup_collected(pickup: Pickup)
signal pickup_score_updated(scores: PickupScores)
signal all_gems_collected()
signal key_collected()
signal level_completed()
signal player_died()


func emit_pickup_collected(pickup: Pickup) -> void:
	pickup_collected.emit(pickup)


func emit_pickup_score_updated(scores: PickupScores) -> void:
	pickup_score_updated.emit(scores)


func emit_all_gems_collected() -> void:
	all_gems_collected.emit()


func emit_key_collected() -> void:
	key_collected.emit()


func emit_level_completed() -> void:
	level_completed.emit()


func emit_player_died() -> void:
	player_died.emit()
