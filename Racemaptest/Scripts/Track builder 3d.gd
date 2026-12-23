extends Node3D
class_name TrackBuilder3D
## OrdnerStruktur:
##   res://track_pieces/
##     Gerade/         gerade_a.tscn, gerade_b.tscn      <- mehrere = zufällige Variante
##     Kurve/          kurve_a.tscn, kurve_a_M.tscn      <- *_M.tscn = fertig gespiegelte Version (optional)
##     Kreuzung/       kreuzung_a.tscn  <- 4-Wege, vierseitig symmetrisch; wird NIE gedreht/gespiegelt
##     Lange Gerade/
##     Schikane/
##     Haarnadel/
##     Lange Kurve/
##     Kehre/
##
## CHECKPOINTS (optional, pro Teil):
##   - In der Szene einen Node 'Checkpoints' anlegen, darunter Marker3D-Kinder.
##   - Position UND Drehung der Marker werden übernommen: die X-Achse des Markers ist die
##     Durchfahrtsrichtung.
##   - Teile OHNE Marker bekommen automatisch ein Gate an ihrer Ausgangskante.
##     Gate 0 (Start/Ziel) ist die Eingangskante des ersten Teils.
##   - Betritt ein Körper aus der Gruppe 'car' ein Gate, wird body.checkpoint_reached(index) aufgerufen.
##
## Fehlt ein Ordner, wird ein Platzhalter (Boxen) gebaut, damit man sofort etwas sieht.

signal checkpoint_hit(car: Node3D, index: int)
signal episode_ended               ## training episode over (timeout) - controllers set done = true
signal car_respawned(car: Node3D)  ## a car was put back on the track (episode start or single respawn)

@export var generator: TrackGenerator
@export_dir var pieces_folder: String = "res://track_pieces"
@export var cell_size: float = 10.0          ## Meter pro Zelle
@export var camera: Camera3D                  ## optional: automatisches setzen über die Strecke

@export_group("Checkpoints")
@export var car_group: StringName = &"car"
@export_flags_3d_physics var car_collision_mask: int = 1
@export var checkpoints_node_name: String = "Checkpoints"
@export var gate_width: float = 0.0           ## 0 = cell_size
@export var gate_height: float = 6.0
@export var gate_thickness: float = 2.0       ## dick genug, damit schnelle Autos nicht durchtunneln
@export var debug_gates: bool = true          ## Gates halbtransparent mit Nummer anzeigen

@export_group("Cars")
@export var car_scene: PackedScene
@export var car_count: int = 4
@export var grid_columns: int = 2
@export var row_spacing: float = 6.0          ## meters between grid rows
@export var column_spacing: float = 4.0       ## meters between cars side by side
@export var spawn_height: float = 1.0         ## drop height above the road
var car_front_is_plus_z: bool = true   ## VehicleBody3D drives toward +Z; set false if your car drives toward -Z
@export_group("Cars/Spawn safety")
@export var spawn_clear_radius: float = 6.0   ## m: so nah darf beim Spawn kein anderes Auto stehen
@export var spawn_attempts: int = 6           ## Würfe, bevor trotzdem gespawnt wird


@export_group("Training")
@export var episode_seconds: float = 60.0         ## simulated seconds per episode, 0 = no timer
@export var episodes_per_track: int = 4           ## a new track only after this many episodes (1 = every episode)
@export_range(0.0, 1.0, 0.05) var random_spawn_share: float = 0.5   ## share of respawns somewhere along the track (0 = always start grid)
@export var spawn_jitter: float = 1.5             ## random sideways offset of such a spawn (m)
@export var spawn_yaw_jitter: float = 0.3         ## random heading error of such a spawn (rad)
@export_range(0.0, 1.0, 0.05) var edge_spawn_share: float = 0.1    ## share of random spawns right next to a wall, pointing partly into it (practice getting out)
@export var edge_spawn_offset: float = 3.5        ## sideways offset of such a spawn (m), about the road half width minus the car
@export_range(0.0, 1.0, 0.05) var wrong_way_spawn_share: float = 0.3  ## share of random spawns facing BACKWARDS (learn to notice the wrong direction and turn around)
@export_range(0.0, 1.0, 0.05) var wall_spawn_share: float = 0.2       ## share of random spawns with the nose AT a wall (found by a ray, no stuck history needed)
@export var wall_spawn_gap: float = 2.0           ## distance car centre -> wall for such a spawn (m); smaller = deeper in the wall
@export var wall_body_name: String = "Hardwand"  ## name of the wall bodies (the same name the car's Collidertest looks for)
@export var max_stuck_spots: int = 60             ## shared pool of places where ANY car got stuck (on this track)
@export_range(0.0, 1.0, 0.05) var cluster_start_share: float = 0.2  ## share of episodes where ALL cars start together mid-track, so they really meet

