extends Node3D
## Boots the game: input map, lighting, OSM map, player, car, HUD.
##
## Map selection, first match wins:
##   1. command line:  godot --path game -- --map=/abs/path/to/area.osm
##   2. `map_path` export on this node
##   3. the home map: res://maps/herriman.osm, else neighborhood.osm
##   4. any other .osm in res://maps/ (alphabetical), e.g. from fetch_overture.py
##   5. res://maps/sample.osm (synthetic grid that ships with the repo)
## Other maps are reached from the pause menu's Travel buttons.
## A <map>.height file next to the .osm adds terrain.

const OsmData := preload("res://scripts/osm_data.gd")
const MapBuilder := preload("res://scripts/map_builder.gd")
const PlayerScript := preload("res://scripts/player.gd")
const CarScript := preload("res://scripts/car.gd")
const CameraRig := preload("res://scripts/camera_rig.gd")
const Terrain := preload("res://scripts/terrain.gd")
const PropsBuilder := preload("res://scripts/props_builder.gd")
const Pedestrians := preload("res://scripts/pedestrians.gd")
const Traffic := preload("res://scripts/traffic.gd")
const CarMesh := preload("res://scripts/car_mesh.gd")
const Daylight := preload("res://scripts/daylight.gd")
const Minimap := preload("res://scripts/minimap.gd")
const Hud := preload("res://scripts/hud.gd")
const GameAudio := preload("res://scripts/audio.gd")
const PauseMenu := preload("res://scripts/pause_menu.gd")
const Wildlife := preload("res://scripts/wildlife.gd")
const TrafficSignals := preload("res://scripts/traffic_signals.gd")
const Wanted := preload("res://scripts/wanted.gd")
const Missions := preload("res://scripts/missions.gd")
const Collectibles := preload("res://scripts/collectibles.gd")
const Weather := preload("res://scripts/weather.gd")
const Surfaces := preload("res://scripts/surfaces.gd")
const SaveState := preload("res://scripts/save_state.gd")
const SkidMarks := preload("res://scripts/skid_marks.gd")
const Trains := preload("res://scripts/trains.gd")
const AUTOSAVE_S := 20.0
const Ortho := preload("res://scripts/ortho.gd")

const HOME_MAPS := ["res://maps/herriman.osm", "res://maps/neighborhood.osm"]
const SAMPLE_MAP := "res://maps/sample.osm"
const ENTER_DISTANCE := 4.0

@export_file("*.osm") var map_path := ""
## Map chosen from the pause menu; survives the scene reload that loads it.
static var next_map := ""

var player: CharacterBody3D
var car: VehicleBody3D
## Every drivable car in the world (the current one is `car`).
var cars: Array[VehicleBody3D] = []
const MAX_CARS := 6
var rig: Node3D
var hud: Label  # the hint lines (kept for tools); the overlay is `overlay`
var overlay: CanvasLayer
var audio: Node
var pause_menu: CanvasLayer
var wildlife: Node3D = null
var signals: Node3D = null
var wanted: Node = null
var missions: Node = null
var collectibles: Node3D = null
var weather: Node3D = null
var _autosave := AUTOSAVE_S
var skid_marks: MultiMeshInstance3D
var trains: Node3D = null
var _map_name := ""
## Police cruisers on patrol (0 to disable the law).
@export var police_count := 3
## Deer on the open ground (0 to disable).
@export var deer_count := 18
var in_car := false
var map_bounds := Rect2()
var terrain: Terrain = null
var spawn_point := Vector3.ZERO
var _builder: MapBuilder
var props: PropsBuilder = null
var pedestrians: Node3D = null
var traffic: Node3D = null
var daylight: Node = null
var minimap: CanvasLayer = null
## Clock at start, hours (0-24). [ and ] shift it by an hour in play.
@export var start_hour := 10.0
## AI cars on the roads (0 to disable).
@export var traffic_count := 24
## Walkers on the footpaths (0 to disable).
@export var pedestrian_count := 40
@export var player_look_seed := 1


