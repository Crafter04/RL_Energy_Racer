extends AIController3D

const GATE_COUNT := 3          ## how many upcoming gates the AI sees
const GATE_RANGE := 50.0       # meters used to normalize gate positions to roughly -1..1

@export var respawn_on_reset: bool = true
@export var checkpoint_reward: float = 1.0
@export var lap_reward: float = 5.0
@export var accel_bias: float = 0            ## added to the throttle OUTSIDE walls so a fresh policy rolls forward; 0 = off
@export var progress_reward_scale: float = 0.1
@export var max_progress_step: float = 10.0
@export var energy_enabled: bool = true

@export_group("Walls / stuck")
@export var wall_danger_scale: float = 0.2
@export var wall_penalty: float = 0.1
@export var wall_penalty_max: float = 0.15        ## was 0.7: a 5 s stay now costs ~1 instead of ~24 (signal no longer drowns)
@export var stuck_seconds: float = 7.5
@export var stuck_penalty: float = 2.0
@export var no_progress_seconds: float = 20.0
@export var wall_escape_refund: float = 0.6
@export var wall_escape_min_time: float = 0.3    ## seconds in the wall before leaving counts as an escape
@export var stuck_record_seconds: float = 3.0
@export var stuck_replay_share: float = 0.1      ## was 0.5; raise again once escapes work

@export_group("Walls / Wall escape training")
@export var record_stuck_spots: bool = true      ## toggle for the shared stuck-spot pool
@export var skip_progress_in_wall: bool = true   ## no progress reward/penalty while touching a wall
@export var wall_escape_bonus: float = 0.5       ## one-time, when the car gets OUT (on top of the refund)
@export var wall_escape_bonus_min_time: float = 0.3  ## raise (e.g. 1.0) if the bonus gets farmed (wall_entries explode)
@export var spot_max_fails: int = 3              ## a replayed stuck spot that failed this often (and never solved) is skipped
@export var spawn_clear_radius: float = 6.0   ## m, so nah darf kein anderes Auto sein

@export_group("Other cars")
@export var car_contact_penalty: float = 1.5
@export var car_contact_half_width: float = 1.7
@export var car_contact_half_length: float = 3.8
@export var car_danger_scale: float = 0.3
@export_group("Wrong gates")
@export var wrong_gate_penalty: float = 5.0
@export var max_wrong_gates: int = 3
@export var respawn_grace_seconds: float = 2.0

@export_group("Neighbors / overtaking")
@export var neighbor_range: float = 60.0
@export var overtake_range: float = 25.0
@export var overtake_reward: float = 0.5
@export var overtaken_penalty: float = 0.7
@export var rel_velocity_range: float = 20.0

var _actions_received: int = 0
var _prev_dist: float = -1.0
var _last_danger: float = -1.0
var _wall_time: float = 0.0
var _since_checkpoint: float = 0.0
var _rel_prev: Dictionary = {}
var _was_in_wall: bool = false
var _stuck_recorded: bool = false
var _wall_paid: float = 0.0
var _last_car_danger: float = -1.0
var _wrong_gates: Dictionary = {}
var _grace: float = 0.0
var _st: Dictionary = {}
var _prev_progress: float = -1.0

var _current_spot: Dictionary = {}              # the remembered stuck spot this episode are at
var _flip_time: float = 0.0

var _escape_bonus_given: bool = false

@onready var car = get_parent()
@onready var RayCastwandvorne = $"../RayCastwandvorne"
@onready var RayCastwandrund = $"../RayCastwandrund"
@onready var RayCastautovorne = $"../RayCastautovorne"
@onready var RayCastautorund = $"../RayCastautorund"
@export_group("Wrong gates")
@export var heading_reward_scale: float = 0.5   ## full 180° turn = about 1.0, like one checkpoint
var _prev_heading: float = -2.0                 # -2 = unknown
@export_group("Idle")
@export var idle_penalty: float = 0.03       ## pro Reward-Read nach idle_grace
@export var idle_speed: float = 1.0          ## minspeed, darunter gilt das Auto als stehend
@export var idle_grace: float = 1.0          ## Sekunden Schonfrist (Spawn, Wenden)
@export var idle_abort_seconds: float = 8.0  ## 0 = aus
var _idle_time: float = 0.0




