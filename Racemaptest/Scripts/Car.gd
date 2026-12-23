extends VehicleBody3D

const MAX_STEER = 0.8
const ENGINE_POWER = 300

var human_control: bool = false   ## true = Spieler fährt, KI wird ignoriert

signal checkpoint_passed(index: int)
signal lap_completed
signal gate_rejected(index: int, ahead: int)   # touched a gate that was not the expected one
var inwand: bool = false
var KI_steer = 0
var KI_accel = 0

var next_cp := 1
var laps := 0

var look_at

@export var size_factor: float = 0.8

var current_grip: float = 1.0                    # 1 = asphalt ... min_grip = ice (average over the wheels)
var _wheels: Array[VehicleWheel3D] = []
var _base_friction: Array[float] = []

@export var min_mult: float = 0.5               ## stat multiplier at 0 % energy. Equal split (33.3 %) = 1.0
@export var energy_smoothing: float = 2.0       ## used when energy_rate = 0: how fast the split follows the request (1/s)
@export var energy_rate: float = 0.01           ## > 0: the split moves toward the request at this many share points per second
@export var base_max_speed: float = 35.0        ## speed at an equal split
@export var human_energy_keys: bool = true      ## U / I / O raise grip / speed / accel, J / K / L lower them
@export var human_energy_speed: float = 0.25    ## share points per second while a key is held
var energy_target := Vector3(1.0, 1.0, 1.0) / 3.0   ## requested shares, sum = 1
var energy := Vector3(1.0, 1.0, 1.0) / 3.0          ## shares actually in use, sum = 1

var autopilot: bool = false
var autopilot_speed: float = 10.0

var _track: Node = null

func _get_track() -> Node:
	if _track == null or not is_instance_valid(_track):
		_track = get_tree().get_first_node_in_group("track_builder")
	return _track


func _autopilot(delta: float) -> void:
	var track = _get_track()
	if track == null or track.gate_positions.is_empty():
		return
	var n: int = track.gate_positions.size()
	var target: Vector3 = track.gate_positions[next_cp % n]
	var rel: Vector3 = global_transform.affine_inverse() * target
	var steer_val := clampf(atan2(rel.x, rel.z) * 1.5, -1.0, 1.0)
	var speed := linear_velocity.dot(global_transform.basis.z)
	KI_steer = steer_val
	KI_accel = clampf((autopilot_speed - speed) * 0.5, -1.0, 1.0)


func _ready():
	add_to_group("car")      # gates only talk to bodies in this group
	_apply_size()

	for c in get_children():
		if c is VehicleWheel3D:
			var wheel := c as VehicleWheel3D
			_wheels.append(wheel)
			_base_friction.append(wheel.wheel_friction_slip)

	call_deferred("reset_progress")   # start with the right gate (builder may not be ready yet)
	look_at = global_position


func _apply_size() -> void:# LLM Code
	if is_equal_approx(size_factor, 1.0):
		return
	var f := size_factor
	for c in get_children():
		if c is VehicleWheel3D:
			var wheel := c as VehicleWheel3D
			wheel.position *= f
			wheel.wheel_radius *= f
			wheel.wheel_rest_length *= f
			wheel.suspension_travel *= f
			for w in wheel.get_children():            # wheel mesh
				if w is Node3D:
					var wn := w as Node3D
					wn.position *= f
					wn.scale *= f
		elif c is CollisionShape3D or c is VisualInstance3D or c.is_in_group("scale_with_car"):
			var n := c as Node3D
			n.position *= f
			n.scale *= f                              # uniform scale on a child shape/mesh is fine


func set_energy(raw: Vector3) -> void: # wird von der KI aufgerufen
	if human_control:
		return
	_write_energy(raw)


func _write_energy(raw: Vector3) -> void:
	var w := Vector3(maxf(raw.x, 0.0), maxf(raw.y, 0.0), maxf(raw.z, 0.0))
	var total := w.x + w.y + w.z
	if total < 0.0001:
		energy_target = Vector3(1.0, 1.0, 1.0) / 3.0
	else:
		energy_target = w / total



