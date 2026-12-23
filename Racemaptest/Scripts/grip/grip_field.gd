extends Node3D
class_name GripField

signal changed

@export var enabled: bool = true
@export var min_grip: float = 0.15              ## grip on full ice
@export var noise_frequency: float = 0.01       ## per meter: lower = bigger patches (0.01 -> ~100 m features)
@export_range(-1.0, 1.0, 0.01) var threshold: float = 0.3     ## noise above this = slippery. Higher = fewer patches
@export_range(0.01, 1.0, 0.01) var softness: float = 0.15     ## width of the patch edge (in noise units)
@export var asphalt_above: float = 0.7          ## grip >= this -> "asphalt"
@export var ice_below: float = 0.4              ## grip <  this -> "ice", in between -> "wet"
@export var reseed_on_new_track: bool = true
@export var min_slippery_share: float = 0.04    ## at least this share of the track must be slippery ...
@export var max_slippery_share: float = 0.25    ## ... and at most this much
@export var overlay_key: Key = KEY_F4
@export var overlay_visible: bool = false

var _noise := FastNoiseLite.new()
var _overlay := MeshInstance3D.new()
var _builder = null


func _ready() -> void:
	add_to_group("grip_field")
	_noise.noise_type = FastNoiseLite.TYPE_PERLIN
	_noise.fractal_type = FastNoiseLite.FRACTAL_NONE
	_noise.seed = randi()
	_noise.frequency = noise_frequency
	add_child(_overlay)
	_overlay.visible = false
	_connect_builder.call_deferred()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == overlay_key:
		overlay_visible = not overlay_visible
		_rebuild_overlay()


func _connect_builder() -> void:
	_builder = get_tree().get_first_node_in_group("track_builder")
	if _builder != null and _builder.generator != null:
		_builder.generator.track_generated.connect(_on_track_generated)
	_reseed()


func _on_track_generated(_cells) -> void:
	if reseed_on_new_track:
		_reseed()
	else:
		changed.emit()


func get_grip(world_pos: Vector3) -> float:
	if not enabled:
		return 1.0
	var n := _noise.get_noise_2d(world_pos.x, world_pos.z)
	var t := smoothstep(threshold, threshold + softness, n)
	return lerpf(1.0, min_grip, t)

func get_surface(grip: float) -> StringName:
	if grip >= asphalt_above:
		return &"asphalt"
	if grip < ice_below:
		return &"ice"
	return &"wet"


func _reseed() -> void:
	_noise.frequency = noise_frequency
	for i in 30:
		_noise.seed = randi()
		var share := _slippery_share()
		if share < 0.0 or (share >= min_slippery_share and share <= max_slippery_share):
			break
	_rebuild_overlay()
	changed.emit()


func _slippery_share() -> float:
	if _builder == null or _builder.generator == null:
		return -1.0
	var cells: Array = _builder.generator.track_cells
	if cells.is_empty():
		return -1.0
	var cs: float = _builder.cell_size
	var bad := 0
	for c in cells:
		var g := get_grip(Vector3((c.x + 0.5) * cs, 0.0, (c.y + 0.5) * cs))
		if g < asphalt_above:
			bad += 1
	return float(bad) / cells.size()


# -------------------------------------------------------------------- Overlay
func _rebuild_overlay() -> void:#llm unterstützt
	_overlay.visible = overlay_visible
	if not overlay_visible or _builder == null or _builder.generator == null:
		return

	var area := Vector2(_builder.generator.grid_size) * float(_builder.cell_size)
	var w := 160
	var h := maxi(int(round(w * area.y / area.x)), 1)
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	for y in h:
		for x in w:
			var wp := Vector3((x + 0.5) / w * area.x, 0.0, (y + 0.5) / h * area.y)
			var a := clampf((1.0 - get_grip(wp)) * 0.8, 0.0, 0.8)
			img.set_pixel(x, y, Color(0.45, 0.8, 1.0, a))

	var mat := StandardMaterial3D.new()
	mat.albedo_texture = ImageTexture.create_from_image(img)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var quad := QuadMesh.new()
	quad.size = area
	quad.material = mat
	_overlay.mesh = quad
	_overlay.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
	_overlay.position = Vector3(area.x * 0.5, 0.4, area.y * 0.5)