func _add_heading_reward() -> void:
	var track = get_tree().get_first_node_in_group("track_builder")
	if track == null or track.gate_positions.is_empty():
		return
	var target: Vector3 = track.gate_positions[car.next_cp % track.gate_positions.size()]
	var to_gate := Vector3(target.x - car.global_position.x, 0.0, target.z - car.global_position.z)
	if to_gate.length() < 0.5:
		return
	var f := _car_forward()
	var align := Vector3(f.x, 0.0, f.z).normalized().dot(to_gate.normalized())
	if _prev_heading > -1.5 and not (skip_progress_in_wall and car.inwand):
		_add_reward("heading", (align - _prev_heading) * heading_reward_scale)
	
	if _prev_heading > -1.5 and car.inwand:#sollte durch nur ein _prev_heading > -1.5 ersetzt werden ... but that how i trained so ...
		_add_reward("heading", (align - _prev_heading) * heading_reward_scale)
	_prev_heading = align



func _ready() -> void:
	super._ready()
	_st = _new_stats()
	call_deferred("_connect_track")
	get_tree().create_timer(5.0).timeout.connect(_check_actions)
	car.checkpoint_passed.connect(_on_checkpoint_passed)
	car.lap_completed.connect(_on_lap_completed)
	if car.has_signal("gate_rejected"):
		car.gate_rejected.connect(_on_gate_rejected)
	else:
		push_warning("AIController: the car has no 'gate_rejected' signal - wrong-gate penalty is off (see car.gd).")


func _check_actions() -> void:
	if _actions_received == 0:
		push_warning("AIController: no action received after 5 s")


func _connect_track() -> void:
	var track = get_tree().get_first_node_in_group("track_builder")
	if track == null:
		return
	if not track.episode_ended.is_connected(_on_episode_ended):
		track.episode_ended.connect(_on_episode_ended)
	if track.has_signal("car_respawned") and not track.car_respawned.is_connected(_on_car_respawned):
		track.car_respawned.connect(_on_car_respawned)


func _on_episode_ended() -> void:
	done = true
	_log_episode("timeout")
	_clear_episode_state()
	super.reset()
	car.reset_progress()


func _on_car_respawned(c: Node3D) -> void:
	if c != car:
		return
	_clear_episode_state()
	_st["spawn"] = str(car.get_meta("spawn_type", "?"))
	_st["wrongway_spawn"] = _st["spawn"].contains("wrongway")
	var track = get_tree().get_first_node_in_group("track_builder")
	if track != null and record_stuck_spots and randf() < stuck_replay_share:
		var spot := _pick_stuck_spot(track)
		if not spot.is_empty():
			_replay_stuck_spot(spot)
			_st["spawn"] = "stuck"

func _spot_is_free(xf: Transform3D) -> bool:
	for other in get_tree().get_nodes_in_group("car"):
		if other == car:
			continue
		if other.global_position.distance_to(xf.origin) < spawn_clear_radius:
			return false
	return true

func _pick_stuck_spot(track) -> Dictionary:
	for i in 10:
		var spot: Dictionary = track.random_stuck_spot()
		if spot.is_empty():
			return {}
		if int(spot.get("fails", 0)) >= spot_max_fails and int(spot.get("escapes", 0)) == 0:
			continue
		if not _spot_is_free(spot["xf"]):
			continue
		return spot
	return {}


func _on_gate_rejected(index: int, ahead: int) -> void:
	if _grace > 0.0:
		return
	var track = get_tree().get_first_node_in_group("track_builder")
	if track == null:
		return
	var count: int = track.checkpoint_count
	var behind := (count - ahead) % count
	if behind >= 1 and behind <= 3:
		return
	if _wrong_gates.has(index):
		return
	_wrong_gates[index] = true
	_add_reward("wrong_gate", -wrong_gate_penalty)
	if max_wrong_gates > 0 and _wrong_gates.size() >= max_wrong_gates:
		_terminate(0.0, "wrong_gates")