func _human_energy_keys(delta: float) -> void:
	if not human_control or not human_energy_keys:
		return
	var change := Vector3(
		float(Input.is_key_pressed(KEY_U)) - float(Input.is_key_pressed(KEY_J)),
		float(Input.is_key_pressed(KEY_I)) - float(Input.is_key_pressed(KEY_K)),
		float(Input.is_key_pressed(KEY_O)) - float(Input.is_key_pressed(KEY_L)))
	if change != Vector3.ZERO:
		_write_energy(energy_target + change * human_energy_speed * delta)
		
func _apply_energy(delta: float) -> void:
	_human_energy_keys(delta)

	if energy_rate > 0.0:
		var diff := energy_target - energy
		var dist := diff.length()
		var step := energy_rate * delta
		if dist <= step:
			energy = energy_target
		else:
			energy += diff * (step / dist)
	else:
		energy = energy.lerp(energy_target, 1.0 - exp(-energy_smoothing * delta))   # stays a valid split

	engine_force *= _energy_mult(energy.z)                                     # acceleration
	if engine_force > 0.0:                                                     # soft top speed
		var max_speed := base_max_speed * _energy_mult(energy.y)
		var speed := linear_velocity.dot(global_transform.basis.z)             # +Z is forward on VehicleBody3D
		engine_force *= clampf((max_speed - speed) / (max_speed * 0.1), 0.0, 1.0)


func _energy_mult(share: float) -> float:
	return min_mult + (3.0 - 3.0 * min_mult) * share



func checkpoint_reached(index: int) -> void:
	var track = get_tree().get_first_node_in_group("track_builder")
	var count: int = track.checkpoint_count
	if count < 2:
		return

	# 0 = the gate we expect, 1..3 = we skipped up to two gates, anything else = wrong gate / backwards
	var ahead := (index - next_cp + count) % count
	if ahead > 3:
		gate_rejected.emit(index, ahead)             # the controller decides if this was a wrong turn
		return

	next_cp = (index + 1) % count
	checkpoint_passed.emit(index)

	if index == 0:                      # finish line after all other gates
		laps += 1
		next_cp = 1
		lap_completed.emit()
		print(name, ": lap ", laps)


func reset_progress() -> void:
	var track = get_tree().get_first_node_in_group("track_builder")
	next_cp = track.spawn_next_cp if track != null else 1

func setKI(steer, accel):
	KI_steer = steer[0]
	KI_accel = accel[0]


# ------------------------------------------------------------------------- grip
func _update_grip(delta: float) -> void:
	var field = get_tree().get_first_node_in_group("grip_field")
	var sum := 0.0
	for i in _wheels.size():
		var wheel := _wheels[i]
		var g := 1.0
		if field != null:
			g = field.get_grip(wheel.global_position)
		var target: float = _base_friction[i] * maxf(g, 0.02) * _energy_mult(energy.x)
		wheel.wheel_friction_slip = move_toward(wheel.wheel_friction_slip, target, _base_friction[i] * 4.0 * delta)
		sum += g
	current_grip = sum / maxf(float(_wheels.size()), 1.0)



func _physics_process(delta):
	if autopilot and not human_control:
		_autopilot(delta)
	_update_grip(delta)
	var bodies = $Collidertest.get_overlapping_bodies()
	inwand = false
	for body in bodies:
		if body.name == "Hardwand":
			inwand = true

	var steer_in: float = KI_steer
	var accel_in: float = KI_accel
	if human_control:
		steer_in = Input.get_axis("ui_right", "ui_left")
		accel_in = Input.get_axis("ui_down", "ui_up")

	steering = move_toward(steering, steer_in * MAX_STEER, delta * 2.5)
	engine_force = accel_in * ENGINE_POWER
	look_at = look_at.lerp(global_position + linear_velocity, delta * 5.0)
	_apply_energy(delta)
