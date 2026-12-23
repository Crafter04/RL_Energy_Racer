extends Node2D
class_name TrackGenerator
# Modified Dungeon-Generator

signal track_generated(cells: Array[Vector2i])

enum Kind { STRAIGHT, CURVE, CROSSING, SPECIAL }

@export_group("Raster")
@export var grid_size: Vector2i = Vector2i(32, 20)
@export var cell_px: int = 32

@export_group("Wegpunkte")
@export var waypoint_count: int = 3
@export var waypoint_min_dist: int = 7      ## Mindestabstand der Wegpunkte (Zellen)
@export var waypoint_radius: int = 2        ## ab wann gilt ein Wegpunkt als erreicht
@export_range(0.0, 3.0) var aim_strength: float = 0.6  ## 0 = blind, hoch = zielt stark

@export_group("Fundus")
@export var max_crossings: int = 4
@export var start_piece_name: String = "Lange Gerade"

@export_group("Suche")
@export var seed_value: int = 0             ## 0 = jedes Mal zufällig
@export var max_pieces: int = 90
@export var max_steps: int = 6000
@export var max_branching: int = 3
@export var max_attempts: int = 60
@export var use_fallback_track: bool = true    ## no track found: reuse the last good one, else a simple built-in loop

@export_group("Debug")
@export var draw_debug: bool = true         ## 2D-Übersicht zeichnen
@export var show_waypoints: bool = true

# ------------------------------------------------------------------ Ergebnis
var placed_pieces: Array[Dictionary] = []   # platzierte Teile (für Szenen/TileMap)
var track_cells: Array[Vector2i] = []       # geordneter Streckenverlauf (geschlossen)
var crossing_cells: Array[Vector2i] = []    # Zellen, die zweimal befahren werden
var waypoints: Array[Vector2i] = []

# ------------------------------------------------------------------- Intern
class PieceDef:
	var name: String
	var kind: int
	var size: Vector2i
	var entry_cell: Vector2i
	var entry_dir: Vector2i
	var exit_cell: Vector2i
	var exit_dir: Vector2i
	var path: Array[Vector2i] = []
	var weight: float = 1.0

class PieceVariant:
	var def: PieceDef
	var mirror: bool
	var rot: int
	var kind: int
	var size: Vector2i
	var entry_cell: Vector2i
	var entry_dir: Vector2i
	var exit_cell: Vector2i
	var exit_dir: Vector2i
	var path: Array[Vector2i] = []
	var single: bool           # 1x1 Gerade/Kreuzung (darf kreuzen)
	var axis: int              # 1 = waagrecht, 2 = senkrecht

var _rng := RandomNumberGenerator.new()
var _pool: Array[PieceDef] = []
var _variants: Array[PieceVariant] = []
var _start_def: PieceDef
var _last_good: Dictionary = {}

var _occ: Dictionary = {}                   # Vector2i -> {mask, kind}
var _placements: Array[Dictionary] = []
var _crossings: int = 0
var _steps: int = 0
var _close_cell: Vector2i
var _close_dir: Vector2i
var _pool_view: bool = false                # F1: alle Teile anzeigen
var _view_size: Vector2i = Vector2i(32, 20)
var _base_scale: Vector2 = Vector2.ONE


func _ready() -> void:
	_base_scale = scale
	_build_pool()
	generate()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_accept"):
		generate()
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F1:
		# F1: alle Teile des Fundus (alle Drehungen/Spiegelungen) einmal anzeigen
		if _pool_view:
			generate()
		else:
			show_pool()