func _on_checkpoint_passed(_index: int) -> void:
	if _grace > 0.0:
		return
	_prev_heading = -2.0
	_add_reward("checkpoint", checkpoint_reward)
	_st["checkpoints"] += 1
	_prev_dist = -1.0
	_since_checkpoint = 0.0


func _on_lap_completed() -> void:
	_add_reward("lap", lap_reward)
	_st["laps"] += 1


func _clear_episode_state() -> void:
	_idle_time = 0.0
	_flip_time = 0.0
	_escape_bonus_given = false
	_prev_heading = -2.0
	_prev_dist = -1.0
	_last_danger = -1.0
	_wall_time = 0.0
	_since_checkpoint = 0.0
	_rel_prev.clear()
	_was_in_wall = false
	_stuck_recorded = false
	_wall_paid = 0.0
	_last_car_danger = -1.0
	_wrong_gates.clear()
	_grace = respawn_grace_seconds
	_st = _new_stats()
	_prev_progress = -1.0
	_current_spot = {}


# ------------------------------------------------------------------- per-car episode
func _physics_process(delta: float) -> void:
	n_steps += 1
	_grace = maxf(_grace - delta, 0.0)
	if needs_reset:
		_log_episode("reset")
		reset()
		return

	_collect_stats(delta)
	if car.global_transform.basis.y.dot(Vector3.UP) < 0.3:
		_flip_time += delta
		if _flip_time > 2.0:
			_terminate(0.5, "flipped")
			return
	else:
		_flip_time = 0.0
		
	# idle: only counts out of wall
	if not car.inwand and car.linear_velocity.length() < idle_speed:
		_idle_time += delta
	else:
		_idle_time = 0.0
	if idle_abort_seconds > 0.0 and _idle_time > idle_abort_seconds:
		_terminate(1.0, "idle")
		return

	if car.inwand:
		if not _was_in_wall:
			_st["wall_entries"] += 1
		_st["wall_s"] += delta
		_wall_time += delta
		_was_in_wall = true
		if not _stuck_recorded and _wall_time > stuck_record_seconds:
			_stuck_recorded = true
			_remember_stuck_spot()
		if _wall_time > stuck_seconds:
			_terminate(stuck_penalty, "stuck")
			return
	else:
		if _was_in_wall and _wall_time >= wall_escape_min_time:
			_add_reward("wall_refund", wall_escape_refund * _wall_paid)
			if _wall_time >= wall_escape_bonus_min_time and not _escape_bonus_given:
				_add_reward("wall_escape", wall_escape_bonus)
				_escape_bonus_given = true
			_st["wall_escapes"] += 1
			if not _current_spot.is_empty():
				_current_spot["escapes"] = int(_current_spot.get("escapes", 0)) + 1
				_current_spot = {}
		_was_in_wall = false
		_stuck_recorded = false
		_wall_time = 0.0
		_wall_paid = 0.0

	_since_checkpoint += delta
	if no_progress_seconds > 0.0 and _since_checkpoint > no_progress_seconds:
		_terminate(0.0, "no_progress")

func _remember_stuck_spot() -> void:
	if not record_stuck_spots:
		return
	var spawn: String = _st["spawn"]
	if spawn == "stuck" or spawn.contains("wall"):
		return
	var track = get_tree().get_first_node_in_group("track_builder")
	if track != null:
		track.add_stuck_spot(car.global_transform, car.next_cp)


func _replay_stuck_spot(spot: Dictionary) -> void:
	car.linear_velocity = Vector3.ZERO
	car.angular_velocity = Vector3.ZERO
	car.global_transform = spot["xf"]
	car.next_cp = spot["next_cp"]
	_current_spot = spot


func _terminate(penalty: float, reason: String) -> void:
	if penalty > 0.0:
		_add_reward("stuck", -penalty)
	if reason == "stuck" and not _current_spot.is_empty():
		_current_spot["fails"] = int(_current_spot.get("fails", 0)) + 1
	_log_episode(reason)
	done = true
	reset()


# ------------------------------------------------------------------- logginging
func _add_reward(kind: String, value: float) -> void:
	reward += value
	_st["r"][kind] = float(_st["r"].get(kind, 0.0)) + value