@export_group("Traffic (cars without AI)")
@export var traffic_scene: PackedScene             ## empty = use car_scene (its AIController is removed)
@export_range(0.0, 1.0, 0.05) var traffic_start_share: float = 0   ## bugged only used superviced as in rare cases it crashes share of episodes that get traffic
@export var traffic_count: int = 1
@export var traffic_seconds: float = 120.0          ## simulated seconds until the traffic cars disappear
@export var traffic_speed_min: float = 3.0         ## m/s. min = max = 0: parked obstacles
@export var traffic_speed_max: float = 4.0

var _library: Dictionary = {}     # Teilname -> Array[PackedScene]
var _library_m: Dictionary = {}   # Teilname -> Array[PackedScene] (Dateien auf _M.tscn)
var _rng := RandomNumberGenerator.new()
var _pieces_root: Node3D
var _gates_root: Node3D
var _cars_root: Node3D
var _episode_time: float = 0.0
var _episodes_on_track: int = 0
var stuck_spots: Array = []               # [{xf: Transform3D, next_cp: int}] clear on every new track
var track_serial: int = 0
var camera_follow_active: bool = false
var checkpoint_count: int = 0   # Anzahl Gates der aktuellen Strecke
var spawn_next_cp: int = 1
var gate_positions: Array[Vector3] = []   # world position of each gate
var gate_s: Array[float] = []             # gate distance along the track
var track_length: float = 0.0
var gate_forwards: Array[Vector3] = []


func _ready() -> void:
	_pieces_root = Node3D.new()                   # nur dessen Kinder werden beim Neubau gelöscht
	_pieces_root.name = "Pieces"
	add_child(_pieces_root)
	_gates_root = Node3D.new()
	_gates_root.name = "Gates"
	add_child(_gates_root)
	_cars_root = Node3D.new()
	_cars_root.name = "Cars"
	add_child(_cars_root)
	add_to_group("track_builder")
	_rng.randomize()
	_load_library()
	print("TrackBuilder3D bereit. generator=", generator, " | Szenen-Ordner gefunden: ", _library.keys())
	if generator == null:
		push_error("TrackBuilder3D: 'generator' im Inspector zuweisen.")
		return
	generator.track_generated.connect(_on_track_generated)
	if not generator.placed_pieces.is_empty():
		build()   # falls der Generator schon fertig war


# (named, a lambda here can fail with "Nonexistent function ''")
func _on_track_generated(_cells) -> void:
	build()


# ------------------------------------------------------------------------------ Bibliothek
func _load_library() -> void:
	_library.clear()
	_library_m.clear()
	var root := DirAccess.open(pieces_folder)
	if root == null:
		push_warning("Ordner '%s' nicht gefunden – es werden Platzhalter benutzt." % pieces_folder)
		return
	for sub in root.get_directories():
		var dir_path := pieces_folder.path_join(sub)
		var d := DirAccess.open(dir_path)
		if d == null:
			continue
		var normal: Array = []
		var mirrored: Array = []
		for f in d.get_files():
			var fn := f.trim_suffix(".remap")#foiunhegoiueuoguoi fuck fuck war
			if not (fn.ends_with(".tscn") or fn.ends_with(".scn")):
				continue
			var res := load(dir_path.path_join(fn))
			if res is PackedScene:
				if fn.get_basename().ends_with("_M"):
					mirrored.append(res)
				else:
					normal.append(res)
		if not normal.is_empty():
			_library[sub] = normal
		if not mirrored.is_empty():
			_library_m[sub] = mirrored


func _pick(list: Array) -> PackedScene:
	return list[_rng.randi() % list.size()]


# -------------------------------------------------------------------- Bauen
func clear() -> void:
	for c in _pieces_root.get_children():
		c.queue_free()
	for c in _gates_root.get_children():
		c.queue_free()


