extends Node3D
## AI cars driving the road network. Roads are joined into a graph at shared
## endpoints; each car keeps to the right-hand lane of its current road,
## slows for corners and junctions, stops behind anything in its lane
## (other traffic, the player, a pedestrian) and picks a new road at each
## junction, preferring to carry straight on.
##
## Cars are kinematic (AnimatableBody3D) so the player's car collides with
## them solidly; they are not knocked about themselves.

const CarMesh := preload("res://scripts/car_mesh.gd")

const DRIVE_TYPES := {
	"primary": 16.0, "secondary": 14.0, "tertiary": 12.0, "unclassified": 9.0,
	"residential": 8.0, "living_street": 5.0,
}
const SNAP := 1.5
const LOOK_AHEAD := 14.0
const FOLLOW_GAP := 3.5
const ACCEL := 3.0
const BRAKE := 7.0
const ANIMATE_DISTANCE := 500.0
const HEADLIGHT_CARS := 4  # nearest cars that cast real light at night

var ground: Callable
var cars: Array[Dictionary] = []
var _edges: Array[Dictionary] = []
var _junctions: Dictionary = {}
var _rng := RandomNumberGenerator.new()
var _focus := Vector3.ZERO
var _meshes: Dictionary = {}
var _night := false
var _beams: Array[SpotLight3D] = []  # pool of 2 * HEADLIGHT_CARS spotlights
var _beam_timer := 0.0
var _honks: Array[float] = []  # distances (m) of AI horns since last take
## Traffic signals node (state_for(key, heading)); null = none.
var signals: Node = null
## Where police cars chase to (world); null = patrol.
var chase_pos = null
const CHASE_SPEED := 26.0
var _flash := 0.0
var _lit_red: StandardMaterial3D
var _lit_blue: StandardMaterial3D
var _dark: StandardMaterial3D


func setup(roads: Array[Dictionary], ground_fn: Callable, count: int, seed: int = 1) -> void:
	ground = ground_fn
	_rng.seed = seed
	for r in roads:
		if not DRIVE_TYPES.has(r["highway"]):
			continue
		var pts: PackedVector2Array = r["pts"]
		var length := 0.0
		for i in pts.size() - 1:
			length += pts[i].distance_to(pts[i + 1])
		if length < 8.0:
			continue
		var oneway := 0
		if r.get("oneway", "") == "yes":
			oneway = 1
		elif r.get("oneway", "") == "-1":
			oneway = -1
		_edges.append({"pts": pts, "length": length, "lane": maxf(r["width"] * 0.25, 1.4),
			"limit": DRIVE_TYPES[r["highway"]], "oneway": oneway})
		var idx := _edges.size() - 1
		_junction(pts[0]).append([idx, false])
		_junction(pts[pts.size() - 1]).append([idx, true])
	if _edges.is_empty():
		return
	var total := 0.0
	for e in _edges:
		total += e["length"]
	for i in count:
		var pick := _rng.randf() * total
		var edge := 0
		for k in _edges.size():
			pick -= _edges[k]["length"]
			if pick <= 0.0:
				edge = k
				break
		var dir := 1 if _rng.randf() < 0.5 else -1
		if _edges[edge]["oneway"] != 0:
			dir = _edges[edge]["oneway"]
		_spawn(edge, _rng.randf_range(0.1, 0.9) * _edges[edge]["length"], dir)


func _junction(p: Vector2) -> Array:
	var key := Vector2i(roundi(p.x / SNAP), roundi(p.y / SNAP))
	if not _junctions.has(key):
		_junctions[key] = []
	return _junctions[key]


## Police cruisers on patrol: `count` of them, on roads at least `min_d`
## metres from `near` (anywhere if `near` is null).
func spawn_police(count: int, near = null, min_d: float = 120.0, max_d: float = 300.0) -> void:
	if _edges.is_empty():
		return
	var spawned := 0
	var tries := 0
	while spawned < count and tries < 400:
		tries += 1
		var edge := _rng.randi() % _edges.size()
		var dist: float = _rng.randf_range(0.1, 0.9) * _edges[edge]["length"]
		if near != null:
			var at := _point_at(_edges[edge]["pts"], dist)
			var d: float = Vector2(near.x, near.z).distance_to(at[0])
			if d < min_d or d > max_d:
				continue
		var dir := 1 if _rng.randf() < 0.5 else -1
		if _edges[edge]["oneway"] != 0:
			dir = _edges[edge]["oneway"]
		_spawn(edge, dist, dir, true)
		spawned += 1