func _ready() -> void:
	_setup_input()
	_setup_environment()

	var path := _resolve_map_path()
	var data := OsmData.new()
	var builder := MapBuilder.new()
	_builder = builder
	var err := data.parse_file(path) if path != "" else ERR_FILE_NOT_FOUND
	if err == OK:
		var height_path := path.get_basename() + ".height"
		if FileAccess.file_exists(height_path):
			terrain = Terrain.new()
			if terrain.load_file(height_path, data) != OK:
				push_warning("Ignoring unreadable terrain %s" % height_path)
				terrain = null
		var ortho := Ortho.new()
		if ortho.load_for(path, data) == OK:
			builder.ortho = ortho
			if terrain != null:
				terrain.ortho = ortho
			print("Aerial photo %dx%d px" % [ortho.width, ortho.height])
		var t0 := Time.get_ticks_msec()
		add_child(builder.build(data, terrain))
		print("Built map in %d ms%s" % [Time.get_ticks_msec() - t0,
			" (terrain %dx%d, base %.0f m)" % [terrain.cols, terrain.rows, terrain.base_elevation] if terrain else ""])
		t0 = Time.get_ticks_msec()
		# Keep the spawn clear of parked cars and trees.
		builder.occupancy.mark_disc(builder.spawn_position.x, builder.spawn_position.z, 9.0, builder.Occupancy.PROP)
		props = PropsBuilder.new()
		add_child(props.build(builder, ground_height, hash(path)))
		print("Props in %d ms: %s" % [Time.get_ticks_msec() - t0, props.stats])
		var heads := PackedVector3Array()
		for xf in props.instances.get("light", []):
			heads.append((xf as Transform3D) * Vector3(0, 6.6, -1.7))
		daylight.set_lamp_positions(heads)
		daylight.add_night_material(props.lamp_material)
		daylight.add_night_material(builder.window_material)
		daylight.add_night_material(CarMesh.headlight_material)
		daylight.add_night_material(CarMesh.taillight_material)
		if pedestrian_count > 0:
			pedestrians = Pedestrians.new()
			pedestrians.name = "Pedestrians"
			pedestrians.setup(builder.road_list, ground_height, pedestrian_count, hash(path))
			add_child(pedestrians)
		if not builder.signal_junctions.is_empty():
			signals = TrafficSignals.new()
			signals.name = "Signals"
			add_child(signals)
			signals.setup(builder.signal_junctions, ground_height, hash(path) + 3)
		if traffic_count > 0:
			traffic = Traffic.new()
			traffic.name = "Traffic"
			traffic.signals = signals
			traffic.setup(builder.road_list, ground_height, traffic_count, hash(path) + 1)
			add_child(traffic)
			traffic.set_night(daylight.is_night)
		if pedestrians != null:
			pedestrians.set_threats([traffic] if traffic != null else [])
			pedestrians.set_crossings(signals, builder.occupancy)
		wanted = Wanted.new()
		wanted.name = "Wanted"
		add_child(wanted)
		wanted.setup(traffic if police_count > 0 else null, police_count)
		wanted.busted.connect(_on_busted)
		if not builder.rail_list.is_empty():
			trains = Trains.new()
			trains.name = "Trains"
			add_child(trains)
			trains.setup(builder.rail_list, ground_height, hash(path) + 8)
		if deer_count > 0:
			wildlife = Wildlife.new()
			wildlife.name = "Wildlife"
			add_child(wildlife)
			wildlife.setup(builder.occupancy, builder.ortho, ground_height, deer_count, hash(path) + 2)
		map_bounds = data.bounds
		print("Loaded %s: %d roads, %d buildings, %d areas (%d skipped)" % [
			path, builder.stats["roads"], builder.stats["buildings"],
			builder.stats["areas"], builder.stats["skipped"]])
	else:
		push_warning("No usable map (%s). Spawning on an empty plane." % path)
		add_child(builder.make_ground(Rect2(-200, -200, 400, 400)))

	rig = CameraRig.new()
	rig.name = "CameraRig"
	add_child(rig)

	skid_marks = SkidMarks.new()
	skid_marks.name = "SkidMarks"
	add_child(skid_marks)
	car = _spawn_car("sedan", Color(0.62, 0.10, 0.09), Transform3D(Basis(Vector3.UP, builder.spawn_yaw), builder.spawn_position + Vector3.UP * 0.6))

	player = PlayerScript.new()
	player.name = "Player"
	player.look_seed = player_look_seed
	player.camera_rig = rig
	add_child(player)
	# Stand on the kerb beside the car.
	var side := Basis(Vector3.UP, builder.spawn_yaw) * Vector3(-3.0, 0.0, 0.0)
	spawn_point = builder.spawn_position + side
	spawn_point.y = ground_height(spawn_point.x, spawn_point.z) + 0.1
	player.global_position = spawn_point
	if props != null and props.bouncers != null:
		props.bouncers.body_entered.connect(func(b: Node) -> void:
			if b == player:
				player.on_trampoline = true)
		props.bouncers.body_exited.connect(func(b: Node) -> void:
			if b == player:
				player.on_trampoline = false)
	player.bounced.connect(func() -> void: audio.boing())

	rig.set_target(player, 4.5, 1.6, false)
	rig.yaw = builder.spawn_yaw
	_register_player_car()
	_build_hud()
	audio = GameAudio.new()
	audio.name = "Audio"
	add_child(audio)
	pause_menu = PauseMenu.new()
	pause_menu.name = "PauseMenu"
	add_child(pause_menu)
	pause_menu.time_chosen.connect(func(h: float) -> void: daylight.hour = h)
	pause_menu.set_maps(available_maps(), _resolve_map_path())
	pause_menu.draw_distance_chosen.connect(set_draw_distance)
	weather = Weather.new()
	weather.name = "Weather"
	add_child(weather)
	weather.setup(daylight, rig, hash(_resolve_map_path()) + 7)
	weather.add_wet_material(Surfaces.material("road"))
	weather.add_wet_material(Surfaces.material("concrete"))
	pause_menu.weather_chosen.connect(func(m: String) -> void:
		if m == "auto":
			weather.set_auto()
		else:
			weather.set_mode(m))
	pause_menu.shadows_toggled.connect(func(on: bool) -> void: daylight.sun.shadow_enabled = on)
	pause_menu.map_chosen.connect(travel_to)
	if map_bounds.size.x > 0.0:
		minimap = Minimap.new()
		minimap.name = "Minimap"
		add_child(minimap)
		minimap.setup(_builder, map_bounds, player, traffic, pedestrians)
		var map_name := path.get_file().get_basename()
		missions = Missions.new()
		missions.name = "Missions"
		add_child(missions)
		missions.setup(self, map_name, hash(path) + 5)
		missions.finished.connect(func(_k: String, _t: float, _b: bool) -> void: overlay.show_notice(missions.notice))
		pause_menu.mission_chosen.connect(func(k: String) -> void:
			if k == "delivery":
				missions.start_delivery()
			elif k == "race":
				missions.start_race()
			elif k == "taxi":
				missions.start_taxi()
			else:
				missions.cancel())
		collectibles = Collectibles.new()
		collectibles.name = "Collectibles"
		add_child(collectibles)
		collectibles.setup(_builder.occupancy, ground_height, map_name, hash(path) + 6)
		collectibles.collected.connect(func(_i: int, n: int, total: int) -> void:
			overlay.show_notice("PACKAGE  %d / %d" % [n, total]))
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	overlay.splash(_place_name(path))
	_map_name = path.get_file().get_basename()
	pause_menu.quit_requested.connect(func() -> void:
		save_session()
		get_tree().quit())
	restore_session()