#====================================================================================================================================
func _build_pool() -> void:
	_pool.clear()
	var L := Vector2i.LEFT
	var R := Vector2i.RIGHT
	var D := Vector2i.DOWN
	var U := Vector2i.UP
	#       Name             Art            Größe           Eingang             Ausgang        Pfad (Fahrtreihenfolge)  Gewicht
	add_piece("Gerade",       Kind.STRAIGHT, Vector2i(1, 1), Vector2i(0, 0), L, Vector2i(0, 0), R, [Vector2i(0, 0)], 6.0)
	add_piece("Kurve",        Kind.CURVE,    Vector2i(1, 1), Vector2i(0, 0), L, Vector2i(0, 0), D, [Vector2i(0, 0)], 4.0)
	add_piece("Kreuzung",     Kind.CROSSING, Vector2i(1, 1), Vector2i(0, 0), L, Vector2i(0, 0), R, [Vector2i(0, 0)], 1.2)

	add_piece("Lange Gerade", Kind.SPECIAL,  Vector2i(3, 1), Vector2i(0, 0), L, Vector2i(2, 0), R,
		[Vector2i(0, 0), Vector2i(1, 0), Vector2i(2, 0)], 1.5)
	add_piece("Schikane",     Kind.SPECIAL,  Vector2i(3, 2), Vector2i(0, 0), L, Vector2i(2, 1), R,
		[Vector2i(0, 0), Vector2i(1, 0), Vector2i(1, 1), Vector2i(2, 1)], 1.2)
	add_piece("Haarnadel",    Kind.SPECIAL,  Vector2i(3, 2), Vector2i(0, 0), L, Vector2i(0, 1), L,
		[Vector2i(0, 0), Vector2i(1, 0), Vector2i(2, 0), Vector2i(2, 1), Vector2i(1, 1), Vector2i(0, 1)], 0.8)
	add_piece("Lange Kurve",  Kind.SPECIAL,  Vector2i(2, 3), Vector2i(0, 0), L, Vector2i(1, 2), D,
		[Vector2i(0, 0), Vector2i(1, 0), Vector2i(1, 1), Vector2i(1, 2)], 1.2)
	add_piece("Kehre",        Kind.SPECIAL,  Vector2i(3, 3), Vector2i(0, 0), L, Vector2i(0, 2), L,
		[Vector2i(0, 0), Vector2i(1, 0), Vector2i(2, 0), Vector2i(2, 1), Vector2i(2, 2), Vector2i(1, 2), Vector2i(0, 2)], 0.6)
	#add_piece("Runde",    Kind.SPECIAL,  Vector2i(3, 3), Vector2i(0, 0), U, Vector2i(0, 0), L,
	#	[Vector2i(0, 0), Vector2i(1, 0), Vector2i(2, 0), Vector2i(2, 1), Vector2i(2, 2), Vector2i(1, 2), Vector2i(0, 2), Vector2i(0, 1), Vector2i(0, 0)], 1.0)
	_build_variants()



func add_piece(p_name: String, p_kind: int, p_size: Vector2i, p_entry_cell: Vector2i,
p_entry_dir: Vector2i, p_exit_cell: Vector2i, p_exit_dir: Vector2i, p_path: Array, p_weight: float) -> void:
	var d := PieceDef.new()
	d.name = p_name
	d.kind = p_kind
	d.size = p_size
	d.entry_cell = p_entry_cell
	d.entry_dir = p_entry_dir
	d.exit_cell = p_exit_cell
	d.exit_dir = p_exit_dir
	for c in p_path:
		d.path.append(c)
	d.weight = p_weight
	_pool.append(d)


func _build_variants() -> void:
	_variants.clear()
	_start_def = null
	for def in _pool:
		if def.name == start_piece_name:
			_start_def = def
		var seen := {}
		for m in 2:
			for r in 4:
				var v := _make_variant(def, m == 1, r)
				var id := "%s|%s|%s|%s|%s|%s" % [v.size, v.entry_cell, v.entry_dir, v.exit_cell, v.exit_dir, v.path]
				if seen.has(id):
					continue
				seen[id] = true
				_variants.append(v)
	if _start_def == null:
		push_error("Startteil '%s' nicht im Fundus." % start_piece_name)


func _xf(v: Vector2i, mirror: bool, rot: int) -> Vector2i:
	if mirror:
		v = Vector2i(v.x, -v.y)
	for i in rot:
		v = Vector2i(-v.y, v.x)
	return v


