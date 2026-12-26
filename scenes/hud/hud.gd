extends Control

@onready var gems_label: Label = $Panel/HBox/HBoxGem/GemsLabel
@onready var coins_label: Label = $Panel/HBox/HBoxCoin/CoinsLabel
@onready var key_image: TextureRect = $Panel/KeyImage
@onready var exit_label: Label = $Panel/ExitLabel
@onready var level_complete_rect: ColorRect = $LevelCompleteRect
@onready var continue_label: Label = $LevelCompleteRect/VBox/ContinueLabel
@onready var music: AudioStreamPlayer = $Music

const DARKLING = preload("res://assets/audio/music/Darkling.mp3")
const PARADISE_FOUND = preload("res://assets/audio/music/Paradise_Found.mp3")


func _enter_tree() -> void:
	SignalHub.pickup_score_updated.connect(_on_pickup_score_updated)
	SignalHub.all_gems_collected.connect(_on_all_gems_collected)
	SignalHub.key_collected.connect(_on_key_collected)
	SignalHub.level_completed.connect(_on_level_completed)


func _ready() -> void:
	key_image.hide()
	level_complete_rect.hide()
	continue_label.hide()


func gameover(_is_dead: bool) -> void:
	get_tree().paused = true
	level_complete_rect.show()
	await get_tree().create_timer(1.0).timeout
	continue_label.show()
	GrannyUtils.play_clip_plain(music, PARADISE_FOUND)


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


func _on_level_completed() -> void:
	gameover(false)