func build() -> void:
	clear()
	track_serial += 1
	_episodes_on_track = 0
	stuck_spots.clear()
	if generator.placed_pieces.is_empty():
		push_warning("TrackBuilder3D: Der Generator hat keine Teile geliefert (0 Teile).")

	# Kreuzungszellen: dort liegt unter der Kreuzung eine Gerade -> die nicht bauen,
	var cross_set := {}
	for c in generator.crossing_cells:
		cross_set[c] = true

	var gate_list: Array[Dictionary] = []
	var with_gates := not generator.track_cells.is_empty() and not generator.placed_pieces.is_empty()

	if with_gates:
		gate_list.append(_entry_gate(generator.placed_pieces[0]))   # Gate 0 = Start/Ziel (Eingangskante des ersten Teils)

	var last_index := generator.placed_pieces.size() - 1
	for idx in generator.placed_pieces.size():
		var p: Dictionary = generator.placed_pieces[idx]
		var o: Vector2i = p.origin
		var k := int(p.kind)
		var absorbed: bool = (cross_set.has(o) and p.size == Vector2i.ONE and (k == TrackGenerator.Kind.STRAIGHT or k == TrackGenerator.Kind.CROSSING))
		var node: Node3D = null
		if not absorbed:
			node = _make_piece(p)
			if node != null:
				_pieces_root.add_child(node)
		if with_gates:
			var markers := _find_markers(node)
			if not markers.is_empty():
				gate_list.append_array(_marker_gates(markers, p))
			elif idx != last_index:
				gate_list.append(_exit_gate(p))
			if idx == 0:
				spawn_next_cp = gate_list.size() - (1 if markers.is_empty() else 0)
	
	for c in generator.crossing_cells:
		var cp := {
			"name": "Kreuzung", "kind": TrackGenerator.Kind.CROSSING,
			"origin": c, "size": Vector2i.ONE, "rotation": 0, "mirrored": false,
			"path": [c],
		}
		var cn := _make_piece(cp)
		if cn != null:
			_pieces_root.add_child(cn)

	gate_positions.clear()
	gate_forwards.clear()
	for i in gate_list.size():
		gate_positions.append(gate_list[i].pos)
		gate_forwards.append(gate_list[i].fwd)
		_make_gate(i, gate_list[i].pos, gate_list[i].fwd)
	checkpoint_count = gate_list.size()
	_compute_track_length()
	spawn_next_cp = spawn_next_cp % maxi(checkpoint_count, 1)

	_episode_time = 0.0
	if with_gates:
		call_deferred("_place_cars")

	print("TrackBuilder3D: %d Teile, %d Checkpoints gebaut." % [generator.placed_pieces.size(), checkpoint_count])
	frame_camera()


func frame_camera() -> void:
	if camera == null or camera_follow_active:
		return
	camera.position = Vector3(320, 300, 200)
	camera.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
	camera.make_current()


func _make_piece(p: Dictionary) -> Node3D:
	var piece_name: String = p.name
	var mirrored: bool = p.mirrored
	var rot_steps: int = p.rotation
	if int(p.kind) == TrackGenerator.Kind.CROSSING:
		mirrored = false
		rot_steps = 0
	var node: Node3D = null

	if mirrored and _library_m.has(piece_name):
		node = _pick(_library_m[piece_name]).instantiate() as Node3D
		mirrored = false                           # gespiegelte Szene ist schon richtig
	elif _library.has(piece_name):
		node = _pick(_library[piece_name]).instantiate() as Node3D
	else:
		push_warning("Keine Szene für Teil '%s'." % piece_name)
		return null

	var o: Vector2i = p.origin
	var sz: Vector2i = p.size
	node.position = Vector3((o.x + sz.x * 0.5) * cell_size, 0.0, (o.y + sz.y * 0.5) * cell_size)
	node.rotation_degrees.y = -90.0 * float(rot_steps)
	if mirrored:
		node.scale.z = -1.0
	node.set_meta("piece", p)
	return node