func police_cars() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for c in cars:
		if c["police"]:
			out.append(c)
	return out


## Take a car out of the traffic (stolen by the player). Returns its
## record ({style, paint, police, transform, speed}) or {} if not ours.
func remove_car(node: Node) -> Dictionary:
	for i in cars.size():
		if cars[i]["node"] == node:
			var c: Dictionary = cars[i]
			var rec := {"style": c["style"], "paint": c.get("paint", 0), "police": c["police"],
				"transform": (node as Node3D).global_transform, "speed": c["speed"]}
			cars.remove_at(i)
			node.queue_free()
			return rec
	return {}


## Remove the extra cruisers called in during a chase (keep `keep` patrols).
func dismiss_police(keep: int) -> void:
	var n := 0
	for i in range(cars.size() - 1, -1, -1):
		if cars[i]["police"]:
			n += 1
			if n > keep:
				cars[i]["node"].queue_free()
				cars.remove_at(i)


func _spawn(edge: int, dist: float, dir: int, police: bool = false) -> void:
	var style: String = "sedan" if police else ["sedan", "sedan", "suv", "pickup"][_rng.randi() % 4]
	var paint := _rng.randi() % CarMesh.PAINTS.size()
	var key := "%s:%d" % [style, paint]
	if police:
		key = "police"
		if not _meshes.has(key):
			_meshes[key] = CarMesh.build_body("sedan", Color(0.96, 0.96, 0.95))
	if not _meshes.has(key):
		_meshes[key] = CarMesh.build_body(style, CarMesh.PAINTS[paint])
	var body := AnimatableBody3D.new()
	body.sync_to_physics = true
	var d := CarMesh.dims(style)
	var shape := BoxShape3D.new()
	shape.size = d["box_size"]
	var cs := CollisionShape3D.new()
	cs.shape = shape
	cs.position = d["box_center"]
	body.add_child(cs)
	var mi := MeshInstance3D.new()
	mi.mesh = _meshes[key]
	body.add_child(mi)
	var wheel_key := "wheel:" + style
	if not _meshes.has(wheel_key):
		_meshes[wheel_key] = CarMesh.build_wheel(style)
	var wheels: Array[MeshInstance3D] = []
	for wp in CarMesh.wheel_positions(style):
		var w := MeshInstance3D.new()
		w.mesh = _meshes[wheel_key]
		w.position = wp
		body.add_child(w)
		wheels.append(w)
	var lights: Array = []
	if police:
		body.set_meta("police", true)
		if _dark == null:
			_dark = StandardMaterial3D.new()
			_dark.albedo_color = Color(0.15, 0.15, 0.17)
			_lit_red = StandardMaterial3D.new()
			_lit_red.albedo_color = Color(1, 0.1, 0.1)
			_lit_red.emission_enabled = true
			_lit_red.emission = Color(1, 0.05, 0.05)
			_lit_red.emission_energy_multiplier = 4.0
			_lit_blue = StandardMaterial3D.new()
			_lit_blue.albedo_color = Color(0.2, 0.3, 1)
			_lit_blue.emission_enabled = true
			_lit_blue.emission = Color(0.1, 0.2, 1)
			_lit_blue.emission_energy_multiplier = 4.0
		for sx in [-0.3, 0.3]:
			var lb := MeshInstance3D.new()
			var box := BoxMesh.new()
			box.size = Vector3(0.5, 0.14, 0.3)
			box.material = _dark
			lb.mesh = box
			lb.position = Vector3(sx, d["height"] + 0.07, 0.1)
			body.add_child(lb)
			lights.append(lb)
		# Black doors and hood band read as a cruiser from a distance.
		var stripe := MeshInstance3D.new()
		var sb := BoxMesh.new()
		sb.size = Vector3(d["width"] + 0.02, 0.28, 1.6)
		var sm := StandardMaterial3D.new()
		sm.albedo_color = Color(0.08, 0.08, 0.09)
		sb.material = sm
		stripe.mesh = sb
		stripe.position = Vector3(0, d["floor"] + 0.62, 0.3)
		body.add_child(stripe)
	var ray := RayCast3D.new()
	ray.position = Vector3(0, 0.6, -d["length"] * 0.5)
	ray.target_position = Vector3(0, 0, -LOOK_AHEAD)
	ray.collision_mask = 1
	ray.add_exception(body)
	body.add_child(ray)
	add_child(body)
	var car := {"node": body, "edge": edge, "dist": dist, "dir": dir, "speed": 0.0, "style": style,
		"police": police, "lights": lights, "rethink": 0.0, "paint": paint,
		"wheels": wheels, "ray": ray, "radius": CarMesh.wheel_radius(style), "roll": 0.0,
		"stuck": 0.0, "pass_until": -1.0, "offset": 0.0}
	cars.append(car)
	_place(car, 0.0)