func _new_stats() -> Dictionary:
	return {
		"spawn": "?", "seconds": 0.0, "meters": 0.0, "speed_sum": 0.0, "ticks": 0,
		"wrong_way_s": 0.0, "wrongway_spawn": false, "turned": false, "turn_s": -1.0,
		"checkpoints": 0, "laps": 0, "wall_s": 0.0, "wall_entries": 0, "wall_escapes": 0,
		"contact_reads": 0, "grip_sum": 0.0, "e0": 0.0, "e1": 0.0, "e2": 0.0, "r": {},
	}

func _collect_stats(delta: float) -> void:
	_st["seconds"] += delta
	_st["ticks"] += 1
	_st["speed_sum"] += car.linear_velocity.length()
	_st["grip_sum"] += car.current_grip
	_st["e0"] += car.energy.x
	_st["e1"] += car.energy.y
	_st["e2"] += car.energy.z
	var track = get_tree().get_first_node_in_group("track_builder")
	if track == null or track.gate_forwards.is_empty():
		return
	
	var align := _car_forward().dot(track.gate_forwards[car.next_cp % track.gate_forwards.size()])
	if align < -0.3:
		_st["wrong_way_s"] += delta
	if _st["wrongway_spawn"] and not _st["turned"] and align > 0.5 and _st["seconds"] > 0.2:
		_st["turned"] = true
		_st["turn_s"] = _st["seconds"]


func _track_distance(track) -> void:
	var p: float = track.get_progress(car)
	if _prev_progress >= 0.0 and track.track_length > 0.0:
		var length: float = track.track_length
		var d := fposmod(p - _prev_progress + length * 0.5, length) - length * 0.5
		if absf(d) < 30.0:
			_st["meters"] += d
	_prev_progress = p


func _log_episode(reason: String) -> void:
	var logger = get_tree().get_first_node_in_group("training_logger")
	if logger == null:
		return
	var secs: float = _st["seconds"]
	if secs < 0.5:
		return
	var r: Dictionary = _st["r"]
	var total := 0.0
	for k in r:
		total += float(r[k])
	var ticks := maxi(int(_st["ticks"]), 1)
	var track = get_tree().get_first_node_in_group("track_builder")
	var wrongway: bool = _st["wrongway_spawn"]
	logger.log_episode({
		"car": str(car.name), "track": track.track_serial if track != null else -1,
		"spawn": _st["spawn"], "end": reason,
		"seconds": secs, "meters": _st["meters"], "speed_avg": float(_st["speed_sum"]) / ticks,
		"wrong_way_pct": 100.0 * float(_st["wrong_way_s"]) / secs, "wrongway_spawn": wrongway,
		"turned_around": (bool(_st["turned"]) if wrongway else null),
		"turn_seconds": (_st["turn_s"] if wrongway and _st["turned"] else null),
		"checkpoints": _st["checkpoints"], "laps": _st["laps"],
		"wall_seconds": _st["wall_s"], "wall_entries": _st["wall_entries"], "wall_escapes": _st["wall_escapes"],
		"contact_reads": _st["contact_reads"], "wrong_gates": _wrong_gates.size(),
		"grip_avg": float(_st["grip_sum"]) / ticks, "e_grip": float(_st["e0"]) / ticks,
		"e_speed": float(_st["e1"]) / ticks, "e_accel": float(_st["e2"]) / ticks,
		"r_checkpoint": r.get("checkpoint", 0.0), "r_lap": r.get("lap", 0.0), "r_progress": r.get("progress", 0.0),
		"r_wall_danger": r.get("wall_danger", 0.0), "r_wall_penalty": r.get("wall_penalty", 0.0),
		"r_wall_refund": r.get("wall_refund", 0.0), "r_wall_escape": r.get("wall_escape", 0.0),
		"r_stuck": r.get("stuck", 0.0), "r_car_contact": r.get("car_contact", 0.0),
		"r_car_danger": r.get("car_danger", 0.0), "r_wrong_gate": r.get("wrong_gate", 0.0),
		"r_overtake": r.get("overtake", 0.0), "r_overtaken": r.get("overtaken", 0.0),
		"r_total": total, "r_per_min": total / secs * 60.0, "r_heading": r.get("heading", 0.0),
	"r_idle": r.get("idle", 0.0),})