## Arrested: the car goes back to the spawn repaired, stars are gone.
func _on_busted() -> void:
	overlay.show_busted()
	if in_car:
		car.reset_upright(spawn_point + Vector3.UP)
	else:
		player.global_position = spawn_point + Vector3.UP
		player.velocity = Vector3.ZERO
		car.reset_upright(spawn_point + Vector3.UP + Basis(Vector3.UP, rig.yaw) * Vector3(3.0, 0.0, 0.0))
	daylight.hour = fmod(daylight.hour + 6.0, 24.0)  # a night in the cells


## Did the player's car just run a red light? Checked each frame while
## driving: inside a signalised junction's approach, moving, light red.
func _check_red_light() -> void:
	if signals == null or wanted == null or not in_car:
		return
	var v: float = car.forward_speed()
	if absf(v) < 4.0:
		return
	var p2 := Vector2(car.global_position.x, car.global_position.z)
	var fwd := -car.global_basis.z
	var heading := Vector2(fwd.x, fwd.z).normalized()
	for key in signals.junctions:
		var j: Dictionary = signals.junctions[key]
		var jp: Vector2 = j["arms"][0]["p"]
		var to := jp - p2
		if to.length() > 14.0 or to.length() < 2.0 or to.normalized().dot(heading) < 0.7:
			continue
		if signals.state_for(jp, heading) == "red":
			wanted.report("red_light", car.global_position)
		break


