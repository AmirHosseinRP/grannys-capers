extends Pickup

const KEY_APPEARS = preload("res://assets/audio/effects/key-appears.wav")
const KEY_COLLECT = preload("res://assets/audio/effects/key_collect.ogg")


func _enter_tree() -> void:
	super()
	SignalHub.all_gems_collected.connect(_on_all_gems_collected)


func _ready() -> void:
	disable()


func enable() -> void:
	set_deferred("monitoring", true)
	show()
	GrannyUtils.play_clip(effects, KEY_APPEARS)


func collect() -> void:
	effects.stream = KEY_COLLECT
	super()


func _on_all_gems_collected() -> void:
	enable()
