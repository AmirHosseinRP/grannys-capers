class_name PickupScores

var total_coins: int = 0
var total_gems: int = 0

var coins_count: int = 0
var gems_count: int = 0


func all_gems_collected() -> bool:
	return gems_count == total_gems


func _to_string() -> String:
	return "PickupScores: Coins: %d/%d, Gems: %d/%d" % [
		coins_count, total_coins, gems_count, total_gems
	]