## Scale every culled instance's draw range (1.0 = the built-in ranges).
func set_draw_distance(factor: float) -> void:
	for gi in find_children("*", "GeometryInstance3D", true, false):
		if gi.has_meta("base_range"):
			gi.visibility_range_end = gi.get_meta("base_range") * factor


## "herriman.osm" -> "HERRIMAN"; the sample map gets a friendlier name.
func _place_name(path: String) -> String:
	var base := path.get_file().get_basename()
	if base == "sample":
		return "SAMPLE TOWN"
	return base.replace("_", " ").replace("-", " ").to_upper()


func ground_height(x: float, z: float) -> float:
	return terrain.height_at(x, z) if terrain != null else 0.0


## Every map in res://maps as [name, path], the sample last.
static func available_maps() -> Array:
	var out: Array = []
	for f in DirAccess.get_files_at("res://maps"):
		if f.get_extension() == "osm":
			out.append([f.get_basename(), "res://maps/" + f])
	out.sort_custom(func(a, b): return (a[0] != "sample" and b[0] == "sample") or (b[0] != "sample" and a[0] < b[0]))
	return out


## Where you are, what you drive, the clock and the sky: written to the
## map's save every AUTOSAVE_S seconds, on quit and on travel.
func save_session() -> void:
	if _map_name == "" or car == null:
		return
	var data := SaveState.load_for(_map_name)
	var xf := car.global_transform
	data["resume"] = {
		"in_car": in_car,
		"player": [player.global_position.x, player.global_position.y, player.global_position.z],
		"car": {"style": car.style, "color": car.body_color.to_html(false),
			"origin": [xf.origin.x, xf.origin.y, xf.origin.z], "yaw": car.global_rotation.y,
			"damage": car.damage},
		"hour": daylight.hour,
		"weather": weather.mode if weather != null else "clear",
		"weather_auto": weather.auto if weather != null else true,
	}
	SaveState.save_for(_map_name, data)


## Pick up where the last session on this map left off, if it saved.
func restore_session() -> bool:
	var data := SaveState.load_for(_map_name)
	if not data.has("resume"):
		return false
	var r: Dictionary = data["resume"]
	var c: Dictionary = r.get("car", {})
	if c.has("origin"):
		var o: Array = c["origin"]
		var xf := Transform3D(Basis(Vector3.UP, float(c.get("yaw", 0.0))), Vector3(o[0], o[1], o[2]) + Vector3.UP * 0.3)
		var style := String(c.get("style", "sedan"))
		var color := Color.html(String(c.get("color", "9e1917")))
		var same_color := absf(color.r - car.body_color.r) + absf(color.g - car.body_color.g) + absf(color.b - car.body_color.b) < 0.02
		if style != car.style or not same_color:
			car = _spawn_car(style, color, xf)
		else:
			car.global_transform = xf
			car.linear_velocity = Vector3.ZERO
			car.angular_velocity = Vector3.ZERO
		if float(c.get("damage", 0.0)) > 0.0:
			car.take_damage(float(c["damage"]), -car.global_basis.z * 10.0)
	daylight.hour = float(r.get("hour", daylight.hour))
	if weather != null:
		if bool(r.get("weather_auto", true)):
			weather.set_auto()
		weather.set_mode(String(r.get("weather", "clear")), not bool(r.get("weather_auto", true)))
	var pp: Array = r.get("player", [])
	if pp.size() == 3:
		player.global_position = Vector3(pp[0], pp[1], pp[2]) + Vector3.UP * 0.2
		player.velocity = Vector3.ZERO
	if bool(r.get("in_car", false)):
		enter_car()
	return true