# ------------------------------------------------------------------ observations
func get_obs() -> Dictionary:
	var obs := []
	var forward := _car_forward()
	var right := forward.cross(Vector3.UP).normalized()
	obs.append(car.linear_velocity.dot(forward))
	obs.append(car.linear_velocity.dot(right))
	
	obs.append_array(_gate_obs())
	
	obs.append_array(RayCastwandvorne.get_observation())
	obs.append_array(RayCastwandrund.get_observation())
	obs.append_array(RayCastautovorne.get_observation())
	obs.append_array(RayCastautorund.get_observation())
	
	obs.append(float(car.inwand))
	obs.append(clampf(_wall_time / stuck_seconds, 0.0, 1.0))
	
	obs.append_array([car.energy.x, car.energy.y, car.energy.z, car.current_grip])
	obs.append_array(_grip_ahead_obs())
	
	var neighbors := _neighbors()
	obs.append_array(_neighbor_obs(neighbors["ahead"], forward, right))
	obs.append_array(_neighbor_obs(neighbors["behind"], forward, right))
	return {"obs": obs}


func _car_forward() -> Vector3:
	var plus_z: bool = true
	if get_tree().get_first_node_in_group("track_builder") != null:
		plus_z = get_tree().get_first_node_in_group("track_builder").car_front_is_plus_z
	var base: Basis = car.global_transform.basis
	return (base.z if plus_z else -base.z).normalized()


func _gate_obs() -> Array:
	var out := []
	var track = get_tree().get_first_node_in_group("track_builder")
	var gates: Array = []
	if track != null:
		gates = track.get_next_gates(car.next_cp, GATE_COUNT)

	var forward := _car_forward()
	var right := forward.cross(Vector3.UP).normalized()
	for g in gates:
		var rel: Vector3 = g.pos - car.global_position
		out.append(clampf(rel.dot(right) / GATE_RANGE, -1.0, 1.0))
		out.append(clampf(rel.dot(forward) / GATE_RANGE, -1.0, 1.0))
		out.append(g.fwd.dot(right))
		out.append(g.fwd.dot(forward))
	while out.size() < GATE_COUNT * 4:
		out.append(0.0)
	return out


func _grip_ahead_obs() -> Array:
	var out := []
	var field = get_tree().get_first_node_in_group("grip_field")
	var track = get_tree().get_first_node_in_group("track_builder")
	var gates: Array = []
	if track != null:
		gates = track.get_next_gates(car.next_cp, GATE_COUNT)
	for gate in gates:
		out.append(field.get_grip(gate.pos) if field != null else 1.0)
	while out.size() < GATE_COUNT:
		out.append(1.0)
	return out


func _neighbors() -> Dictionary:
	var track = get_tree().get_first_node_in_group("track_builder")
	if track == null:
		return {"ahead": null, "behind": null}
	return track.get_neighbors(car, neighbor_range)


func _neighbor_obs(neighbor, forward: Vector3, right: Vector3) -> Array:
	if neighbor == null or not is_instance_valid(neighbor):
		return [0.0, 0.0, 0.0, 0.0]
	var rel_pos: Vector3 = neighbor.global_position - car.global_position
	var rel_vel: Vector3 = neighbor.linear_velocity - car.linear_velocity
	return [
		clampf(rel_pos.dot(forward) / GATE_RANGE, -1.0, 1.0),
		clampf(rel_pos.dot(right) / GATE_RANGE, -1.0, 1.0),
		clampf(rel_vel.dot(forward) / rel_velocity_range, -1.0, 1.0),
		clampf(rel_vel.dot(right) / rel_velocity_range, -1.0, 1.0),
	]


# ---------------------------------------------------------------------- rewards
func get_reward() -> float:
	_add_progress_reward()
	_add_wall_rewards()
	_add_car_rewards()
	_add_overtake_rewards()
	_add_heading_reward()
	if _idle_time > idle_grace:
		_add_reward("idle", -idle_penalty)
	return reward