func get_start_transform(slot: int) -> Transform3D:
	var start: Dictionary = generator.placed_pieces[0]
	var line := _entry_gate(start)
	var fwd: Vector3 = line.fwd
	var start_size: Vector2i = start.size
	var piece_len: float = (absf(fwd.x) * start_size.x + absf(fwd.z) * start_size.y) * cell_size

	var cols := maxi(grid_columns, 1)
	var row := floori(float(slot) / cols)
	var col := slot % cols
	var along: float = piece_len - 3.0 - row * row_spacing 
	if along < 1.0:
		push_warning("TrackBuilder3D: start grid is longer than the start piece (slot %d)." % slot)
		along = 1.0
	var side := (col - (cols - 1) * 0.5) * column_spacing
	var right := fwd.cross(Vector3.UP)

	var pos: Vector3 = line.pos + fwd * along + right * side + Vector3(0.0, spawn_height, 0.0)
	var facing := Basis.looking_at(fwd, Vector3.UP)
	if car_front_is_plus_z:
		facing = facing.rotated(Vector3.UP, PI)
	return Transform3D(facing, pos)


func _place_cars() -> void:
	await get_tree().physics_frame
	if car_scene != null:
		var have := _ai_cars().size()
		for i in range(have, car_count):
			var fresh := car_scene.instantiate() as Node3D
			_cars_root.add_child(fresh)
			if not fresh.is_in_group(car_group):
				fresh.add_to_group(car_group)

	var cars := _ai_cars()
	var cluster := -1
	if gate_positions.size() > 6 and randf() < cluster_start_share:
		var rows := ceili(float(cars.size()) / grid_columns)
		var needed := 3.0 + (rows - 1) * row_spacing + 0.5 
		var candidates: Array[int] = []
		for i in range(1, gate_positions.size()):
			if gate_s[i] >= needed:
				candidates.append(i)
		if not candidates.is_empty():
			cluster = candidates[randi() % candidates.size()]

	var slot := 0
	for c in cars:
		var car := c as Node3D
		if car == null:
			continue
		respawn_car(car, slot, cluster, true)
		slot += 1

	_spawn_traffic(cars)


func respawn_car(car: Node3D, slot: int, cluster_gate: int = -1, mass_place: bool = false) -> void:
	var body := car as RigidBody3D
	if body != null:
		body.linear_velocity = Vector3.ZERO
		body.angular_velocity = Vector3.ZERO
	var vehicle := car as VehicleBody3D
	if vehicle != null:
		vehicle.engine_force = 0.0
		vehicle.brake = 0.0
		vehicle.steering = 0.0

	var pose := {}
	for attempt in maxi(spawn_attempts, 1):
		pose = _roll_spawn(slot, cluster_gate, attempt > 0)
		var type: String = pose["type"]
		if mass_place and (type == "grid" or type == "cluster"):
			break
		if _spawn_is_free(car, pose["xf"]):
			break

	car.global_transform = pose["xf"]
	if car.has_method("reset_progress"):
		car.call("reset_progress")
	var first_gate: int = pose["first_gate"]
	if first_gate >= 0:
		car.set("next_cp", first_gate)
	car.set_meta("spawn_type", pose["type"])
	car_respawned.emit(car)


func _roll_spawn(slot: int, cluster_gate: int, force_random: bool) -> Dictionary:
	var xf := get_start_transform(slot)
	var first_gate := -1
	var spawn_type := "grid"
	var can_random := gate_positions.size() > 3

	if cluster_gate > 0 and can_random:
		var cols := maxi(grid_columns, 1)
		var row := floori(float(slot) / cols)
		var col := slot % cols
		var pose := _pose_at_progress(gate_s[cluster_gate] - 3.0 - row * row_spacing)
		var pfwd: Vector3 = pose["fwd"]
		var side := (col - (cols - 1) * 0.5) * column_spacing
		var ppos: Vector3 = pose["pos"] + pfwd.cross(Vector3.UP) * side + Vector3(0.0, spawn_height, 0.0)
		xf = Transform3D(_facing(pfwd, 0.0), ppos)
		first_gate = pose["next"]
		spawn_type = "cluster"
	elif can_random and (force_random or randf() < random_spawn_share):
		first_gate = randi_range(1, gate_positions.size() - 1)
		spawn_type = "random"
		var fwd: Vector3 = gate_forwards[first_gate]
		var lateral := randf_range(-spawn_jitter, spawn_jitter)
		var yaw := randf_range(-spawn_yaw_jitter, spawn_yaw_jitter)
		if randf() < edge_spawn_share:
			lateral = edge_spawn_offset * (1.0 if randf() < 0.5 else -1.0)
			yaw = randf_range(-1.3, 1.3)
			spawn_type += "+edge"
		if randf() < wrong_way_spawn_share:
			yaw += PI
			spawn_type += "+wrongway"
		var pos: Vector3 = gate_positions[first_gate] - fwd * 3.0 + fwd.cross(Vector3.UP) * lateral + Vector3(0.0, spawn_height, 0.0)
		xf = Transform3D(_facing(fwd, yaw), pos)
		if randf() < wall_spawn_share:
			var ws := _wall_spawn(gate_positions[first_gate], fwd)
			if not ws.is_empty():
				xf = ws["xf"]
				spawn_type += "+wall"

	return {"xf": xf, "first_gate": first_gate, "type": spawn_type}



