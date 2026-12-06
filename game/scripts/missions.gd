extends Node
## Jobs to do: a delivery to a house across the neighbourhood, or a
## checkpoint race along the roads. Each runs a timer, drives the GPS
## waypoint, draws 3D markers, and keeps best times in the map's save.

const SaveState := preload("res://scripts/save_state.gd")

signal started(kind: String)
signal finished(kind: String, seconds: float, best: bool)
signal cancelled

const RACE_CHECKPOINTS := 5
const REACH_RACE := 12.0
const REACH_DELIVERY := 9.0

var kind := ""              # "", "delivery", "race"
var targets: Array[Vector2] = []
var elapsed := 0.0
var text := ""              # one line for the HUD
var notice := ""            # banner on finish (read once by main)
var save: Dictionary = {}

var _main: Node
var _map_name := ""
var _rng := RandomNumberGenerator.new()
var _markers: Array[MeshInstance3D] = []
var _target_name := ""


func setup(main: Node, map_name: String, seed: int = 1) -> void:
	_main = main
	_map_name = map_name
	_rng.seed = seed
	save = SaveState.load_for(map_name)


func _player_pos() -> Vector2:
	var p: Vector3 = _main.car.global_position if _main.in_car else _main.player.global_position
	return Vector2(p.x, p.z)


## Deliver to a front door 150-900 m away (as the crow flies).
func start_delivery() -> bool:
	var doors: Array = _main._builder.door_list
	if doors.is_empty():
		return false
	var here := _player_pos()
	for attempt in 60:
		var dr: Array = doors[_rng.randi() % doors.size()]
		var p: Vector2 = dr[0] + (dr[1] as Vector2) * 2.5
		var d := here.distance_to(p)
		if d < 150.0 or d > 900.0:
			continue
		_begin("delivery", [p])
		_target_name = _main.minimap.nearest_street(p) if _main.minimap != null else ""
		_refresh_text()
		return true
	return false


## Five checkpoints along the roads, each 150-350 m on from the last.
func start_race() -> bool:
	if _main.minimap == null or _main.minimap.graph.size() < 4:
		return false
	var graph = _main.minimap.graph
	var pts: Array[Vector2] = []
	var prev := _player_pos()
	for k in RACE_CHECKPOINTS:
		var picked := false
		for attempt in 80:
			var q: Vector2 = graph.random_point(_rng)
			var d := prev.distance_to(q)
			if d < 150.0 or d > 350.0:
				continue
			var too_close := false
			for other in pts:
				if other.distance_to(q) < 60.0:
					too_close = true
			if too_close or graph.route(prev, q).is_empty():
				continue
			pts.append(q)
			prev = q
			picked = true
			break
		if not picked:
			break
	if pts.size() < 3:
		return false
	_begin("race", pts)
	_refresh_text()
	return true


func _begin(k: String, pts: Array) -> void:
	cancel()
	kind = k
	elapsed = 0.0
	targets.clear()
	for p in pts:
		targets.append(p)
	for i in targets.size():
		_markers.append(_make_marker(targets[i], i == 0))
	_point_gps()
	started.emit(kind)


func cancel() -> void:
	if kind == "":
		return
	kind = ""
	targets.clear()
	for m in _markers:
		m.queue_free()
	_markers.clear()
	text = ""
	if _main.minimap != null:
		_main.minimap.clear_waypoint()
	cancelled.emit()


func _point_gps() -> void:
	if _main.minimap != null and not targets.is_empty():
		_main.minimap.set_waypoint(targets[0])


func _process(delta: float) -> void:
	if kind == "":
		return
	elapsed += delta
	# Spin the markers; keep the GPS on the next one (arrival clears it).
	for m in _markers:
		m.rotate_y(delta * 0.8)
	if _main.minimap != null and not _main.minimap.has_waypoint:
		_point_gps()
	var reach := REACH_RACE if kind == "race" else REACH_DELIVERY
	if _player_pos().distance_to(targets[0]) < reach:
		targets.pop_front()
		var m: MeshInstance3D = _markers.pop_front()
		m.queue_free()
		if not _markers.is_empty():
			_markers[0].set_surface_override_material(0, _marker_material(true))
		if targets.is_empty():
			_finish()
		else:
			_point_gps()
	_refresh_text()


func _finish() -> void:
	var k := kind
	var t := elapsed
	var key := "best_" + k
	var best := not save.has(key) or t < float(save[key])
	if best:
		save[key] = t
	save["done_" + k] = int(save.get("done_" + k, 0)) + 1
	SaveState.save_for(_map_name, save)
	kind = ""
	text = ""
	if _main.minimap != null:
		_main.minimap.clear_waypoint()
	notice = ("DELIVERED" if k == "delivery" else "RACE COMPLETE") + "  %s" % fmt(t) + ("  NEW BEST" if best else "")
	finished.emit(k, t, best)


static func fmt(seconds: float) -> String:
	return "%d:%04.1f" % [int(seconds / 60.0), fmod(seconds, 60.0)]


func _refresh_text() -> void:
	if kind == "":
		text = ""
		return
	var best_s := ""
	if save.has("best_" + kind):
		best_s = "   best %s" % fmt(float(save["best_" + kind]))
	if kind == "delivery":
		text = "Delivery to %s   %s%s" % [_target_name if _target_name != "" else "the marker", fmt(elapsed), best_s]
	else:
		text = "Race   checkpoint %d/%d   %s%s" % [RACE_CHECKPOINTS - targets.size() + 1, RACE_CHECKPOINTS, fmt(elapsed), best_s]


func _marker_material(next: bool) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(1.0, 0.85, 0.2, 0.35) if next else Color(0.4, 0.6, 1.0, 0.22)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.emission_enabled = true
	m.emission = Color(1.0, 0.8, 0.2) if next else Color(0.3, 0.5, 1.0)
	m.emission_energy_multiplier = 1.2
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	return m


func _make_marker(p: Vector2, next: bool) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 3.5
	cyl.bottom_radius = 3.5
	cyl.height = 7.0
	cyl.radial_segments = 16
	cyl.rings = 1
	cyl.cap_top = false
	cyl.cap_bottom = false
	mi.mesh = cyl
	mi.set_surface_override_material(0, _marker_material(next))
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.position = Vector3(p.x, _main.ground_height(p.x, p.y) + 3.5, p.y)
	_main.add_child(mi)
	return mi
