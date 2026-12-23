extends Camera3D
##   F3: cycles overview -> car 1 -> car 2 -> ... -> overview
## The camera follows spring-like

@export var cycle_key: Key = KEY_F3
@export var distance: float = 9.0              ## meters behind the car
@export var height_ratio: float = 1            ## camera height = distance * ratio
@export var look_ahead: float = 5.0            ## looks this far in front of the car
@export var position_smoothing: float = 6.0    ## higher = stiffer, lower = more lag
@export var rotation_smoothing: float = 6.0
@export var soft_takeover: bool = true   ## true = KI fährt wieder, sobald du loslässt; false = du bleibst am Steuer bis F3

var _target: Node3D = null
var _index: int = -1 # -1 = overview

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == cycle_key:
		_cycle()

func _cycle() -> void:
	_release()
	var cars := get_tree().get_nodes_in_group("car")
	_index += 1
	if _index >= cars.size():
		_index = -1
	if _index < 0:
		_to_overview()
		return

	_target = cars[_index] as Node3D
	var track = get_tree().get_first_node_in_group("track_builder")
	if track != null:
		track.camera_follow_active = true
	make_current()
	print("Camera: following ", _target.name, " (", _index + 1, "/", cars.size(), ")")

func _to_overview() -> void:
	_release()
	_target = null
	_index = -1
	var track = get_tree().get_first_node_in_group("track_builder")
	if track != null:
		track.camera_follow_active = false
		track.frame_camera()
	print("Camera: overview")

func _release() -> void:
	if _target != null and is_instance_valid(_target):
		_target.human_control = false

func _wants_control() -> bool:
	for action in ["ui_up", "ui_down", "ui_left", "ui_right"]:
		if Input.is_action_pressed(action):
			return true
	for key in [KEY_U, KEY_I, KEY_O, KEY_J, KEY_K, KEY_L]:
		if Input.is_key_pressed(key):
			return true
	return false

func _process(delta: float) -> void:
	if _target == null:
		return
	if not is_instance_valid(_target):
		_to_overview()
		return
	var wants := _wants_control()
	if wants != _target.human_control and (wants or soft_takeover):
		_target.human_control = wants
		print("Du steuerst jetzt " if wants else "KI steuert wieder ", _target.name)
	var track = get_tree().get_first_node_in_group("track_builder")
	var plus_z: bool = true
	if track != null:
		plus_z = track.car_front_is_plus_z

	var b: Basis = _target.global_transform.basis
	var fwd: Vector3 = b.z if plus_z else -b.z
	fwd.y = 0.0
	if fwd.length_squared() < 0.0001:
		fwd = Vector3.FORWARD
	else:
		fwd = fwd.normalized()

	var car_pos: Vector3 = _target.global_position
	var desired: Vector3 = car_pos - fwd * distance + Vector3.UP * (distance * height_ratio)
	global_position = global_position.lerp(desired, 1.0 - exp(-position_smoothing * delta))

	var look_target: Vector3 = car_pos + fwd * look_ahead + Vector3.UP * 1.0
	var want := Basis.looking_at(look_target - global_position, Vector3.UP)
	var current := global_transform.basis.orthonormalized()
	global_transform.basis = current.slerp(want, 1.0 - exp(-rotation_smoothing * delta))