func _spawn_is_free(car: Node3D, xf: Transform3D) -> bool:
	for o in get_tree().get_nodes_in_group(car_group):
		var other := o as Node3D
		if other == null or other == car:
			continue
		var d := other.global_position - xf.origin
		if absf(d.y) < 3.0 and Vector2(d.x, d.z).length() < spawn_clear_radius:
			return false
	return true

# ------------------------------------------------------------- stuck spots
func add_stuck_spot(xf: Transform3D, next_cp: int) -> void:
	stuck_spots.append({"xf": xf, "next_cp": next_cp})
	if stuck_spots.size() > max_stuck_spots:
		stuck_spots.pop_front()


func random_stuck_spot() -> Dictionary:
	if stuck_spots.is_empty():
		return {}
	return stuck_spots[randi() % stuck_spots.size()]

# ------------------------------------------------------------- wall spots
func _wall_spawn(gate_pos: Vector3, fwd: Vector3) -> Dictionary:
	var side := 1.0 if randf() < 0.5 else -1.0
	var dir := fwd.cross(Vector3.UP) * side
	var from := gate_pos + Vector3(0.0, 0.6, 0.0)
	var hit := _wall_ray(from, dir, cell_size)
	if hit.is_empty():
		dir = -dir
		hit = _wall_ray(from, dir, cell_size)
	if hit.is_empty():
		return {}
	var normal: Vector3 = hit["normal"]
	var pos: Vector3 = hit["position"] + normal * wall_spawn_gap
	pos.y = spawn_height
	return {"xf": Transform3D(_facing(dir, randf_range(-0.7, 0.7)), pos)}


func _wall_ray(from: Vector3, dir: Vector3, length: float) -> Dictionary:
	var space := get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(from, from + dir * length)
	var skip: Array[RID] = []
	for c in get_tree().get_nodes_in_group(car_group):
		var body := c as CollisionObject3D
		if body != null:
			skip.append(body.get_rid())
	query.exclude = skip
	var hit := space.intersect_ray(query)
	if hit.is_empty():
		return {}
	var collider = hit.get("collider")
	if collider == null or str(collider.name) != wall_body_name:
		return {}
	return hit

# ------------------------------------------------------------- ai spots
func _ai_cars() -> Array:
	var out: Array = []
	for c in get_tree().get_nodes_in_group(car_group):
		if not c.is_in_group("traffic"):
			out.append(c)
	return out


func _spawn_traffic(ai_cars: Array) -> void:
	for t in get_tree().get_nodes_in_group("traffic"):
		t.queue_free()
	var scene: PackedScene = traffic_scene if traffic_scene != null else car_scene
	if scene == null or ai_cars.is_empty() or track_length <= 0.0:
		return
	if randf() >= traffic_start_share:
		return
	var ref := ai_cars[randi() % ai_cars.size()] as Node3D
	if ref == null:
		return
	var base_s := get_progress(ref) + randf_range(15.0, 30.0)
	var spacing := 15.0
	for i in traffic_count:
		var s := base_s + (traffic_count - 1 - i) * spacing
		var t := float(i) / maxf(traffic_count - 1, 1)
		var speed := lerpf(traffic_speed_max, traffic_speed_min, t) + randf_range(-0.5, 0.5)
		speed = maxf(speed, 0.0)

		var pose := _pose_at_progress(s)
		var tfwd: Vector3 = pose["fwd"]
		var lateral := (-1.5 if i % 2 == 0 else 1.5) + randf_range(-0.5, 0.5)
		var tpos: Vector3 = pose["pos"] + tfwd.cross(Vector3.UP) * lateral + Vector3(0.0, spawn_height, 0.0)
		var tcar := scene.instantiate() as Node3D
		if tcar == null:
			continue
		for c in tcar.get_children():
			if c is AIController3D:
				c.free()
		tcar.add_to_group(car_group)
		tcar.add_to_group("traffic")
		tcar.set("autopilot", true)
		tcar.set("autopilot_speed", speed)
		tcar.set("human_energy_keys", false)
		tcar.set_meta("life", traffic_seconds)
		_cars_root.add_child(tcar)
		tcar.global_transform = Transform3D(_facing(tfwd, 0.0), tpos)
		tcar.call_deferred("set", "next_cp", pose["next"])