func set_focus(p: Vector3) -> void:
	_focus = p


## Night: the nearest cars' headlights throw real light on the road.
func set_night(on: bool) -> void:
	_night = on
	if on and _beams.is_empty():
		for i in HEADLIGHT_CARS * 2:
			var l := SpotLight3D.new()
			l.spot_range = 40.0
			l.spot_angle = 30.0
			l.light_energy = 5.0
			l.light_color = Color(1.0, 0.97, 0.9)
			l.shadow_enabled = false
			l.visible = false
			add_child(l)
			_beams.append(l)
	if not on:
		for l in _beams:
			l.visible = false
	_beam_timer = 0.0


func _assign_beams() -> void:
	if not _night or cars.is_empty():
		return
	var order: Array = []
	for i in cars.size():
		order.append([cars[i]["node"].global_position.distance_squared_to(_focus), i])
	order.sort()
	for k in HEADLIGHT_CARS:
		var l0 := _beams[k * 2]
		var l1 := _beams[k * 2 + 1]
		if k >= order.size():
			l0.visible = false
			l1.visible = false
			continue
		var c: Dictionary = cars[order[k][1]]
		var node: Node3D = c["node"]
		var nose: float = -CarMesh.dims(c["style"])["length"] * 0.5
		for j in 2:
			var l := _beams[k * 2 + j]
			if l.get_parent() != node:
				l.get_parent().remove_child(l)
				node.add_child(l)
			l.position = Vector3(-0.55 + 1.1 * j, 0.75, nose)
			l.rotation_degrees = Vector3(-8.0, 0.0, 0.0)
			l.visible = node.visible


## Horn blasts from blocked AI cars since the last call, as distances.
func take_honks() -> Array[float]:
	var out := _honks.duplicate()
	_honks.clear()
	return out


func _physics_process(delta: float) -> void:
	for c in cars:
		_drive(c, delta)
	# Light bars flash while chasing.
	_flash += delta
	var phase := int(_flash * 5.0) % 2
	for c in cars:
		if c["police"] and not c["lights"].is_empty():
			var on: bool = chase_pos != null
			(c["lights"][0] as MeshInstance3D).set_surface_override_material(0, (_lit_red if phase == 0 else _dark) if on else null)
			(c["lights"][1] as MeshInstance3D).set_surface_override_material(0, (_lit_blue if phase == 1 else _dark) if on else null)
	if _night:
		_beam_timer -= delta
		if _beam_timer <= 0.0:
			_beam_timer = 1.0
			_assign_beams()


