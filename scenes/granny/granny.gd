class_name Granny
extends CharacterBody3D

@onready var debug_label: Label3D = $DebugLabel

const GRAVITY: float = 30.0
const GROUP_NAME: String = "Granny"

@export var movement_speed: float = 4.0
@export var rotation_speed: float = 2.7
@export var jump_force: float = 20.0
@export var double_jump_force: float = 10.0
@export var air_control_factor: float = 0.7

var can_double_jump: bool = false
var is_moving: bool = false


func _enter_tree() -> void:
	add_to_group(GROUP_NAME)


func _physics_process(delta: float) -> void:
	handle_gravity(delta)
	handle_input(delta)
	handle_jump()

	move_and_slide()

	update_label()


func handle_gravity(delta: float) -> void:
	if !is_on_floor():
		velocity.y -= GRAVITY * delta


func handle_input(delta: float) -> void:
	var rotating: bool = handle_rotation(delta)
	var moving: bool = handle_movement()

	is_moving = rotating || moving


func handle_movement() -> bool:
	var input: float = Input.get_axis("move_backward", "move_forward")

	if is_equal_approx(input, 0.0):
		velocity.x = 0.0
		velocity.z = 0.0
		return false

	var direction: Vector3 = transform.basis.z * input
	var speed: float = movement_speed if is_on_floor() else movement_speed * air_control_factor

	velocity.x = direction.x * speed
	velocity.z = direction.z * speed

	return true


func handle_rotation(delta: float) -> bool:
	var input: float = Input.get_axis("move_right", "move_left")
	rotate_y(input * rotation_speed * delta)

	return !is_equal_approx(input, 0.0)


func handle_jump() -> void:
	if Input.is_action_just_pressed("jump"):
		if is_on_floor():
			velocity.y = jump_force
			can_double_jump = true
		elif can_double_jump:
			velocity.y = double_jump_force
			can_double_jump = false


func update_label() -> void:
	var debug_str: String = "floor: %s\n" % [is_on_floor()]
	debug_str += "Velocity: %s\n" % GrannyUtils.formatted_vec3(velocity)
	debug_str += "pos: %s\n" % GrannyUtils.formatted_vec3(global_position)

	debug_label.text = debug_str