func _facing(fwd: Vector3, yaw: float) -> Basis:
	var b := Basis.looking_at(fwd, Vector3.UP).rotated(Vector3.UP, yaw)
	if car_front_is_plus_z:
		b = b.rotated(Vector3.UP, PI)
	return b


func _pose_at_progress(s: float) -> Dictionary:
	var n := gate_positions.size()
	s = fposmod(s, track_length)
	var i := 0
	for k in n:
		if gate_s[k] <= s:
			i = k
	var a: Vector3 = gate_positions[i]
	var b: Vector3 = gate_positions[(i + 1) % n]
	var seg_end: float = track_length
	if i + 1 < n:
		seg_end = gate_s[i + 1]
	var t := clampf((s - gate_s[i]) / maxf(seg_end - gate_s[i], 0.001), 0.0, 1.0)
	var dir := b - a
	dir.y = 0.0
	if dir.length() < 0.001:
		dir = Vector3.FORWARD
	return {"pos": a.lerp(b, t), "fwd": dir.normalized(), "next": (i + 1) % n}



func _physics_process(delta: float) -> void:
	for t in get_tree().get_nodes_in_group("traffic"):
		var left: float = float(t.get_meta("life", 0.0)) - delta
		if left <= 0.0:
			t.queue_free()
		else:
			t.set_meta("life", left)
	if episode_seconds <= 0.0 or generator == null or generator.placed_pieces.is_empty():
		return
	_episode_time += delta
	if _episode_time >= episode_seconds:
		end_episode()


func end_episode() -> void:
	_episode_time = 0.0
	episode_ended.emit()
	_episodes_on_track += 1
	if _episodes_on_track >= maxi(episodes_per_track, 1):
		generator.generate()
		if generator.placed_pieces.is_empty():
			_place_cars()
	else:
		_place_cars()

func _compute_track_length() -> void:
	gate_s.clear()
	var acc := 0.0
	for i in gate_positions.size():
		if i > 0:
			acc += Vector2(gate_positions[i].x - gate_positions[i - 1].x, gate_positions[i].z - gate_positions[i - 1].z).length()
		gate_s.append(acc)
	track_length = acc
	if gate_positions.size() > 1:
		var last := gate_positions[gate_positions.size() - 1]
		var first := gate_positions[0]
		track_length += Vector2(first.x - last.x, first.z - last.z).length()


func get_progress(car: Node3D) -> float:
	var n := gate_positions.size()
	if n < 2 or track_length <= 0.0:
		return 0.0
	var next_gate := int(car.get("next_cp")) % n
	var target_s: float = track_length if next_gate == 0 else gate_s[next_gate]
	var gp := gate_positions[next_gate]
	var d := Vector2(car.global_position.x - gp.x, car.global_position.z - gp.z).length()
	return fposmod(target_s - d, track_length)


func get_neighbors(car: Node3D, max_dist: float) -> Dictionary:
	var out := {"ahead": null, "behind": null}
	if track_length <= 0.0:
		return out
	var my_s := get_progress(car)
	var best_ahead := INF
	var best_behind := INF
	for o in get_tree().get_nodes_in_group(car_group):
		var other := o as Node3D
		if other == null or other == car:
			continue
		var d := fposmod(get_progress(other) - my_s + track_length * 0.5, track_length) - track_length * 0.5
		if d > 0.0 and d < best_ahead and d <= max_dist:
			best_ahead = d
			out["ahead"] = other
		elif d <= 0.0 and -d < best_behind and -d <= max_dist:
			best_behind = -d
			out["behind"] = other
	return out


func get_next_gates(from_index: int, count: int = 3) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var n := gate_positions.size()
	if n == 0:
		return out
	for i in count:
		var idx := (from_index + i) % n
		out.append({"index": idx, "pos": gate_positions[idx], "fwd": gate_forwards[idx]})
	return out