func _make_variant(def: PieceDef, mirror: bool, rot: int) -> PieceVariant:
	var corners: Array[Vector2i] = [
		Vector2i(0, 0), Vector2i(def.size.x - 1, 0),
		Vector2i(0, def.size.y - 1), def.size - Vector2i.ONE]
	var mn := Vector2i(1000000, 1000000)
	var mx := Vector2i(-1000000, -1000000)
	for c in corners:
		var t := _xf(c, mirror, rot)
		mn = Vector2i(mini(mn.x, t.x), mini(mn.y, t.y))
		mx = Vector2i(maxi(mx.x, t.x), maxi(mx.y, t.y))

	var v := PieceVariant.new()
	v.def = def
	v.mirror = mirror
	v.rot = rot
	v.kind = def.kind
	v.size = mx - mn + Vector2i.ONE
	v.entry_cell = _xf(def.entry_cell, mirror, rot) - mn
	v.entry_dir = _xf(def.entry_dir, mirror, rot)
	v.exit_cell = _xf(def.exit_cell, mirror, rot) - mn
	v.exit_dir = _xf(def.exit_dir, mirror, rot)
	for p in def.path:
		v.path.append(_xf(p, mirror, rot) - mn)
	v.single = def.size == Vector2i.ONE and (def.kind == Kind.STRAIGHT or def.kind == Kind.CROSSING)
	v.axis = 1 if v.entry_dir.x != 0 else 2
	return v


# ===================================================================================================================
#  GENERIERUNG
func generate() -> void:
	if _variants.is_empty():
		_build_pool()
	_pool_view = false
	_view_size = grid_size
	scale = _base_scale
	if seed_value != 0:
		_rng.seed = seed_value
	else:
		_rng.randomize()

	for i in max_attempts:
		if _try_generate():
			_remember_good_track()
			track_generated.emit(track_cells)
			queue_redraw()
			return

	push_warning("Keine gültige Strecke gefunden – Raster vergrößern, Wegpunkte reduzieren oder max_steps erhöhen.")
	if use_fallback_track:
		var how := ""
		if _restore_last_good():
			how = "last good track"
		elif _build_fallback_loop():
			how = "built-in loop"
		if how != "":
			print("TrackGenerator: no track found, using the ", how, ".")
			track_generated.emit(track_cells)
			queue_redraw()
			return
	placed_pieces.clear()
	track_cells.clear()
	queue_redraw()


func _try_generate() -> bool:
	_occ.clear()
	_placements.clear()
	_crossings = 0
	_steps = 0
	placed_pieces.clear()
	track_cells.clear()
	crossing_cells.clear()
	waypoints.clear()

	# --- Startteil zufällig setzen
	var starts: Array[PieceVariant] = []
	for v in _variants:
		if v.def == _start_def:
			starts.append(v)
	if starts.is_empty():
		return false
	var sv: PieceVariant = starts[_rng.randi() % starts.size()]
	var max_x := grid_size.x - sv.size.x - 2
	var max_y := grid_size.y - sv.size.y - 2
	if max_x < 2 or max_y < 2:
		return false
	var so := Vector2i(_rng.randi_range(2, max_x), _rng.randi_range(2, max_y))

	_close_cell = so + sv.entry_cell + sv.entry_dir   # hier muss das letzte Teil enden
	_close_dir = -sv.entry_dir                        # und in diese Richtung hinausführen
	var first_exit := so + sv.exit_cell
	if not _in_bounds(_close_cell) or not _in_bounds(first_exit + sv.exit_dir):
		return false

	_apply(sv, so)
	_placements.append({"v": sv, "origin": so})


	var start_center := so + sv.size / 2
	var wps := _make_waypoints(start_center)
	if wps.size() < waypoint_count:
		return false
	waypoints = _order_waypoints(start_center, wps)

	if not _extend(first_exit, sv.exit_dir, 0, 1):
		return false

	_finish()
	return true