func _drive(c: Dictionary, delta: float) -> void:
	var e: Dictionary = _edges[c["edge"]]
	var remaining: float = e["length"] - c["dist"] if c["dir"] > 0 else c["dist"]
	# Target speed: the road's limit, eased down toward the next junction and
	# through bends; zero when something is in the way.
	var chasing: bool = c["police"] and chase_pos != null
	if chasing:
		# Every couple of seconds: if this edge leads away from the target
		# and the target is not just behind the next corner, turn around.
		c["rethink"] -= delta
		if c["rethink"] <= 0.0:
			c["rethink"] = 2.0
			var goal := Vector2(chase_pos.x, chase_pos.z)
			var pts2: PackedVector2Array = e["pts"]
			var ahead: Vector2 = pts2[pts2.size() - 1] if c["dir"] > 0 else pts2[0]
			var behind: Vector2 = pts2[0] if c["dir"] > 0 else pts2[pts2.size() - 1]
			var here2: Vector2 = _point_at(pts2, clampf(c["dist"], 0.0, e["length"]))[0]
			if goal.distance_to(ahead) > goal.distance_to(behind) + 15.0 and goal.distance_to(here2) > 25.0 and e["oneway"] == 0:
				c["dir"] = -c["dir"]
				c["speed"] = minf(c["speed"], 3.0)
				remaining = e["length"] - c["dist"] if c["dir"] > 0 else c["dist"]
	var target: float = CHASE_SPEED if chasing else e["limit"]
	target = minf(target, (6.0 if chasing else 3.0) + remaining * (1.2 if chasing else 0.6))
	if chasing:
		# Pull up beside the target instead of racing past.
		var dgoal: float = (c["node"] as Node3D).global_position.distance_to(chase_pos)
		if dgoal < 25.0:
			target = minf(target, maxf(0.0, (dgoal - 5.0) * 0.8))
	# Red light ahead: stop at the line (about 4 m short of the junction).
	var red_stop := false
	if signals != null and remaining < 30.0 and not chasing:
		var pts: PackedVector2Array = e["pts"]
		var end_p: Vector2 = pts[pts.size() - 1] if c["dir"] > 0 else pts[0]
		var heading: Vector2 = (pts[pts.size() - 1] - pts[pts.size() - 2]).normalized() if c["dir"] > 0 else (pts[0] - pts[1]).normalized()
		var light: String = signals.state_for(end_p, heading)
		if light == "red" or (light == "amber" and remaining > 6.0):
			red_stop = true
			if remaining > 4.0:
				target = minf(target, maxf(0.0, (remaining - 4.0) * 1.5))
			else:
				target = 0.0
	var at := _point_at(e["pts"], clampf(c["dist"] + c["dir"] * 6.0, 0.0, e["length"]))
	var here := _point_at(e["pts"], clampf(c["dist"], 0.0, e["length"]))
	var turn: float = absf((at[1] as Vector2).angle_to(here[1]))
	target = minf(target, lerpf(CHASE_SPEED if chasing else e["limit"], 6.0 if chasing else 3.0, clampf(turn / 0.6, 0.0, 1.0)))
	var ray: RayCast3D = c["ray"]
	var passing: bool = c["pass_until"] > 0.0 and (c["pass_until"] - c["dist"]) * c["dir"] > 0.0
	if ray.is_colliding():
		var gap := ray.get_collision_point().distance_to(ray.global_position)
		if chasing and not passing and gap > 3.0:
			# Straight round whatever is in the way.
			c["pass_until"] = c["dist"] + c["dir"] * 40.0
			passing = true
		if not passing or gap < 2.5:
			target = minf(target, maxf(0.0, (gap - FOLLOW_GAP) * 1.2))
	# Civilians pull over and slow for a cruiser coming up behind them.
	var yielding := false
	if not c["police"] and chase_pos != null:
		var me: Node3D = c["node"]
		var fwd3 := -me.global_basis.z
		for pc in cars:
			if not pc["police"]:
				continue
			var rel: Vector3 = (pc["node"] as Node3D).global_position - me.global_position
			if rel.length() < 28.0 and rel.dot(fwd3) < 0.0:
				yielding = true
				break
	if yielding:
		target = minf(target, 2.5)
	# Blocked for a while (parked car, stopped player): pull toward the
	# centre line and go around.
	if c["speed"] < 0.3 and ray.is_colliding() and not red_stop:
		c["stuck"] += delta
		if c["stuck"] > 1.4 and c["stuck"] - delta <= 1.4:
			var d: float = c["node"].global_position.distance_to(_focus)
			if d < 80.0:
				_honks.append(d)
		if c["stuck"] > 2.5 and not passing:
			c["pass_until"] = c["dist"] + c["dir"] * 30.0
			c["stuck"] = 0.0
			passing = true
	else:
		c["stuck"] = 0.0
	if passing and not red_stop:
		target = maxf(target, 10.0 if chasing else 2.0)
	var want_offset := -1.5 if passing else (1.4 if yielding else 0.0)
	c["offset"] = move_toward(c["offset"], want_offset, delta * (3.0 if chasing else 1.2))
	if target > c["speed"]:
		c["speed"] = minf(target, c["speed"] + ACCEL * delta)
	else:
		c["speed"] = maxf(target, c["speed"] - BRAKE * delta)
	c["dist"] += c["speed"] * delta * c["dir"]
	if c["dist"] < 0.0 or c["dist"] > e["length"]:
		_next_edge(c)
	_place(c, delta)