func _find_markers(node: Node3D) -> Array[Marker3D]:
	var out: Array[Marker3D] = []
	if node == null:
		return out
	var holder := node.get_node_or_null(checkpoints_node_name)
	if holder == null:
		return out
	for c in holder.get_children():
		if c is Marker3D:
			out.append(c as Marker3D)
	return out

func _marker_gates(markers: Array[Marker3D], p: Dictionary) -> Array[Dictionary]:
	var entry: Vector3 = _entry_gate(p).pos
	var exit: Vector3 = _exit_gate(p).pos

	var gates: Array[Dictionary] = []
	for m in markers:
		var fwd := m.global_transform.basis.x
		fwd.y = 0.0
		fwd = fwd.normalized()
		gates.append({"pos": m.global_position, "fwd": fwd})
	gates.reverse()
	return gates


func _cell_world(c: Vector2i) -> Vector3:
	return Vector3((c.x + 0.5) * cell_size, 0.0, (c.y + 0.5) * cell_size)

func _piece_polyline_world(p: Dictionary) -> PackedVector3Array:
	var pts := PackedVector3Array()
	var ec: Vector2i = p.entry_cell
	var ed: Vector2i = p.entry_dir
	var xc: Vector2i = p.exit_cell
	var xd: Vector2i = p.exit_dir
	pts.append(_cell_world(ec) + Vector3(ed.x, 0.0, ed.y) * cell_size * 0.5)
	for c in p.path:
		pts.append(_cell_world(c))
	pts.append(_cell_world(xc) + Vector3(xd.x, 0.0, xd.y) * cell_size * 0.5)
	return pts


func _exit_gate(p: Dictionary) -> Dictionary:
	var xc: Vector2i = p.exit_cell
	var xd: Vector2i = p.exit_dir
	var pos := Vector3((xc.x + 0.5 + xd.x * 0.5) * cell_size, 0.0, (xc.y + 0.5 + xd.y * 0.5) * cell_size)
	return {"pos": pos, "fwd": Vector3(xd.x, 0.0, xd.y)}


func _entry_gate(p: Dictionary) -> Dictionary:
	var ec: Vector2i = p.entry_cell
	var ed: Vector2i = p.entry_dir
	var pos := Vector3((ec.x + 0.5 + ed.x * 0.5) * cell_size, 0.0, (ec.y + 0.5 + ed.y * 0.5) * cell_size)
	return {"pos": pos, "fwd": Vector3(-ed.x, 0.0, -ed.y)}


func _make_gate(index: int, pos: Vector3, fwd: Vector3) -> void:
	var width := gate_width if gate_width > 0.0 else cell_size
	var gate := Area3D.new()
	gate.name = "Gate_%d" % index
	gate.collision_layer = 0
	gate.collision_mask = car_collision_mask
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(gate_thickness, gate_height, width)
	shape.shape = box
	gate.add_child(shape)
	_gates_root.add_child(gate)

	var z_axis := fwd.cross(Vector3.UP)
	gate.global_transform = Transform3D(Basis(fwd, Vector3.UP, z_axis), pos + Vector3(0.0, gate_height * 0.5, 0.0))
	gate.body_entered.connect(_on_gate_body_entered.bind(index))

	if debug_gates:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = box.size
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.2, 1.0, 0.3, 0.2) if index == 0 else Color(0.2, 0.8, 1.0, 0.2)
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		bm.material = mat
		mi.mesh = bm
		gate.add_child(mi)
		var lbl := Label3D.new()
		lbl.text = str(index)
		lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		lbl.pixel_size = 0.04
		lbl.position = Vector3(0.0, gate_height * 0.5 + 1.5, 0.0)
		gate.add_child(lbl)


func _on_gate_body_entered(body: Node3D, index: int) -> void:
	if not body.is_in_group(car_group):
		return
	if body.has_method("checkpoint_reached"):
		body.checkpoint_reached(index)
	checkpoint_hit.emit(body, index)


func _box(pos: Vector3, box_size: Vector3, col: Color) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = box_size
	var mat := StandardMaterial3D.new()
	mat.albedo_color = col
	bm.material = mat
	mi.mesh = bm
	mi.position = pos
	return mi


func get_track_points() -> PackedVector3Array:
	var pts := PackedVector3Array()
	for c in generator.track_cells:
		pts.append(Vector3((c.x + 0.5) * cell_size, 0.0, (c.y + 0.5) * cell_size))
	return pts