func _extend(exit_cell: Vector2i, exit_dir: Vector2i, ti: int, depth: int) -> bool:
	_steps += 1
	if _steps > max_steps or depth > max_pieces:
		return false

	var next_cell := exit_cell + exit_dir
	var req_entry := -exit_dir
	var closing := ti >= waypoints.size()
	var target: Vector2i = _close_cell if closing else waypoints[ti]
	var aim := aim_strength * (2.0 if closing else 1.0)
	var d_before := _manhattan(exit_cell, target)

	var cands: Array = []
	for vi in _variants.size():
		var v := _variants[vi]
		if v.entry_dir != req_entry or v.def.weight <= 0.0:
			continue
		if v.kind == Kind.CROSSING and _crossings >= max_crossings:
			continue
		var origin := next_cell - v.entry_cell
		if not _can_place(v, origin):
			continue

		var ex := origin + v.exit_cell
		var closes := closing and ex == _close_cell and v.exit_dir == _close_dir
		if not closes and not _exit_ok(ex + v.exit_dir, v.exit_dir):
			continue

		var gain := d_before - _manhattan(ex, target)
		var w := v.def.weight * exp(aim * float(gain) / 3.0)
		var key := pow(maxf(_rng.randf(), 0.000001), 1.0 / w)
		cands.append([key, vi, origin, closes])

	cands.sort_custom(func(a, b): return a[0] > b[0])

	var tries := 0
	for c in cands:
		if tries >= max_branching:
			break
		tries += 1

		var v: PieceVariant = _variants[c[1]]
		var origin: Vector2i = c[2]
		var undo := _apply(v, origin)
		_placements.append({"v": v, "origin": origin})

		if c[3]:
			return true

		var nti := ti
		if not closing and _touches(v, origin, waypoints[ti]):
			nti = ti + 1

		if _extend(origin + v.exit_cell, v.exit_dir, nti, depth + 1):
			return true

		_placements.pop_back()
		_undo(undo)

	return false


func _can_place(v: PieceVariant, origin: Vector2i) -> bool:
	for x in v.size.x:
		for y in v.size.y:
			var c := origin + Vector2i(x, y)
			if not _in_bounds(c):
				return false
			if _occ.has(c):
				if v.kind != Kind.CROSSING:
					return false
				var cd: Dictionary = _occ[c]
				if cd.kind != Kind.STRAIGHT or cd.mask != 3 - v.axis:
					return false
			elif v.kind == Kind.CROSSING:
				return false
	return true


func _exit_ok(c: Vector2i, dir: Vector2i) -> bool:
	if not _in_bounds(c):
		return false
	if not _occ.has(c):
		return true
	if max_crossings <= 0 or _crossings >= max_crossings:
		return false
	var cd: Dictionary = _occ[c]
	var axis := 1 if dir.x != 0 else 2
	return cd.kind == Kind.STRAIGHT and cd.mask == 3 - axis


func _apply(v: PieceVariant, origin: Vector2i) -> Dictionary:
	var cells: Array = []
	var dcross := 0
	for x in v.size.x:
		for y in v.size.y:
			var c := origin + Vector2i(x, y)
			var old = _occ.get(c, null)
			cells.append([c, old.duplicate() if old != null else null])

			var nd: Dictionary
			if v.single:
				if old == null:
					nd = {"mask": v.axis, "kind": v.kind}
				else:
					nd = {"mask": 3, "kind": Kind.CROSSING}
			else:
				nd = {"mask": 3, "kind": v.kind}

			var was_cross: bool = old != null and old.kind == Kind.CROSSING
			if nd.kind == Kind.CROSSING and not was_cross:
				dcross += 1
			_occ[c] = nd
	_crossings += dcross
	return {"cells": cells, "dcross": dcross}


func _undo(u: Dictionary) -> void:
	for e in u.cells:
		if e[1] == null:
			_occ.erase(e[0])
		else:
			_occ[e[0]] = e[1]
	_crossings -= u.dcross