## Reload the scene on another map.
func travel_to(path: String) -> void:
	save_session()
	next_map = path
	get_tree().paused = false
	get_tree().reload_current_scene()


func _resolve_map_path() -> String:
	if next_map != "":
		return next_map
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--map="):
			return arg.trim_prefix("--map=")
	if map_path != "":
		return map_path
	for home in HOME_MAPS:
		if FileAccess.file_exists(home):
			return home
	var found := PackedStringArray()
	for f in DirAccess.get_files_at("res://maps"):
		if f.get_extension() == "osm" and "res://maps/" + f != SAMPLE_MAP:
			found.append("res://maps/" + f)
	found.sort()
	if not found.is_empty():
		return found[0]
	return SAMPLE_MAP if FileAccess.file_exists(SAMPLE_MAP) else ""


func _setup_input() -> void:
	var bindings := {
		"move_forward": [KEY_W, KEY_UP],
		"move_back": [KEY_S, KEY_DOWN],
		"move_left": [KEY_A, KEY_LEFT],
		"move_right": [KEY_D, KEY_RIGHT],
		"jump": [KEY_SPACE],
		"sprint": [KEY_SHIFT],
		"walk": [KEY_CTRL, KEY_ALT],
		"interact": [KEY_E, KEY_F],
		"reset_vehicle": [KEY_R],
		"toggle_map": [KEY_M],
		"pause": [KEY_ESCAPE],
		"time_back": [KEY_BRACKETLEFT],
		"time_forward": [KEY_BRACKETRIGHT],
		"horn": [KEY_H],
	}
	for action in bindings:
		if not InputMap.has_action(action):
			InputMap.add_action(action)
		for key in bindings[action]:
			var ev := InputEventKey.new()
			ev.physical_keycode = key
			InputMap.action_add_event(action, ev)
	# Gamepad: left stick / triggers drive and move, buttons as listed in the menu.
	var buttons := {"jump": JOY_BUTTON_A, "interact": JOY_BUTTON_X, "horn": JOY_BUTTON_Y,
		"pause": JOY_BUTTON_START, "toggle_map": JOY_BUTTON_BACK, "reset_vehicle": JOY_BUTTON_RIGHT_SHOULDER,
		"sprint": JOY_BUTTON_LEFT_SHOULDER}
	for action in buttons:
		var ev := InputEventJoypadButton.new()
		ev.button_index = buttons[action]
		InputMap.action_add_event(action, ev)
	var axes := {"move_left": [JOY_AXIS_LEFT_X, -1.0], "move_right": [JOY_AXIS_LEFT_X, 1.0],
		"move_forward": [JOY_AXIS_LEFT_Y, -1.0], "move_back": [JOY_AXIS_LEFT_Y, 1.0]}
	for action in axes:
		var ev := InputEventJoypadMotion.new()
		ev.axis = axes[action][0]
		ev.axis_value = axes[action][1]
		InputMap.action_add_event(action, ev)
	for pair in [["move_forward", JOY_AXIS_TRIGGER_RIGHT], ["move_back", JOY_AXIS_TRIGGER_LEFT]]:
		var ev := InputEventJoypadMotion.new()
		ev.axis = pair[1]
		ev.axis_value = 1.0
		InputMap.action_add_event(pair[0], ev)


func _setup_environment() -> void:
	daylight = Daylight.new()
	daylight.name = "Daylight"
	daylight.hour = start_hour
	add_child(daylight)
	daylight.setup(self)
	daylight.night_changed.connect(func(night: bool) -> void:
		for c in cars:
			c.set_headlights(night)
		if traffic != null:
			traffic.set_night(night))


func _build_hud() -> void:
	overlay = Hud.new()
	overlay.name = "HUD"
	add_child(overlay)
	hud = overlay.hints


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause"):
		pause_menu.toggle()
	elif pause_menu.open:
		return
	elif event is InputEventMouseButton and event.pressed and not (minimap != null and minimap.full_open):
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	elif event.is_action_pressed("interact"):
		if in_car:
			exit_car()
		else:
			try_enter_nearby()
	elif event.is_action_pressed("toggle_map") and minimap != null:
		minimap.toggle_full()
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if minimap.full_open else Input.MOUSE_MODE_CAPTURED
	elif event.is_action_pressed("time_forward"):
		daylight.hour = fmod(daylight.hour + 1.0, 24.0)
	elif event.is_action_pressed("time_back"):
		daylight.hour = fmod(daylight.hour + 23.0, 24.0)
	elif event.is_action_pressed("reset_vehicle") and in_car:
		car.reset_upright(car.global_position)


