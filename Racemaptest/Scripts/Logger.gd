extends Node
class_name TrainingLogger

@export var enabled: bool = true
@export var run_name: String = "run1"              ## change it when you start a new training
@export var config_check_seconds: float = 30.0     ## how often parameters are checked for changes (simulated seconds)

var config_id: int = 0
var episode_counter: int = 0

const EPISODE_COLUMNS := [
	"car", "track", "spawn", "end", "seconds", "meters", "speed_avg", "wrong_way_pct",
	"wrongway_spawn", "turned_around", "turn_seconds",
	"checkpoints", "laps", "wall_seconds", "wall_entries", "wall_escapes", "contact_reads", "wrong_gates",
	"grip_avg", "e_grip", "e_speed", "e_accel",
	"r_checkpoint", "r_lap", "r_progress", "r_wall_danger", "r_wall_penalty","wall_forced","r_wall_escape", "r_wall_refund", "r_stuck",
	"r_car_contact", "r_car_danger","r_heading", "r_wrong_gate", "r_overtake", "r_overtaken", "r_total", "r_per_min",
]

var _episode_path: String = ""
var _config_path: String = ""
var _last_snapshot: Dictionary = {}
var _timer: float = 0.0


func _ready() -> void:
	add_to_group("training_logger")
	if not enabled:
		return
	var tag := "%s_%d" % [run_name, OS.get_process_id()]
	_episode_path = "F:/Racemaptest/episodes_%s.csv" % tag
	_config_path = "F:/Racemaptest/config_%s.csv" % tag
	print("TrainingLogger: writing to F:/Racemaptest")
	call_deferred("_snapshot_config")


func _physics_process(delta: float) -> void:
	if not enabled:
		return
	_timer += delta
	if _timer >= config_check_seconds:
		_timer = 0.0
		_snapshot_config()



func log_episode(row: Dictionary) -> void:
	if not enabled:
		return
	episode_counter += 1
	var header := "time;config_id;episode;" + ";".join(EPISODE_COLUMNS)
	var cells: Array[String] = [str(int(Time.get_unix_time_from_system())), str(config_id), str(episode_counter)]
	for col in EPISODE_COLUMNS:
		cells.append(_fmt(row.get(col, null)))
	_append(_episode_path, header, ";".join(cells))



func _snapshot_config() -> void:
	var now := _collect()
	var changed: Array[String] = []
	for key in now:
		if not _last_snapshot.has(key) or _last_snapshot[key] != now[key]:
			changed.append(key)
	if changed.is_empty():
		return
	config_id += 1
	var stamp := str(int(Time.get_unix_time_from_system()))
	for key in changed:
		var old: String = _last_snapshot.get(key, "")
		_append(_config_path, "time;config_id;name;old;new",
			"%s;%d;%s;%s;%s" % [stamp, config_id, key, _clean(old), _clean(now[key])])
	_last_snapshot = now
	print("TrainingLogger: config_id ", config_id, " (", changed.size(), " parameters new or changed)")


func _collect() -> Dictionary:
	var out := {}
	var objects := {}

	var builder = get_tree().get_first_node_in_group("track_builder")
	if builder != null:
		objects["builder"] = builder
		if builder.generator != null:
			objects["generator"] = builder.generator
	var field = get_tree().get_first_node_in_group("grip_field")
	if field != null:
		objects["grip_field"] = field

	var ai_count := 0
	for c in get_tree().get_nodes_in_group("car"):
		if c.is_in_group("traffic"):
			continue
		ai_count += 1
		if not objects.has("car"):
			objects["car"] = c
			for child in c.get_children():
				if child is AIController3D:
					objects["controller"] = child

	for key in objects:
		var o: Object = objects[key]
		for p in o.get_property_list():
			var usage := int(p["usage"])
			if (usage & PROPERTY_USAGE_EDITOR) != 0 and (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) != 0:
				out["%s.%s" % [key, p["name"]]] = str(o.get(p["name"]))

	out["engine.physics_ticks_per_second"] = str(Engine.physics_ticks_per_second)
	out["engine.time_scale"] = str(Engine.time_scale)
	out["ai_cars"] = str(ai_count)
	return out


func _append(path: String, header: String, line: String) -> void:
	var f: FileAccess
	if FileAccess.file_exists(path):
		f = FileAccess.open(path, FileAccess.READ_WRITE)
		if f == null:
			return
		f.seek_end()
	else:
		f = FileAccess.open(path, FileAccess.WRITE)
		if f == null:
			return
		f.store_line(header)
	f.store_line(line)
	f.close()


func _fmt(v) -> String:
	if v == null:
		return ""
	if v is bool:
		return "1" if v else "0"
	if v is float:
		var text := String.num(v, 4)
		return text.replace(".", ",")
	return _clean(str(v))


func _clean(text: String) -> String:
	return text.replace(";", ",").replace("\n", " ")
