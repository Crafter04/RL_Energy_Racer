extends MeshInstance3D

@export var asphalt_material: Material
@export var wet_material: Material
@export var ice_material: Material


func _ready() -> void:
	_connect_field.call_deferred()


func _connect_field() -> void:
	var field = get_tree().get_first_node_in_group("grip_field")
	if field == null:
		return
	if not field.changed.is_connected(_update):
		field.changed.connect(_update)
	_update()


func _update() -> void:
	var field = get_tree().get_first_node_in_group("grip_field")
	if field == null:
		return
	var grip: float = field.get_grip(global_position)
	var surface: StringName = field.get_surface(grip)

	var mat: Material = asphalt_material
	if surface == &"ice":
		mat = ice_material
	elif surface == &"wet":
		mat = wet_material if wet_material != null else asphalt_material
	material_override = mat
