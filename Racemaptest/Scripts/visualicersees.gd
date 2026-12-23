extends Node3D
# Shows what the AI vision

@export var enabled: bool = true
@export var gate_count: int = 3
@export var show_label: bool = true
@export var show_obs: bool = true
@export var ai_controller: Node            ## optional, found automatically
@export var sensor: Node3D                 ## optional: the RayCastSensor3D, found by name if empty
@export var sensor2: Node3D                 ## optional: the RayCastSensor3D, found by name if empty

var car = null
var _mesh := ImmediateMesh.new()
var _mi := MeshInstance3D.new()
var _mat := StandardMaterial3D.new()
var _label := Label3D.new()
var _rays: Array[Node] = []
var _rays2: Array[Node] = []


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		queue_free()
		return
	car = get_parent()
	for c in car.get_children():
		if ai_controller == null and c is AIController3D:
			ai_controller = c
	if sensor == null:
		sensor = car.get_node_or_null("RayCastautorund")
	if sensor2 == null:
		sensor2 = car.get_node_or_null("RayCastwandvorne")

	_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_mat.vertex_color_use_as_albedo = true
	_mat.no_depth_test = true
	_mi.mesh = _mesh
	_mi.top_level = true
	_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_mi)

	_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_label.pixel_size = 0.02
	_label.font_size = 24
	_label.no_depth_test = true
	_label.position = Vector3(0.0, 3.5, 0.0)
	add_child(_label)
	_apply_enabled()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F2:
		enabled = not enabled
		_apply_enabled()


func _apply_enabled() -> void:
	_mi.visible = enabled
	_label.visible = enabled and show_label
	set_process(enabled)


func _process(_delta: float) -> void:
	if car == null:
		return
	var track = get_tree().get_first_node_in_group("track_builder")
	var fwd := _car_forward(track)
	var right := fwd.cross(Vector3.UP).normalized()
	var p: Vector3 = car.global_position + Vector3.UP * 0.5

	_mesh.clear_surfaces()
	_mesh.surface_begin(Mesh.PRIMITIVE_LINES, _mat)


	_line(p, p + fwd * 5.0, Color.BLUE)
	_line(p, p + right * 2.5, Color.RED)
	var vel := Vector3.ZERO
	var body := car as RigidBody3D
	if body != null:
		vel = body.linear_velocity
	_line(p, p + vel * 0.3, Color.WHITE)


	var dist := 0.0
	var cp_text := "no track"
	if track != null and not track.gate_positions.is_empty():
		var cols: Array = [Color.GREEN, Color.YELLOW, Color.ORANGE_RED, Color.HOT_PINK, Color.BLACK]
		var gates: Array = track.get_next_gates(car.next_cp, gate_count)
		for i in gates.size():
			var g = gates[i]
			var col: Color = cols[i % cols.size()]
			var gp: Vector3 = g.pos + Vector3.UP * 0.5
			_line(p, gp, col)
			_line(gp, gp + g.fwd * 4.0, col)
			_line(gp, gp + Vector3.UP * 6.0, col)
			if i == 0:
				var d: Vector3 = car.global_position - g.pos
				dist = Vector2(d.x, d.z).length()
		cp_text = "%d / %d" % [car.next_cp, track.checkpoint_count]


	var hits := 0
	var gate_hits := 0
	
	if sensor != null:
		if _rays.is_empty():
			_rays = sensor.find_children("*", "RayCast3D", true, false)
		for r in _rays:
			var ray := r as RayCast3D
			if ray == null:
				continue
			var was_enabled := ray.enabled
			ray.enabled = true
			ray.force_raycast_update()
			var from := ray.global_position
			if ray.is_colliding():
				hits += 1
				var col := Color.RED
				if ray.get_collider() is Area3D:
					gate_hits += 1
					col = Color.MAGENTA
				_line(from, ray.get_collision_point(), col)
			else:
				_line(from, ray.to_global(ray.target_position), Color(0.2, 0.9, 0.2))
			ray.enabled = was_enabled
	if sensor2 != null:
			if _rays2.is_empty():
				_rays2 = sensor2.find_children("*", "RayCast3D", true, false)
			for r in _rays2:
				var ray := r as RayCast3D
				if ray == null:
					continue
				
				var was_enabled := ray.enabled
				ray.enabled = true
				ray.force_raycast_update()
				var from := ray.global_position
				if ray.is_colliding():
					hits += 1
					var col := Color.RED
					if ray.get_collider() is Area3D:
						gate_hits += 1
						col = Color.MAGENTA
					_line(from, ray.get_collision_point(), col)
				else:
					_line(from, ray.to_global(ray.target_position), Color(0.2, 0.9, 0.2))
				ray.enabled = was_enabled

	_mesh.surface_end()

	var speed := vel.dot(fwd)
	var txt := "next gate %s\n" % cp_text
	txt += "dist %.1f m  speed %.1f m/s\n" % [dist, speed]
	var grip_value = car.get("current_grip")
	if grip_value != null:
		txt += "grip %.2f\n" % grip_value
	var energy_value = car.get("energy")
	if energy_value != null:
		txt += "energy grip/speed/accel %d / %d / %d %%\n" % [int(round(energy_value.x * 100.0)), int(round(energy_value.y * 100.0)), int(round(energy_value.z * 100.0))]
	
	if ai_controller != null:
		#txt += "reward %.2f\n" % ai_controller.reward
		if show_obs:
			var obs: Array = ai_controller.get_obs()["obs"]
			for i in mini(obs.size(), 14):
				txt += "%5.2f " % obs[i]
				if i == 1 or (i > 1 and (i - 1) % 4 == 0):
					txt += "\n"
	_label.text = txt


func _line(a: Vector3, b: Vector3, col: Color) -> void:
	_mesh.surface_set_color(col)
	_mesh.surface_add_vertex(a)
	_mesh.surface_set_color(col)
	_mesh.surface_add_vertex(b)


func _car_forward(track) -> Vector3:
	var plus_z: bool = true
	if track != null:
		plus_z = track.car_front_is_plus_z
	var b: Basis = car.global_transform.basis
	return (b.z if plus_z else -b.z).normalized()