## A drivable car in the world, wired to damage, props, pedestrians and the law.
func _spawn_car(style: String, color: Color, xf: Transform3D) -> VehicleBody3D:
	var c: VehicleBody3D = CarScript.new()
	c.name = "Car%d" % (cars.size() + 1)
	c.style = style
	c.body_color = color
	c.driver_look_seed = player_look_seed
	c.skid_marks = skid_marks
	add_child(c)
	c.global_transform = xf
	c.set_headlights(daylight.is_night)
	cars.append(c)
	c.crashed.connect(func(severity: float, _p: Vector3) -> void:
		if c == car:
			audio.impact(severity))
	c.hit_prop.connect(func(cs: CollisionShape3D, impulse: Vector3) -> void:
		if props != null:
			props.knock_over(cs, impulse)
		if c == car and wanted != null and cs.has_meta("prop") and String(cs.get_meta("prop")["key"]).begins_with("car:"):
			wanted.report("hit_parked_car", c.global_position))
	c.hit_pedestrian.connect(func(body: Node, vel: Vector3) -> void:
		if pedestrians != null:
			pedestrians.knock_down(body, vel)
		if c == car and wanted != null and vel.length() > 3.0:
			wanted.report("hit_pedestrian", c.global_position, true))
	c.hit_vehicle.connect(func(_body: Node, vel: Vector3, police: bool) -> void:
		if c == car and wanted != null and vel.length() > 4.0:
			wanted.report("hit_police" if police else "hit_car", c.global_position, police))
	# Too many abandoned cars: drop the oldest one that is out of sight.
	while cars.size() > MAX_CARS:
		var dropped := false
		for i in cars.size():
			if cars[i] != car and cars[i].global_position.distance_to(player.global_position if player else xf.origin) > 150.0:
				cars[i].queue_free()
				cars.remove_at(i)
				dropped = true
				break
		if not dropped:
			break
	return c


## The nearest thing the player could drive within `reach`:
## {"kind": "own"|"traffic"|"parked", ...} or {}.
func drivable_near(p: Vector3, reach: float) -> Dictionary:
	var best := reach
	var out := {}
	for c in cars:
		var d := c.global_position.distance_to(p)
		if d < best:
			best = d
			out = {"kind": "own", "car": c}
	if traffic != null:
		for tc in traffic.cars:
			var n: Node3D = tc["node"]
			var d := n.global_position.distance_to(p)
			if d < best:
				best = d
				out = {"kind": "traffic", "node": n, "police": tc["police"]}
	if props != null:
		var pk := props.parked_car_near(p, best)
		if not pk.is_empty():
			out = {"kind": "parked", "key": pk["key"], "index": pk["index"]}
	return out


## E on foot: get into the nearest car, taking it from traffic or the kerb.
func try_enter_nearby() -> bool:
	var found := drivable_near(player.global_position, ENTER_DISTANCE)
	if found.is_empty():
		return false
	match found["kind"]:
		"own":
			car = found["car"]
		"traffic":
			var rec: Dictionary = traffic.remove_car(found["node"])
			if rec.is_empty():
				return false
			var color: Color = Color(0.96, 0.96, 0.95) if rec["police"] else CarMesh.PAINTS[rec["paint"]]
			car = _spawn_car(rec["style"], color, rec["transform"])
			car.linear_velocity = -car.global_basis.z * rec["speed"]
			if wanted != null:
				wanted.report("stole_police_car" if rec["police"] else "stole_car", car.global_position, rec["police"])
		"parked":
			var rec: Dictionary = props.take_car(found["key"], found["index"])
			if rec.is_empty():
				return false
			car = _spawn_car(rec["style"], CarMesh.PAINTS[rec["paint"]], rec["transform"])
			if wanted != null:
				wanted.report("stole_car", car.global_position)
	enter_car()
	return true