func _touches(v: PieceVariant, origin: Vector2i, target: Vector2i) -> bool:
	for q in v.path:
		if _manhattan(origin + q, target) <= waypoint_radius:
			return true
	return false


# ------------------------------------------------------------------ Wegpunkte
func _make_waypoints(start_cell: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if grid_size.x < 6 or grid_size.y < 6:
		return out
	var tries := 0
	while out.size() < waypoint_count and tries < 300:
		tries += 1
		var c := Vector2i(_rng.randi_range(2, grid_size.x - 3), _rng.randi_range(2, grid_size.y - 3))
		if _manhattan(c, start_cell) < waypoint_min_dist:
			continue
		var ok := true
		for o in out:
			if _manhattan(c, o) < waypoint_min_dist:
				ok = false
				break
		if ok:
			out.append(c)
	return out


func _order_waypoints(start_cell: Vector2i, wps: Array[Vector2i]) -> Array[Vector2i]:
	var center := Vector2(start_cell)
	for w in wps:
		center += Vector2(w)
	center /= float(wps.size() + 1)

	var items: Array = [{"c": start_cell, "a": (Vector2(start_cell) - center).angle(), "s": true}]
	for w in wps:
		items.append({"c": w, "a": (Vector2(w) - center).angle(), "s": false})
	items.sort_custom(func(a, b): return a.a < b.a)

	var si := 0
	for i in items.size():
		if items[i].s:
			si = i
	var out: Array[Vector2i] = []
	for k in range(1, items.size()):
		out.append(items[(si + k) % items.size()].c)
	if _rng.randf() < 0.5:
		out.reverse()
	return out



# ------------------------------------------------------------------ Fallback
func _remember_good_track() -> void:
	_last_good = {
		"placed": placed_pieces.duplicate(true),
		"cells": track_cells.duplicate(),
		"cross": crossing_cells.duplicate(),
		"wps": waypoints.duplicate(),
	}


func _restore_last_good() -> bool:
	if _last_good.is_empty():
		return false
	placed_pieces.clear()
	placed_pieces.append_array(_last_good["placed"].duplicate(true))
	track_cells.clear()
	track_cells.append_array(_last_good["cells"])
	crossing_cells.clear()
	crossing_cells.append_array(_last_good["cross"])
	waypoints.clear()
	waypoints.append_array(_last_good["wps"])
	return true


func _place_variant(def_name: String, cell: Vector2i, travel_in: Vector2i, travel_out: Vector2i) -> bool:
	for v in _variants:
		if v.def.name == def_name and not v.mirror and v.entry_dir == -travel_in and v.exit_dir == travel_out:
			var origin := cell - v.entry_cell
			_apply(v, origin)
			_placements.append({"v": v, "origin": origin})
			return true
	return false


# Simple Notfall-Strecke Rechteck - nutzt nur Kurven und Grade also sehr teil arm
func _build_fallback_loop() -> bool:
	if _start_def == null:
		return false
	var w := mini(grid_size.x - 4, 18)
	var h := mini(grid_size.y - 4, 10)
	if w < _start_def.size.x + 3 or h < 3:
		return false
	var xl := int((grid_size.x - w) * 0.5)
	var yt := int((grid_size.y - h) * 0.5)
	var xr := xl + w - 1
	var yb := yt + h - 1

	_occ.clear()
	_placements.clear()
	_crossings = 0
	placed_pieces.clear()
	track_cells.clear()
	crossing_cells.clear()
	waypoints.clear()

	var east := Vector2i.RIGHT
	var south := Vector2i.DOWN
	var west := Vector2i.LEFT
	var north := Vector2i.UP
	var ok := _place_variant(_start_def.name, Vector2i(xl + 1, yt), east, east)
	for cx in range(xl + 1 + _start_def.size.x, xr):
		ok = ok and _place_variant("Gerade", Vector2i(cx, yt), east, east)
	ok = ok and _place_variant("Kurve", Vector2i(xr, yt), east, south)
	for cy in range(yt + 1, yb):
		ok = ok and _place_variant("Gerade", Vector2i(xr, cy), south, south)
	ok = ok and _place_variant("Kurve", Vector2i(xr, yb), south, west)
	for cx in range(xr - 1, xl, -1):
		ok = ok and _place_variant("Gerade", Vector2i(cx, yb), west, west)
	ok = ok and _place_variant("Kurve", Vector2i(xl, yb), west, north)
	for cy in range(yb - 1, yt, -1):
		ok = ok and _place_variant("Gerade", Vector2i(xl, cy), north, north)
	ok = ok and _place_variant("Kurve", Vector2i(xl, yt), north, east)
	if not ok:
		_placements.clear()
		_occ.clear()
		return false

	waypoints.append(Vector2i(xr, yt))
	waypoints.append(Vector2i(xr, yb))
	waypoints.append(Vector2i(xl, yb))
	_finish()
	return track_cells.size() > 4


func _finish() -> void:
	for p in _placements:
		var v: PieceVariant = p.v
		var o: Vector2i = p.origin
		var gpath: Array[Vector2i] = []
		for q in v.path:
			gpath.append(q + o)
		placed_pieces.append({
			"name": v.def.name,
			"kind": v.kind,
			"origin": o,
			"size": v.size,
			"rotation": v.rot,
			"mirrored": v.mirror,
			"entry_cell": v.entry_cell + o,
			"entry_dir": v.entry_dir,
			"exit_cell": v.exit_cell + o,
			"exit_dir": v.exit_dir,
			"path": gpath,
		})
		track_cells.append_array(gpath)

	for c in _occ.keys():
		var cd: Dictionary = _occ[c]
		if cd.kind == Kind.CROSSING and cd.mask == 3:
			crossing_cells.append(c)


# ------------------------------------------------------------- Debug: Fundus
func show_pool() -> void:
	_pool_view = true
	placed_pieces.clear()
	track_cells.clear()
	crossing_cells.clear()
	waypoints.clear()

	var x := 1
	var y := 2
	var row_h := 0
	for def in _pool:
		var first := true
		for v in _variants:
			if v.def != def:
				continue
			if x + v.size.x + 1 > grid_size.x:
				x = 1
				y += row_h + 2
				row_h = 0
			var o := Vector2i(x, y)
			var gpath: Array[Vector2i] = []
			for q in v.path:
				gpath.append(q + o)
			var entry: Dictionary = {
				"name": def.name,
				"kind": v.kind,
				"origin": o,
				"size": v.size,
				"rotation": v.rot,
				"mirrored": v.mirror,
				"entry_cell": v.entry_cell + o,
				"entry_dir": v.entry_dir,
				"exit_cell": v.exit_cell + o,
				"exit_dir": v.exit_dir,
				"path": gpath,
			}
			if first:
				entry["label"] = def.name
				first = false
			placed_pieces.append(entry)
			x += v.size.x + 1
			row_h = maxi(row_h, v.size.y)
		x = 1
		y += row_h + 2
		row_h = 0

	_view_size = Vector2i(grid_size.x, y + 1)
	var vp := get_viewport_rect().size
	var s := minf(1.0, minf(vp.x / float(_view_size.x * cell_px), vp.y / float(_view_size.y * cell_px)))
	scale = _base_scale * s
	track_generated.emit(track_cells)
	queue_redraw()


# ------------------------------------------------------------------- Helfer
func _in_bounds(c: Vector2i) -> bool:
	return c.x >= 0 and c.y >= 0 and c.x < grid_size.x and c.y < grid_size.y


func _manhattan(a: Vector2i, b: Vector2i) -> int:
	return absi(a.x - b.x) + absi(a.y - b.y)


func _cell_center(c: Vector2i) -> Vector2:
	return (Vector2(c) + Vector2(0.5, 0.5)) * cell_px


func get_world_path() -> PackedVector2Array:
	var pts := PackedVector2Array()
	for c in track_cells:
		pts.append(_cell_center(c))
	return pts


func get_world_waypoints() -> PackedVector2Array:
	var pts := PackedVector2Array()
	for w in waypoints:
		pts.append(_cell_center(w))
	return pts


# ================================================================================= DEBUG-ZEICHNUNG
func _kind_color(k: int) -> Color:
	match k:
		Kind.STRAIGHT: return Color(0.17, 0.18, 0.2)
		Kind.CURVE: return Color(0.2, 0.18, 0.22)
		Kind.CROSSING: return Color(0.35, 0.25, 0.12)
		_: return Color(0.15, 0.28, 0.5)


func _piece_polyline(p: Dictionary) -> PackedVector2Array:
	var pts := PackedVector2Array()
	pts.append(_cell_center(p.entry_cell) + Vector2(p.entry_dir) * cell_px * 0.5)
	for c in p.path:
		pts.append(_cell_center(c))
	pts.append(_cell_center(p.exit_cell) + Vector2(p.exit_dir) * cell_px * 0.5)
	return pts


func _draw() -> void:
	if not draw_debug:
		return
	var cs := Vector2(cell_px, cell_px)
	draw_rect(Rect2(Vector2.ZERO, Vector2(_view_size) * cs), Color(0.07, 0.07, 0.09))
	for x in _view_size.x + 1:
		draw_line(Vector2(x * cell_px, 0), Vector2(x * cell_px, _view_size.y * cell_px), Color(1, 1, 1, 0.05))
	for y in _view_size.y + 1:
		draw_line(Vector2(0, y * cell_px), Vector2(_view_size.x * cell_px, y * cell_px), Color(1, 1, 1, 0.05))

	var road_w := cell_px * 0.5
	var edge_w := road_w + 4.0

	for p in placed_pieces:
		var o: Vector2i = p.origin
		var sz: Vector2i = p.size
		draw_rect(Rect2(Vector2(o) * cs, Vector2(sz) * cs).grow(-1.0), _kind_color(p.kind))

	for p in placed_pieces:
		var pts := _piece_polyline(p)
		draw_polyline(pts, Color(0.02, 0.02, 0.02), edge_w)
		for pt in pts:
			draw_circle(pt, edge_w * 0.5, Color(0.02, 0.02, 0.02))
	for p in placed_pieces:
		var pts := _piece_polyline(p)
		draw_polyline(pts, Color(0.5, 0.5, 0.55), road_w)
		for pt in pts:
			draw_circle(pt, road_w * 0.5, Color(0.5, 0.5, 0.55))

	for c in crossing_cells:
		draw_rect(Rect2(Vector2(c) * cs, cs).grow(-2.0), Color(1.0, 0.7, 0.2), false, 2.0)

	if not placed_pieces.is_empty() and not _pool_view:
		var sp: Vector2 = _cell_center(placed_pieces[0].path[0])
		draw_circle(sp, cell_px * 0.22, Color.LIME_GREEN)
		draw_string(ThemeDB.fallback_font, sp + Vector2(-14, -cell_px * 0.35), "START",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color.LIME_GREEN)

	if show_waypoints:
		for i in waypoints.size():
			var wp := _cell_center(waypoints[i])
			draw_circle(wp, cell_px * 0.18, Color(1.0, 0.3, 0.3))
			draw_string(ThemeDB.fallback_font, wp + Vector2(6, -6), str(i + 1),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color(1.0, 0.5, 0.5))

	if _pool_view:
		for p in placed_pieces:
			var ein: Vector2 = _cell_center(p.entry_cell) + Vector2(p.entry_dir) * cell_px * 0.5
			var aus: Vector2 = _cell_center(p.exit_cell) + Vector2(p.exit_dir) * cell_px * 0.5
			draw_circle(ein, cell_px * 0.12, Color.LIME_GREEN)
			draw_circle(aus, cell_px * 0.12, Color(1.0, 0.3, 0.3))
			if p.has("label"):
				draw_string(ThemeDB.fallback_font, Vector2(p.origin) * cs + Vector2(0, -4),
					p.label, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color.WHITE)