func _next_edge(c: Dictionary) -> void:
	var e: Dictionary = _edges[c["edge"]]
	var at_end: bool = c["dir"] > 0
	var pts: PackedVector2Array = e["pts"]
	var options: Array = _junction(pts[pts.size() - 1] if at_end else pts[0])
	var heading: Vector2 = (pts[pts.size() - 1] - pts[pts.size() - 2]).normalized() if at_end else (pts[0] - pts[1]).normalized()
	var best: Array = []
	var weights: Array[float] = []
	for o in options:
		if o[0] == c["edge"]:
			continue
		var ne: Dictionary = _edges[o[0]]
		# One-way: entering at its end means driving it backwards.
		if (ne["oneway"] == 1 and o[1]) or (ne["oneway"] == -1 and not o[1]):
			continue
		var npts: PackedVector2Array = ne["pts"]
		# Direction we'd leave the junction in.
		var out: Vector2 = (npts[npts.size() - 2] - npts[npts.size() - 1]).normalized() if o[1] else (npts[1] - npts[0]).normalized()
		best.append(o)
		if c["police"] and chase_pos != null:
			# Head for the target: remember how much closer each exit's far end gets us.
			var far_end: Vector2 = npts[0] if o[1] else npts[npts.size() - 1]
			var goal := Vector2(chase_pos.x, chase_pos.z)
			weights.append(-goal.distance_to(far_end))  # higher = better, resolved below
		else:
			weights.append(1.0 + 3.0 * maxf(0.0, heading.dot(out)))  # prefer straight on
	if c["police"] and chase_pos != null and not best.is_empty():
		# Take the exit that ends nearest the target (a little slack keeps ties random).
		var top := -INF
		for w in weights:
			top = maxf(top, w)
		for i in weights.size():
			weights[i] = 40.0 if weights[i] >= top - 5.0 else 0.2
	if best.is_empty():
		c["dir"] = -c["dir"]  # dead end: U-turn
		c["dist"] = clampf(c["dist"], 0.0, e["length"])
		c["speed"] = 0.0
		return
	var total := 0.0
	for w in weights:
		total += w
	var pick := _rng.randf() * total
	var chosen: Array = best[0]
	for i in best.size():
		pick -= weights[i]
		if pick <= 0.0:
			chosen = best[i]
			break
	c["edge"] = chosen[0]
	c["dir"] = -1 if chosen[1] else 1
	c["dist"] = _edges[chosen[0]]["length"] if chosen[1] else 0.0


func _place(c: Dictionary, delta: float) -> void:
	var e: Dictionary = _edges[c["edge"]]
	var at := _point_at(e["pts"], clampf(c["dist"], 0.0, e["length"]))
	var dir: Vector2 = at[1] * c["dir"]
	# Right-hand lane: offset to the right of the direction of travel.
	var right := Vector2(-dir.y, dir.x)
	var p: Vector2 = at[0] + right * (e["lane"] + c["offset"])
	var y: float = ground.call(p.x, p.y) + 0.12
	var node: AnimatableBody3D = c["node"]
	var pos := Vector3(p.x, y, p.y)
	node.visible = pos.distance_to(_focus) < ANIMATE_DISTANCE * 1.6
	# Pitch with the road so the car isn't half-buried on hills.
	var ahead: Vector2 = p + dir * 2.0
	var behind: Vector2 = p - dir * 2.0
	var slope: float = atan2(ground.call(ahead.x, ahead.y) - ground.call(behind.x, behind.y), 4.0)
	var yaw := atan2(-dir.x, -dir.y)
	node.global_transform = Transform3D(Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, slope), pos)
	if delta > 0.0 and node.visible:
		c["roll"] += c["speed"] * delta / c["radius"]
		for w in c["wheels"]:
			w.rotation.x = -c["roll"]


func _point_at(pts: PackedVector2Array, d: float) -> Array:
	var left := d
	for i in pts.size() - 1:
		var seg := pts[i].distance_to(pts[i + 1])
		if seg <= 0.0:
			continue
		if left <= seg:
			var dir := (pts[i + 1] - pts[i]) / seg
			return [pts[i] + dir * left, dir]
		left -= seg
	var n := pts.size()
	return [pts[n - 1], (pts[n - 1] - pts[n - 2]).normalized()]