func _add_progress_reward() -> void:
	var track = get_tree().get_first_node_in_group("track_builder")
	if track == null or track.gate_positions.is_empty():
		return
	_track_distance(track)
	var target: Vector3 = track.gate_positions[car.next_cp % track.gate_positions.size()]
	var pos: Vector3 = car.global_position
	var dist := Vector2(pos.x - target.x, pos.z - target.z).length()
	if skip_progress_in_wall and car.inwand:
		_prev_dist = dist
		return
	if _prev_dist >= 0.0:
		var gained := _prev_dist - dist
		if absf(gained) <= max_progress_step:
			_add_reward("progress", gained * progress_reward_scale)
	_prev_dist = dist


func _add_wall_rewards() -> void:
	var danger := _wall_danger()
	if _last_danger >= 0.0:
		_add_reward("wall_danger", -(danger - _last_danger) * wall_danger_scale)
	_last_danger = danger

	if car.inwand:
		var paid := minf(wall_penalty * (1.0 + _wall_time), wall_penalty_max)
		_add_reward("wall_penalty", -paid)
		_wall_paid += paid


func _add_overtake_rewards() -> void:
	var track = get_tree().get_first_node_in_group("track_builder")
	if track == null or track.track_length <= 0.0:
		return
	var length: float = track.track_length
	var my_s: float = track.get_progress(car)
	for other in get_tree().get_nodes_in_group("car"):
		if other == car:
			continue
		var d: float = fposmod(track.get_progress(other) - my_s + length * 0.5, length) - length * 0.5
		var id: int = other.get_instance_id()
		if _rel_prev.has(id):
			var prev: float = _rel_prev[id]
			if absf(prev) < overtake_range and absf(d) < overtake_range and absf(d - prev) < overtake_range * 0.5:
				if prev > 0.0 and d <= 0.0:
					_add_reward("overtake", overtake_reward)
				elif prev < 0.0 and d >= 0.0:
					_add_reward("overtaken", -overtaken_penalty)
		_rel_prev[id] = d


func _add_car_rewards() -> void:
	var forward := _car_forward()
	var right := forward.cross(Vector3.UP).normalized()
	for other in get_tree().get_nodes_in_group("car"):
		if other == car:
			continue
		var rel: Vector3 = other.global_position - car.global_position
		if absf(rel.y) < 2.0 and absf(rel.dot(right)) < car_contact_half_width and absf(rel.dot(forward)) < car_contact_half_length:
			_add_reward("car_contact", -car_contact_penalty)
			_st["contact_reads"] += 1
	if car_danger_scale > 0.0:
		var danger := _car_danger()
		if _last_car_danger >= 0.0:
			_add_reward("car_danger", -(danger - _last_car_danger) * car_danger_scale)
		_last_car_danger = danger


func _car_danger() -> float:
	var car_obs: Array = RayCastautorund.get_observation()
	if car_obs.is_empty():
		return 0.0
	return float(car_obs.max())


func _wall_danger() -> float:
	var wall_obs: Array = RayCastwandrund.get_observation()
	if wall_obs.is_empty():
		return 0.0
	return float(wall_obs.max())


# ----------------------------------------------------------------------- actions
func get_action_space() -> Dictionary:
	return {
		"accelerate": {"size": 1, "action_type": "continuous"},
		"steer": {"size": 1, "action_type": "continuous"},
		"energy": {"size": 3, "action_type": "continuous"},
	}

func set_action(action) -> void:
	_actions_received += 1
	if _actions_received == 1:
		print("AIController: first action received: ", action)

	var t: float = clampf(action["accelerate"][0] + (0.0 if car.inwand else accel_bias), -1.0, 1.0)
	var s: float = action["steer"][0]
	car.setKI([s], [t])
	var e: Array = action["energy"]
	if energy_enabled:
		car.set_energy(Vector3((e[0] + 1.0) * 0.5, (e[1] + 1.0) * 0.5, (e[2] + 1.0) * 0.5))
	else:
		car.set_energy(Vector3.ONE)


func reset() -> void:
	super.reset()
	_clear_episode_state()
	car.reset_progress()
	if respawn_on_reset:
		var track = get_tree().get_first_node_in_group("track_builder")
		if track != null:
			track.respawn_car(car, car.get_index())