func enter_car() -> void:
	in_car = true
	player.set_active(false)
	car.set_driving(true)
	rig.set_target(car, 7.5, 2.0, true)
	_register_player_car()


func exit_car() -> void:
	if car.forward_speed() > 6.0:
		return  # no bailing out at speed
	in_car = false
	car.set_driving(false)
	var side := car.global_basis * Vector3(-2.2, 0.0, 0.0)
	player.global_position = Vector3(car.global_position.x + side.x, car.global_position.y + 0.5, car.global_position.z + side.z)
	player.set_active(true)
	rig.set_target(player, 4.5, 1.6, false)


func _register_player_car() -> void:
	if pedestrians != null:
		var threats: Array = [car]
		if traffic != null:
			threats.append(traffic)
		pedestrians.set_threats(threats)


func _process(delta: float) -> void:
	# Safety net: anything that falls out of the world comes back to spawn.
	for c in cars:
		if c.global_position.y < -50.0:
			c.reset_upright(spawn_point + Vector3.UP * 2.0)
	if player.global_position.y < -50.0:
		player.global_position = spawn_point + Vector3.UP
		player.velocity = Vector3.ZERO
	if hud == null:
		return
	var p := car.global_position if in_car else player.global_position
	if pedestrians != null:
		pedestrians.set_focus(p)
	if traffic != null:
		traffic.set_focus(p)
		for d in traffic.take_honks():
			audio.ai_honk(d)
	if wildlife != null:
		wildlife.set_focus(p)
	if wanted != null:
		var spd := absf(car.forward_speed()) if in_car else Vector2(player.velocity.x, player.velocity.z).length()
		wanted.tick(delta, p, spd, in_car)
		_check_red_light()
		var dpol: float = wanted.nearest_police(p)
		audio.siren = clampf(1.0 - dpol / 160.0, 0.0, 1.0) if wanted.stars > 0 else 0.0
	if in_car and Input.is_action_just_pressed("horn") and pedestrians != null:
		pedestrians.honk(car.global_position)
	daylight.set_focus(p)
	var state := {
		"clock": daylight.clock_text(),
		"driving": in_car,
		"speed_ms": car.forward_speed() if in_car else 0.0,
		"street": minimap.nearest_street(Vector2(p.x, p.z)) if minimap != null else "",
		"gps_m": minimap.gps_distance() if minimap != null else -1.0,
		"damage": car.damage,
		"stars": wanted.stars if wanted != null else 0,
		"mission": missions.text if missions != null else "",
		"collect": ("packages %d / %d" % [collectibles.found_count(), collectibles.total()]) if collectibles != null and collectibles.total() > 0 else "",
	}
	if collectibles != null:
		collectibles.check(p, delta)
	_autosave -= delta
	if _autosave <= 0.0:
		_autosave = AUTOSAVE_S
		save_session()
	if weather != null:
		car.grip = weather.grip()
		audio.rain = weather.intensity if weather.mode == "rain" else 0.0
		while weather.thunder_requests > 0:
			weather.thunder_requests -= 1
			audio.thunder()
	if in_car:
		state["hints"] = "W/S throttle/brake   A/D steer   Space handbrake   H horn   R reset   E exit   M map   Esc menu"
		state["prompt"] = "WRECKED   press R" if car.wrecked else ""
	else:
		state["hints"] = "WASD move   Shift sprint   Ctrl walk   Space jump   Mouse look   M map   Esc menu"
		var near := drivable_near(p, ENTER_DISTANCE)
		state["prompt"] = "" if near.is_empty() else ("Press E to drive" if near["kind"] == "own" else "Press E to take this car")
	overlay.update(delta, state)
	audio.state = {
		"driving": in_car,
		"speed": absf(car.forward_speed()) if in_car else Vector2(player.velocity.x, player.velocity.z).length(),
		"throttle": absf(Input.get_axis("move_back", "move_forward")) if in_car else 0.0,
		"handbrake": in_car and Input.is_action_pressed("jump"),
		"foot_speed": Vector2(player.velocity.x, player.velocity.z).length() if not in_car else 0.0,
		"grounded": player.is_on_floor(),
		"night": daylight.is_night,
		"horn": in_car and Input.is_action_pressed("horn"),
	}
