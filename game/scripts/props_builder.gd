extends RefCounted
## Dresses the map with things the data doesn't contain: yard and park
## trees, hillside scrub, parked cars in driveways and along kerbs, street
## lights. Placement is seeded and uses the builder's occupancy grid so
## nothing lands on a road, house or the water. Everything is drawn with
## MultiMeshes (a handful of draw calls) with simple collision shapes.

const MapBuilder := preload("res://scripts/map_builder.gd")
const Occupancy := preload("res://scripts/occupancy.gd")
const CarMesh := preload("res://scripts/car_mesh.gd")

const TREE_TRUNK := Color(0.36, 0.26, 0.17)
const LEAF_COLORS := {
	"deciduous": Color(0.30, 0.50, 0.20), "conifer": Color(0.16, 0.34, 0.20),
	"scrub": Color(0.40, 0.46, 0.30),
}
const AREA_TREE_SPACING := {  # m² per tree
	"landuse=forest": 45.0, "natural=wood": 45.0, "leisure=park": 260.0,
	"landuse=grass": 420.0, "landuse=meadow": 700.0, "landuse=recreation_ground": 400.0,
	"landuse=cemetery": 200.0, "leisure=golf_course": 350.0,
}
const SCRUB_M2_PER := 900.0
const STREET_PARK_SPACING := 14.0
const STREET_PARK_CHANCE := 0.28
const DRIVEWAY_PARK_CHANCE := 0.55
const FENCE_HEIGHT := 1.8
const FENCE_PANEL := 2.4
const FENCE_DEPTH := 11.0  # how far behind the back wall
const FENCE_SIDE := 2.5   # how far beyond the side walls
const FRONT_SETBACK := 9.0  # no lot-line fence this close to the street
const LIGHT_SPACING := {"tertiary": 45.0, "secondary": 40.0, "primary": 40.0, "residential": 70.0, "unclassified": 60.0}

## Lamp-head material; the day/night cycle drives its emission.
var lamp_material: StandardMaterial3D
var stats := {"trees": 0, "scrub": 0, "parked": 0, "lights": 0, "mailboxes": 0, "stop_signs": 0, "fence_panels": 0}
var _rng := RandomNumberGenerator.new()
var _ground: Callable
var _occ: Occupancy
var _bounds := Rect2()
var _ortho = null

# Instances collected per MultiMesh key.
## key ("deciduous", "car:sedan:3", ...) -> Array[Transform3D]; kept so tests and
## tools can read placements back (MultiMesh data is write-only headless).
var instances: Dictionary = {}
var _colors: Dictionary = {}     # key -> Array[Color]
var _shapes: Array = []          # [Shape3D, Transform3D] + optional [kind, index, extra] for knockables
var _meshes: Dictionary = {}     # key -> Mesh (kept for knock-overs)
var _slots: Dictionary = {}      # key -> Array of [MultiMesh, index] per instance
var _root: Node3D
var _shape_nodes: Dictionary = {}  # "key:index" -> CollisionShape3D, for knockables
## Area over every trampoline mat; the player bounces while inside it.
var bouncers: Area3D
const KNOCK_MASS := {"bin": 25.0, "mailbox": 45.0, "stop": 70.0, "hoop": 140.0, "car": 1300.0}


func build(builder: MapBuilder, ground: Callable, seed: int = 1) -> Node3D:
	_rng.seed = seed
	_ground = ground
	_occ = builder.occupancy
	_ortho = builder.ortho
	_bounds = _occ.rect.grow(-20.0)
	var root := Node3D.new()
	root.name = "Props"
	_root = root

	if _ortho != null:
		_place_canopy_trees()
	else:
		_place_yard_trees(builder.building_list)
		_place_area_trees(builder.area_list)
	_place_scrub()
	_place_parked_cars(builder.road_list)
	_place_street_lights(builder.road_list)
	_place_mailboxes(builder.road_list)
	_place_driveway_props(builder.road_list)
	_place_trampolines(builder.building_list)
	_place_porch_lights(builder.door_list)
	_place_stop_signs(builder.road_list, builder.signal_junctions)
	if builder.parcel_list.is_empty():
		_place_fences(builder.building_list)
	else:
		_place_parcel_fences(builder.parcel_list)

	var meshes := {
		"deciduous": _tree_mesh("deciduous"), "conifer": _tree_mesh("conifer"),
		"scrub": _tree_mesh("scrub"), "light": _light_mesh(),
		"mailbox": _mailbox_mesh(), "stop": _stop_sign_mesh(), "fence": _fence_mesh(),
		"hoop": _hoop_mesh(), "bin": _bin_mesh(), "trampoline": _trampoline_mesh(),
		"porch_light": _porch_light_mesh(),
	}
	for key in instances:
		var mesh: Mesh = meshes.get(key)
		if mesh == null and key.begins_with("car:"):
			var parts: PackedStringArray = key.split(":")
			mesh = CarMesh.build_body(parts[1], CarMesh.PAINTS[parts[2].to_int()], false)
		elif mesh == null and key.begins_with("wheel:"):
			mesh = CarMesh.build_wheel(key.split(":")[1])
		_meshes[key] = mesh
		root.add_child(_multimesh(key, mesh))

	var body := StaticBody3D.new()
	body.name = "Collision"
	body.set_meta("props", true)
	for item in _shapes:
		var cs := CollisionShape3D.new()
		cs.shape = item[0]
		cs.transform = item[1]
		if item.size() > 2:
			cs.set_meta("prop", {"key": item[2], "index": item[3], "extra": item[4] if item.size() > 4 else {}})
			_shape_nodes["%s:%d" % [item[2], item[3]]] = cs
		body.add_child(cs)
	root.add_child(body)
	# Trampolines: an area the player bounces in.
	bouncers = Area3D.new()
	bouncers.name = "Bouncers"
	bouncers.monitoring = true
	for xf in instances.get("trampoline", []):
		var shape := CylinderShape3D.new()
		shape.radius = 1.9
		shape.height = 1.2
		var cs := CollisionShape3D.new()
		cs.shape = shape
		cs.transform = Transform3D(Basis.IDENTITY, (xf as Transform3D).origin + Vector3(0, 1.3, 0))
		bouncers.add_child(cs)
	root.add_child(bouncers)
	return root


## Nearest parked car to `p` within `reach`: {key, index, transform} or {}.
func parked_car_near(p: Vector3, reach: float) -> Dictionary:
	var best := reach
	var out := {}
	for key in instances:
		if not key.begins_with("car:"):
			continue
		var xfs: Array = instances[key]
		for i in xfs.size():
			if not _shape_nodes.has("%s:%d" % [key, i]):
				continue
			var d: float = (xfs[i] as Transform3D).origin.distance_to(p)
			if d < best:
				best = d
				out = {"key": key, "index": i, "transform": xfs[i]}
	return out


## Take a parked car away (the player is driving it now): hides it and
## drops its shape. Returns {style, paint, transform}.
func take_car(key: String, index: int) -> Dictionary:
	var slot_key := "%s:%d" % [key, index]
	if not _shape_nodes.has(slot_key):
		return {}
	var cs: CollisionShape3D = _shape_nodes[slot_key]
	_shape_nodes.erase(slot_key)
	cs.set_meta("knocked", true)
	var rec: Dictionary = cs.get_meta("prop")
	var extra: Dictionary = rec["extra"]
	for w in extra.get("wheels", []):
		_hide_instance(extra["wheel_key"], w)
	_hide_instance(key, index)
	cs.get_parent().remove_child(cs)
	cs.queue_free()
	var parts := key.split(":")
	return {"style": parts[1], "paint": parts[2].to_int(), "transform": instances[key][index]}


## Turn a static prop into a loose rigid body at the moment it is hit:
## hides the MultiMesh instance, drops its static shape, spawns a
## RigidBody3D with the same mesh (and wheels for a car) and shoves it.
func knock_over(cs: CollisionShape3D, impulse: Vector3) -> RigidBody3D:
	if not cs.has_meta("prop") or cs.has_meta("knocked"):
		return null
	cs.set_meta("knocked", true)
	var rec: Dictionary = cs.get_meta("prop")
	var key: String = rec["key"]
	var index: int = rec["index"]
	_shape_nodes.erase("%s:%d" % [key, index])
	var xf: Transform3D = instances[key][index]
	var kind := key.split(":")[0]
	var rb := RigidBody3D.new()
	rb.name = "Loose_" + kind
	rb.mass = KNOCK_MASS.get(kind, 50.0)
	var mi := MeshInstance3D.new()
	mi.mesh = _meshes[key]
	rb.add_child(mi)
	var extra: Dictionary = rec["extra"]
	for w in extra.get("wheels", []):
		var wk: String = extra["wheel_key"]
		var wmi := MeshInstance3D.new()
		wmi.mesh = _meshes[wk]
		wmi.transform = xf.affine_inverse() * (instances[wk][w] as Transform3D)
		rb.add_child(wmi)
		_hide_instance(wk, w)
	var shape := CollisionShape3D.new()
	shape.shape = cs.shape
	shape.transform = xf.affine_inverse() * cs.global_transform
	rb.add_child(shape)
	_hide_instance(key, index)
	cs.get_parent().remove_child(cs)
	cs.queue_free()
	_root.add_child(rb)
	rb.global_transform = xf
	rb.apply_central_impulse(impulse.limit_length(rb.mass * 9.0))
	rb.apply_torque_impulse(Vector3(impulse.z, 0, -impulse.x).limit_length(rb.mass * 2.0))
	stats["knocked"] = stats.get("knocked", 0) + 1
	return rb


func _hide_instance(key: String, index: int) -> void:
	var slot: Array = _slots.get(key, [])
	if index < slot.size():
		var mm: MultiMesh = slot[index][0]
		mm.set_instance_transform(slot[index][1], Transform3D(Basis.IDENTITY.scaled(Vector3.ZERO), Vector3(0, -1000, 0)))


# --- placement -------------------------------------------------------------

func _place_yard_trees(buildings: Array[Dictionary]) -> void:
	for b in buildings:
		if b["height"] > 12.0:
			continue
		var rect: Rect2 = b["rect"].grow(7.0)
		var planted := 0
		# With a photo, trees go where the canopy is (more tries, no coin
		# flip); without one, a couple of random yard trees per house.
		var tries := 14 if _ortho != null else 6
		var max_trees := 4 if _ortho != null else 2
		for attempt in tries:
			if planted >= max_trees:
				break
			var p := Vector2(_rng.randf_range(rect.position.x, rect.end.x), _rng.randf_range(rect.position.y, rect.end.y))
			if _ortho != null:
				if not _ortho.is_canopy(p.x, p.y):
					continue
			elif _rng.randf() > 0.5:
				continue
			if _try_tree(p, "deciduous" if _rng.randf() < 0.8 else "conifer", 1.6):
				planted += 1


func _place_area_trees(areas: Array[Dictionary]) -> void:
	for a in areas:
		var spacing: float = AREA_TREE_SPACING.get(a["kind"], 0.0)
		if spacing <= 0.0:
			continue
		var ring: PackedVector2Array = a["ring"]
		if ring.size() < 3:
			continue
		var rect := Rect2(ring[0], Vector2.ZERO)
		for p in ring:
			rect = rect.expand(p)
		var area := absf(_signed_area(ring))
		var want := int(area / spacing)
		var forest := spacing < 100.0
		var tries := 0
		var placed := 0
		while placed < want and tries < want * 6:
			tries += 1
			var p := Vector2(_rng.randf_range(rect.position.x, rect.end.x), _rng.randf_range(rect.position.y, rect.end.y))
			if not Geometry2D.is_point_in_polygon(p, ring):
				continue
			if _ortho != null and not forest and not _ortho.is_canopy(p.x, p.y):
				continue
			var kind := "conifer" if (forest and _rng.randf() < 0.6) or _rng.randf() < 0.25 else "deciduous"
			if _try_tree(p, kind, 1.5 if forest else 3.0):
				placed += 1


## With a photo: a tree wherever the canopy is, sized to the blob, over the
## whole map (yards, parks, streets, hillside alike).
func _place_canopy_trees() -> void:
	var step := 2.0
	var z := _bounds.position.y
	while z < _bounds.end.y:
		var x := _bounds.position.x
		while x < _bounds.end.x:
			var p := Vector2(x + _rng.randf_range(-0.6, 0.6), z + _rng.randf_range(-0.6, 0.6))
			if _ortho.is_canopy(p.x, p.y) and _occ.is_free(p.x, p.y, 1.2, Occupancy.BUILDING | Occupancy.ROAD | Occupancy.WATER | Occupancy.PATH):
				var r: float = _ortho.canopy_radius(p.x, p.y)
				if r >= 1.5 and _occ.is_free(p.x, p.y, r * 0.75, Occupancy.PROP):
					var kind := "conifer" if _rng.randf() < 0.2 else "deciduous"
					_add_tree(p, kind, clampf(r / 2.2, 0.6, 1.9))
					_occ.mark_disc(p.x, p.y, r * 0.8, Occupancy.PROP)
					stats["trees"] += 1
			x += step
		z += step


## Sparse sage/juniper over the open ground away from houses.
func _place_scrub() -> void:
	var want := int(_bounds.get_area() / SCRUB_M2_PER)
	for i in want:
		var p := Vector2(_rng.randf_range(_bounds.position.x, _bounds.end.x), _rng.randf_range(_bounds.position.y, _bounds.end.y))
		if not _occ.is_free(p.x, p.y, 2.0, Occupancy.BUILDING | Occupancy.ROAD | Occupancy.WATER | Occupancy.PATH | Occupancy.PROP):
			continue
		if not _occ.is_free(p.x, p.y, 10.0, Occupancy.BUILDING):
			continue
		if _ortho != null and not _ortho.is_open_ground(p.x, p.y):
			continue
		_add_tree(p, "scrub", _rng.randf_range(0.6, 1.3))
		stats["scrub"] += 1


func _try_tree(p: Vector2, kind: String, clearance: float) -> bool:
	if not _bounds.has_point(p):
		return false
	if not _occ.is_free(p.x, p.y, clearance, Occupancy.BUILDING | Occupancy.ROAD | Occupancy.WATER | Occupancy.PATH | Occupancy.PROP):
		return false
	_add_tree(p, kind, _rng.randf_range(0.75, 1.35))
	_occ.mark_disc(p.x, p.y, 2.0, Occupancy.PROP)
	stats["trees"] += 1
	return true


func _add_tree(p: Vector2, kind: String, scale: float) -> void:
	var y: float = _ground.call(p.x, p.y)
	var xf := Transform3D(Basis(Vector3.UP, _rng.randf() * TAU).scaled(Vector3.ONE * scale), Vector3(p.x, y - 0.1, p.y))
	var tint := Color(_rng.randf_range(0.85, 1.1), _rng.randf_range(0.85, 1.1), _rng.randf_range(0.85, 1.05))
	_push(kind, xf, tint)
	if kind != "scrub":
		var shape := CylinderShape3D.new()
		shape.radius = 0.22 * scale
		shape.height = 3.0
		_shapes.append([shape, Transform3D(Basis.IDENTITY, Vector3(p.x, y + 1.5, p.y))])


func _place_parked_cars(roads: Array[Dictionary]) -> void:
	for r in roads:
		var pts: PackedVector2Array = r["pts"]
		if r["service"] == "driveway" and pts.size() >= 2:
			if _rng.randf() > DRIVEWAY_PARK_CHANCE:
				continue
			var total := _length(pts)
			if total < 6.0:
				continue
			var at := _point_at(pts, total * 0.5)
			var dir: Vector2 = at[1]
			# Nose toward the house (away from the street end).
			var street_end := pts[0]
			if _occ.get_at(pts[pts.size() - 1].x, pts[pts.size() - 1].y) & Occupancy.ROAD and not (_occ.get_at(pts[0].x, pts[0].y) & Occupancy.ROAD):
				street_end = pts[pts.size() - 1]
			if (at[0] - street_end).dot(dir) < 0.0:
				dir = -dir
			_try_park(at[0], dir, 1.0)
		elif r["highway"] in ["residential", "unclassified", "living_street"]:
			var total := _length(pts)
			if total < 30.0:
				continue
			var half: float = r["width"] * 0.5
			var d := 10.0 + _rng.randf() * STREET_PARK_SPACING
			while d < total - 10.0:
				if _rng.randf() < STREET_PARK_CHANCE:
					var at := _point_at(pts, d)
					var dir: Vector2 = at[1]
					var side := 1.0 if _rng.randf() < 0.5 else -1.0
					# Right-hand traffic: cars on the right of the road face
					# along it, on the left face against it.
					var normal := Vector2(-dir.y, dir.x) * side
					var pos: Vector2 = at[0] + normal * (half - 1.05)
					_try_park(pos, dir if side > 0.0 else -dir, 2.8)
				d += STREET_PARK_SPACING


func _try_park(pos: Vector2, dir: Vector2, clearance: float) -> void:
	if not _bounds.has_point(pos):
		return
	if not _occ.is_free(pos.x, pos.y, clearance, Occupancy.BUILDING | Occupancy.PROP | Occupancy.DRIVEWAY | Occupancy.WATER):
		return
	var style: String = ["sedan", "sedan", "suv", "suv", "pickup"][_rng.randi() % 5]
	var paint := _rng.randi() % CarMesh.PAINTS.size()
	var y: float = _ground.call(pos.x, pos.y) + 0.12
	# Godot's forward is -Z; yaw so the nose points along dir.
	var yaw := atan2(-dir.x, -dir.y)
	var xf := Transform3D(Basis(Vector3.UP, yaw), Vector3(pos.x, y, pos.y))
	_push("car:%s:%d" % [style, paint], xf, Color.WHITE)
	for w in CarMesh.wheel_positions(style):
		_push("wheel:" + style, xf * Transform3D(Basis.IDENTITY, w), Color.WHITE)
	var d := CarMesh.dims(style)
	var shape := BoxShape3D.new()
	shape.size = d["box_size"]
	var key := "car:%s:%d" % [style, paint]
	var wheel_key := "wheel:" + style
	var n_w: int = instances[wheel_key].size()
	_shapes.append([shape, xf * Transform3D(Basis.IDENTITY, d["box_center"]), key, instances[key].size() - 1,
		{"wheels": [n_w - 4, n_w - 3, n_w - 2, n_w - 1], "wheel_key": wheel_key}])
	_occ.mark_polyline(PackedVector2Array([pos - dir * d["length"] * 0.5, pos + dir * d["length"] * 0.5]), d["width"] * 0.5 + 0.3, Occupancy.PROP)
	stats["parked"] += 1


func _place_street_lights(roads: Array[Dictionary]) -> void:
	for r in roads:
		var spacing: float = LIGHT_SPACING.get(r["highway"], 0.0)
		if spacing <= 0.0:
			continue
		var pts: PackedVector2Array = r["pts"]
		var total := _length(pts)
		var half: float = r["width"] * 0.5
		var d := spacing * 0.5
		var side := 1.0
		while d < total:
			var at := _point_at(pts, d)
			var dir: Vector2 = at[1]
			var normal := Vector2(-dir.y, dir.x) * side
			var pos: Vector2 = at[0] + normal * (half + MapBuilder.CURB_WIDTH + 0.7)
			if _bounds.has_point(pos) and _occ.is_free(pos.x, pos.y, 0.8, Occupancy.BUILDING | Occupancy.PROP | Occupancy.WATER):
				var y: float = _ground.call(pos.x, pos.y)
				# Arm points back toward the road (-normal); the mesh's arm is along -Z.
				var yaw := atan2(normal.x, normal.y)
				var xf := Transform3D(Basis(Vector3.UP, yaw), Vector3(pos.x, y, pos.y))
				_push("light", xf, Color.WHITE)
				var shape := CylinderShape3D.new()
				shape.radius = 0.12
				shape.height = 7.0
				_shapes.append([shape, Transform3D(Basis.IDENTITY, Vector3(pos.x, y + 3.5, pos.y))])
				_occ.mark_disc(pos.x, pos.y, 1.0, Occupancy.PROP)
				stats["lights"] += 1
			d += spacing
			side = -side


## A mailbox at the street end of each driveway, on the right as you leave.
func _place_mailboxes(roads: Array[Dictionary]) -> void:
	for r in roads:
		if r["service"] != "driveway":
			continue
		var pts: PackedVector2Array = r["pts"]
		if pts.size() < 2:
			continue
		var street: Vector2 = pts[pts.size() - 1]
		var dir: Vector2 = (street - pts[0]).normalized()
		var right := Vector2(-dir.y, dir.x)
		var pos: Vector2 = street - dir * 2.2 + right * 3.0
		if not _bounds.has_point(pos) or not _occ.is_free(pos.x, pos.y, 0.4, Occupancy.BUILDING | Occupancy.ROAD | Occupancy.PROP | Occupancy.WATER):
			continue
		var y: float = _ground.call(pos.x, pos.y)
		# Box opens toward the street: local -Z faces `dir`.
		_push("mailbox", Transform3D(Basis(Vector3.UP, atan2(-dir.x, -dir.y)), Vector3(pos.x, y, pos.y)), Color.WHITE)
		var mshape := BoxShape3D.new()
		mshape.size = Vector3(0.3, 1.3, 0.5)
		_shapes.append([mshape, Transform3D(Basis(Vector3.UP, atan2(-dir.x, -dir.y)), Vector3(pos.x, y + 0.65, pos.y)), "mailbox", instances["mailbox"].size() - 1])
		_occ.mark_disc(pos.x, pos.y, 0.6, Occupancy.PROP)
		stats["mailboxes"] += 1


## Suburban driveway life: a basketball hoop at the top of a third of the
## driveways and trash/recycling bins at the kerb of half of them.
func _place_driveway_props(roads: Array[Dictionary]) -> void:
	for r in roads:
		if r["service"] != "driveway":
			continue
		var pts: PackedVector2Array = r["pts"]
		if pts.size() < 2:
			continue
		var house: Vector2 = pts[0]
		var street: Vector2 = pts[pts.size() - 1]
		var dir: Vector2 = (street - house).normalized()
		var right := Vector2(-dir.y, dir.x)
		var yaw := atan2(-dir.x, -dir.y)  # local -Z faces the street
		if _rng.randf() < 0.35:
			# Hoop beside the driveway near the garage, backboard facing the street.
			var pos: Vector2 = house + dir * 3.0 + right * -3.3
			if _bounds.has_point(pos) and _occ.is_free(pos.x, pos.y, 0.4, Occupancy.BUILDING | Occupancy.ROAD | Occupancy.PROP | Occupancy.WATER):
				var y: float = _ground.call(pos.x, pos.y)
				_push("hoop", Transform3D(Basis(Vector3.UP, yaw), Vector3(pos.x, y, pos.y)), Color.WHITE)
				var shape := CylinderShape3D.new()
				shape.radius = 0.12
				shape.height = 3.0
				_shapes.append([shape, Transform3D(Basis.IDENTITY, Vector3(pos.x, y + 1.5, pos.y)), "hoop", instances["hoop"].size() - 1])
				_occ.mark_disc(pos.x, pos.y, 0.6, Occupancy.PROP)
				stats["hoops"] = stats.get("hoops", 0) + 1
		if _rng.randf() < 0.5:
			# Bins at the kerb on the far side from the mailbox; a second one sometimes.
			var n := 1 if _rng.randf() < 0.4 else 2
			for k in n:
				var pos: Vector2 = street - dir * 3.4 + right * (-2.6 - k * 0.9)
				if not _bounds.has_point(pos) or not _occ.is_free(pos.x, pos.y, 0.35, Occupancy.BUILDING | Occupancy.ROAD | Occupancy.PROP | Occupancy.WATER):
					continue
				var y: float = _ground.call(pos.x, pos.y)
				var col := Color(0.12, 0.12, 0.13) if k == 0 else Color(0.15, 0.30, 0.60)
				_push("bin", Transform3D(Basis(Vector3.UP, yaw + _rng.randf_range(-0.2, 0.2)), Vector3(pos.x, y, pos.y)), col)
				var shape := BoxShape3D.new()
				shape.size = Vector3(0.7, 1.1, 0.8)
				_shapes.append([shape, Transform3D(Basis(Vector3.UP, yaw), Vector3(pos.x, y + 0.55, pos.y)), "bin", instances["bin"].size() - 1])
				_occ.mark_disc(pos.x, pos.y, 0.5, Occupancy.PROP)
				stats["bins"] = stats.get("bins", 0) + 1


## A trampoline in the backyard of a quarter of the houses.
func _place_trampolines(buildings: Array[Dictionary]) -> void:
	for bl in buildings:
		if bl["front"] < 0 or bl.get("kind", "house") != "house" or _rng.randf() > 0.25:
			continue
		var out: Vector2 = bl["front_dir"]
		if out == Vector2.ZERO:
			continue
		var rect: Rect2 = bl["rect"]
		var c := rect.get_center()
		var ext := absf(out.x) * rect.size.x * 0.5 + absf(out.y) * rect.size.y * 0.5
		var side := Vector2(-out.y, out.x)
		var pos := c - out * (ext + _rng.randf_range(4.5, 7.0)) + side * _rng.randf_range(-3.0, 3.0)
		if not _bounds.has_point(pos) or not _occ.is_free(pos.x, pos.y, 2.6, Occupancy.BUILDING | Occupancy.ROAD | Occupancy.PROP | Occupancy.WATER | Occupancy.PATH | Occupancy.DRIVEWAY | Occupancy.FENCE):
			continue
		var y: float = _ground.call(pos.x, pos.y)
		_push("trampoline", Transform3D(Basis(Vector3.UP, _rng.randf() * TAU), Vector3(pos.x, y, pos.y)), Color.WHITE)
		var shape := CylinderShape3D.new()
		shape.radius = 2.2
		shape.height = 0.9
		_shapes.append([shape, Transform3D(Basis.IDENTITY, Vector3(pos.x, y + 0.45, pos.y))])
		_occ.mark_disc(pos.x, pos.y, 2.4, Occupancy.PROP)
		stats["trampolines"] = stats.get("trampolines", 0) + 1


## A lamp beside every front door; lit at night with the street lamps.
func _place_porch_lights(doors: Array) -> void:
	for dr in doors:
		var p: Vector2 = dr[0]
		var out: Vector2 = dr[1]
		var side := Vector2(-out.y, out.x)
		var pos := p + side * 0.85 + out * 0.08
		var y: float = _ground.call(p.x, p.y)
		_push("porch_light", Transform3D(Basis(Vector3.UP, atan2(-out.x, -out.y)), Vector3(pos.x, y + 2.15, pos.y)), Color.WHITE)
		stats["porch_lights"] = stats.get("porch_lights", 0) + 1


## Stop signs where a minor road meets a bigger one, and at 4-way
## junctions of minor roads (all-way stop), on the right of each approach.
func _place_stop_signs(roads: Array[Dictionary], signalised: Dictionary = {}) -> void:
	var rank := {"primary": 4, "secondary": 3, "tertiary": 2, "unclassified": 1, "residential": 1, "living_street": 0}
	var junctions: Dictionary = {}  # key -> Array of {end point, incoming dir, highway, width}
	for r in roads:
		if not rank.has(r["highway"]):
			continue
		var pts: PackedVector2Array = r["pts"]
		if pts.size() < 2:
			continue
		for end in [[pts[0], (pts[0] - pts[1]).normalized()], [pts[pts.size() - 1], (pts[pts.size() - 1] - pts[pts.size() - 2]).normalized()]]:
			var key := Vector2i(roundi(end[0].x / 1.5), roundi(end[0].y / 1.5))
			if not junctions.has(key):
				junctions[key] = []
			junctions[key].append({"p": end[0], "in": end[1], "highway": r["highway"], "width": r["width"]})
	for key in junctions:
		var arms: Array = junctions[key]
		if arms.size() < 3 or signalised.has(key):
			continue
		var top := 0
		for a in arms:
			top = maxi(top, rank[a["highway"]])
		var all_way := arms.size() >= 4 and top <= 1
		for a in arms:
			if not (all_way or rank[a["highway"]] < top):
				continue
			var d_in: Vector2 = a["in"]  # travel direction toward the junction
			var right := Vector2(-d_in.y, d_in.x)
			var pos: Vector2 = a["p"] - d_in * 3.5 + right * (a["width"] * 0.5 + MapBuilder.CURB_WIDTH + 0.5)
			if not _bounds.has_point(pos) or not _occ.is_free(pos.x, pos.y, 0.4, Occupancy.BUILDING | Occupancy.PROP | Occupancy.WATER):
				continue
			var y: float = _ground.call(pos.x, pos.y)
			# Face (+Z) toward the approaching traffic: forward (-Z) = d_in.
			_push("stop", Transform3D(Basis(Vector3.UP, atan2(-d_in.x, -d_in.y)), Vector3(pos.x, y, pos.y)), Color.WHITE)
			var shape := CylinderShape3D.new()
			shape.radius = 0.08
			shape.height = 2.4
			_shapes.append([shape, Transform3D(Basis.IDENTITY, Vector3(pos.x, y + 1.2, pos.y)), "stop", instances["stop"].size() - 1])
			_occ.mark_disc(pos.x, pos.y, 0.5, Occupancy.PROP)
			stats["stop_signs"] += 1


## Fences on real lot lines: every parcel edge except street frontage, and
## not within FRONT_SETBACK of a road (front yards are open). Shared
## boundaries are fenced once.
func _place_parcel_fences(parcels: Array[PackedVector2Array]) -> void:
	for ring in parcels:
		var area := absf(_signed_area(ring))
		if area < 150.0 or area > 6000.0:
			continue  # not a house lot
		for i in ring.size():
			var a := ring[i]
			var b := ring[(i + 1) % ring.size()]
			var mid := (a + b) * 0.5
			if not _occ.is_free(mid.x, mid.y, 3.5, Occupancy.ROAD):
				continue  # frontage
			_fence_line(a, b, FRONT_SETBACK)
	stats["parcel_fences"] = stats["fence_panels"]


## Backyard fences: a U behind each house (two sides running back from
## the rear corners, closed at the back), in FENCE_PANEL-metre panels that
## are skipped wherever something else already is.
func _place_fences(buildings: Array[Dictionary]) -> void:
	for b in buildings:
		var front: Vector2 = b["front_dir"]
		if front == Vector2.ZERO or b["height"] > 12.0 or _rng.randf() > 0.8:
			continue
		var ring: PackedVector2Array = b["ring"]
		var side := Vector2(-front.y, front.x)
		# Extents of the footprint along the facing axis and sideways.
		var lo_f := INF
		var hi_f := -INF
		var lo_s := INF
		var hi_s := -INF
		for p in ring:
			lo_f = minf(lo_f, p.dot(front))
			hi_f = maxf(hi_f, p.dot(front))
			lo_s = minf(lo_s, p.dot(side))
			hi_s = maxf(hi_s, p.dot(side))
		var back_f := lo_f - FENCE_DEPTH
		var s0 := lo_s - FENCE_SIDE
		var s1 := hi_s + FENCE_SIDE
		var corner := func(f: float, s: float) -> Vector2:
			return front * f + side * s
		for seg in [[corner.call(lo_f + 1.0, s0), corner.call(back_f, s0)],
				[corner.call(back_f, s0), corner.call(back_f, s1)],
				[corner.call(back_f, s1), corner.call(lo_f + 1.0, s1)]]:
			_fence_line(seg[0], seg[1])


func _fence_line(a: Vector2, b: Vector2, road_clearance: float = 0.0) -> void:
	var length := a.distance_to(b)
	if length < FENCE_PANEL:
		return
	var dir := (b - a) / length
	var n := int(length / FENCE_PANEL)
	for i in n:
		var p0 := a + dir * (i * FENCE_PANEL)
		var p1 := p0 + dir * FENCE_PANEL
		var mid := (p0 + p1) * 0.5
		if not _bounds.has_point(mid):
			continue
		# Both ends and the middle must be clear; a neighbour's fence on the
		# same line is fine (shared boundary).
		var clear := true
		for q in [p0.lerp(p1, 0.1), mid, p0.lerp(p1, 0.9)]:
			if not _occ.is_free(q.x, q.y, 0.6, Occupancy.BUILDING | Occupancy.ROAD | Occupancy.DRIVEWAY | Occupancy.PATH | Occupancy.WATER):
				clear = false
		if road_clearance > 0.0 and not _occ.is_free(mid.x, mid.y, road_clearance, Occupancy.ROAD):
			clear = false  # front yard stays open
		if not _occ.is_free(mid.x, mid.y, 0.5, Occupancy.FENCE):
			clear = false  # the neighbour already fenced this line
		if not clear:
			continue
		var y0: float = _ground.call(p0.x, p0.y)
		var y1: float = _ground.call(p1.x, p1.y)
		var y := minf(y0, y1)
		# Mesh runs from the origin along -Z by FENCE_PANEL; yaw so -Z = dir.
		var xf := Transform3D(Basis(Vector3.UP, atan2(-dir.x, -dir.y)), Vector3(p0.x, y, p0.y))
		_push("fence", xf, Color.WHITE)
		var shape := BoxShape3D.new()
		shape.size = Vector3(0.1, FENCE_HEIGHT, FENCE_PANEL)
		_shapes.append([shape, xf * Transform3D(Basis.IDENTITY, Vector3(0, FENCE_HEIGHT * 0.5, -FENCE_PANEL * 0.5))])
		_occ.mark_polyline(PackedVector2Array([p0, p1]), 0.3, Occupancy.FENCE)
		stats["fence_panels"] += 1


# --- meshes ----------------------------------------------------------------

func _mailbox_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var post := BoxMesh.new()
	post.size = Vector3(0.1, 1.05, 0.1)
	st.append_from(post, 0, Transform3D(Basis.IDENTITY, Vector3(0, 0.525, 0)))
	var mesh := st.commit()
	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color(0.40, 0.30, 0.20)
	mesh.surface_set_material(0, wood)
	var bx := SurfaceTool.new()
	bx.begin(Mesh.PRIMITIVE_TRIANGLES)
	var box := BoxMesh.new()
	box.size = Vector3(0.22, 0.24, 0.5)
	bx.append_from(box, 0, Transform3D(Basis.IDENTITY, Vector3(0, 1.17, 0)))
	mesh = bx.commit(mesh)
	var metal := StandardMaterial3D.new()
	metal.albedo_color = Color(0.15, 0.15, 0.16)
	metal.metallic = 0.5
	metal.roughness = 0.5
	mesh.surface_set_material(1, metal)
	return mesh


func _stop_sign_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.append_from(_cyl(0.035, 0.035, 2.2), 0, Transform3D(Basis.IDENTITY, Vector3(0, 1.1, 0)))
	var mesh := st.commit()
	var gray := StandardMaterial3D.new()
	gray.albedo_color = Color(0.5, 0.5, 0.52)
	gray.metallic = 0.4
	mesh.surface_set_material(0, gray)
	# Octagon facing +Z (and its back), centred 2.2 m up, 0.75 m across.
	var face := SurfaceTool.new()
	face.begin(Mesh.PRIMITIVE_TRIANGLES)
	var c := Vector3(0, 2.2, 0)
	var r := 0.375
	for i in 8:
		var a0 := TAU * (i + 0.5) / 8
		var a1 := TAU * (i + 1.5) / 8
		var p0 := c + Vector3(cos(a0) * r, sin(a0) * r, 0)
		var p1 := c + Vector3(cos(a1) * r, sin(a1) * r, 0)
		for v in [c + Vector3(0, 0, 0.012), p0 + Vector3(0, 0, 0.012), p1 + Vector3(0, 0, 0.012)]:
			face.set_normal(Vector3.BACK)
			face.add_vertex(v)
		for v in [c, p1, p0]:
			face.set_normal(Vector3.FORWARD)
			face.add_vertex(v)
	mesh = face.commit(mesh)
	var red := StandardMaterial3D.new()
	red.albedo_color = Color(0.75, 0.08, 0.08)
	mesh.surface_set_material(1, red)
	# White band ("STOP" is below the resolution this is seen at).
	var band := SurfaceTool.new()
	band.begin(Mesh.PRIMITIVE_TRIANGLES)
	var bb := BoxMesh.new()
	bb.size = Vector3(0.55, 0.16, 0.01)
	band.append_from(bb, 0, Transform3D(Basis.IDENTITY, c + Vector3(0, 0, 0.02)))
	mesh = band.commit(mesh)
	var white := StandardMaterial3D.new()
	white.albedo_color = Color(0.95, 0.95, 0.95)
	mesh.surface_set_material(2, white)
	return mesh


## One vinyl fence panel: two posts, two rails, pickets, from the origin
## along -Z.
func _fence_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var post := BoxMesh.new()
	post.size = Vector3(0.12, FENCE_HEIGHT + 0.05, 0.12)
	st.append_from(post, 0, Transform3D(Basis.IDENTITY, Vector3(0, (FENCE_HEIGHT + 0.05) * 0.5, 0)))
	var board := BoxMesh.new()
	board.size = Vector3(0.03, FENCE_HEIGHT - 0.1, FENCE_PANEL - 0.12)
	st.append_from(board, 0, Transform3D(Basis.IDENTITY, Vector3(0, (FENCE_HEIGHT - 0.1) * 0.5 + 0.05, -FENCE_PANEL * 0.5)))
	for ry in [0.3, FENCE_HEIGHT - 0.25]:
		var rail := BoxMesh.new()
		rail.size = Vector3(0.08, 0.12, FENCE_PANEL)
		st.append_from(rail, 0, Transform3D(Basis.IDENTITY, Vector3(0, ry, -FENCE_PANEL * 0.5)))
	var mesh := st.commit()
	var vinyl := StandardMaterial3D.new()
	vinyl.albedo_color = Color(0.86, 0.82, 0.72)
	vinyl.roughness = 0.6
	mesh.surface_set_material(0, vinyl)
	return mesh


func _tree_mesh(kind: String) -> ArrayMesh:
	var trunk := SurfaceTool.new()
	trunk.begin(Mesh.PRIMITIVE_TRIANGLES)
	var leaves := SurfaceTool.new()
	leaves.begin(Mesh.PRIMITIVE_TRIANGLES)
	match kind:
		"deciduous":
			trunk.append_from(_cyl(0.14, 0.22, 2.6), 0, Transform3D(Basis.IDENTITY, Vector3(0, 1.3, 0)))
			for blob in [[Vector3(0, 4.3, 0), 2.0], [Vector3(0.9, 3.5, 0.5), 1.5], [Vector3(-0.8, 3.7, -0.6), 1.4], [Vector3(0.2, 5.4, -0.3), 1.3]]:
				leaves.append_from(_sphere(blob[1]), 0, Transform3D(Basis.IDENTITY, blob[0]))
		"conifer":
			trunk.append_from(_cyl(0.10, 0.20, 2.0), 0, Transform3D(Basis.IDENTITY, Vector3(0, 1.0, 0)))
			for tier in [[1.5, 2.2, 2.6], [3.6, 1.7, 2.6], [5.6, 1.2, 2.4]]:
				leaves.append_from(_cone(tier[1], tier[2]), 0, Transform3D(Basis.IDENTITY, Vector3(0, tier[0] + tier[2] * 0.5, 0)))
		"scrub":
			for blob in [[Vector3(0, 0.55, 0), 0.7], [Vector3(0.5, 0.45, 0.3), 0.5], [Vector3(-0.45, 0.4, -0.2), 0.45]]:
				leaves.append_from(_sphere(blob[1]), 0, Transform3D(Basis.IDENTITY, blob[0]))
	var mesh := ArrayMesh.new()
	var leaf_mat := StandardMaterial3D.new()
	leaf_mat.albedo_color = LEAF_COLORS[kind]
	leaf_mat.vertex_color_use_as_albedo = true  # multiplied by the instance tint
	leaf_mat.roughness = 1.0
	if kind != "scrub":
		mesh = trunk.commit()
		var bark := StandardMaterial3D.new()
		bark.albedo_color = TREE_TRUNK
		bark.vertex_color_use_as_albedo = true
		bark.roughness = 1.0
		mesh.surface_set_material(0, bark)
	mesh = leaves.commit(mesh)
	mesh.surface_set_material(mesh.get_surface_count() - 1, leaf_mat)
	return mesh


func _light_mesh() -> ArrayMesh:
	var pole := SurfaceTool.new()
	pole.begin(Mesh.PRIMITIVE_TRIANGLES)
	pole.append_from(_cyl(0.07, 0.11, 7.0), 0, Transform3D(Basis.IDENTITY, Vector3(0, 3.5, 0)))
	var arm := BoxMesh.new()
	arm.size = Vector3(0.1, 0.1, 1.8)
	pole.append_from(arm, 0, Transform3D(Basis.IDENTITY, Vector3(0, 6.9, -0.9)))
	var mesh := pole.commit()
	var gray := StandardMaterial3D.new()
	gray.albedo_color = Color(0.45, 0.46, 0.48)
	gray.metallic = 0.4
	gray.roughness = 0.5
	mesh.surface_set_material(0, gray)
	var head := SurfaceTool.new()
	head.begin(Mesh.PRIMITIVE_TRIANGLES)
	var hb := BoxMesh.new()
	hb.size = Vector3(0.35, 0.18, 0.7)
	head.append_from(hb, 0, Transform3D(Basis.IDENTITY, Vector3(0, 6.85, -1.7)))
	mesh = head.commit(mesh)
	var lamp := StandardMaterial3D.new()
	lamp.albedo_color = Color(0.9, 0.9, 0.85)
	lamp.emission_enabled = true
	lamp.emission = Color(1.0, 0.95, 0.8)
	lamp.emission_energy_multiplier = 0.0
	mesh.surface_set_material(1, lamp)
	lamp_material = lamp
	return mesh


func _hoop_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.append_from(_cyl(0.05, 0.06, 3.05), 0, Transform3D(Basis.IDENTITY, Vector3(0, 1.525, 0)))
	var base := _cyl(0.4, 0.45, 0.3)
	st.append_from(base, 0, Transform3D(Basis.IDENTITY, Vector3(0, 0.15, 0)))
	var arm := BoxMesh.new()
	arm.size = Vector3(0.08, 0.08, 0.6)
	st.append_from(arm, 0, Transform3D(Basis.IDENTITY, Vector3(0, 2.95, -0.3)))
	var mesh := st.commit()
	var gray := StandardMaterial3D.new()
	gray.albedo_color = Color(0.2, 0.2, 0.22)
	gray.metallic = 0.3
	mesh.surface_set_material(0, gray)
	var bb := SurfaceTool.new()
	bb.begin(Mesh.PRIMITIVE_TRIANGLES)
	var board := BoxMesh.new()
	board.size = Vector3(1.1, 0.75, 0.04)
	bb.append_from(board, 0, Transform3D(Basis.IDENTITY, Vector3(0, 3.2, -0.6)))
	mesh = bb.commit(mesh)
	var white := StandardMaterial3D.new()
	white.albedo_color = Color(0.92, 0.92, 0.9)
	mesh.surface_set_material(1, white)
	var rim := SurfaceTool.new()
	rim.begin(Mesh.PRIMITIVE_TRIANGLES)
	var torus := TorusMesh.new()
	torus.inner_radius = 0.21
	torus.outer_radius = 0.24
	torus.rings = 12
	torus.ring_segments = 6
	rim.append_from(torus, 0, Transform3D(Basis.IDENTITY, Vector3(0, 3.05, -0.85)))
	mesh = rim.commit(mesh)
	var orange := StandardMaterial3D.new()
	orange.albedo_color = Color(0.9, 0.35, 0.1)
	mesh.surface_set_material(2, orange)
	return mesh


func _bin_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var body := BoxMesh.new()
	body.size = Vector3(0.62, 1.0, 0.72)
	st.append_from(body, 0, Transform3D(Basis.IDENTITY, Vector3(0, 0.55, 0)))
	var lid := BoxMesh.new()
	lid.size = Vector3(0.68, 0.08, 0.78)
	st.append_from(lid, 0, Transform3D(Basis.IDENTITY, Vector3(0, 1.09, 0)))
	var mesh := st.commit()
	var plastic := StandardMaterial3D.new()
	plastic.vertex_color_use_as_albedo = true
	plastic.roughness = 0.7
	mesh.surface_set_material(0, plastic)
	var wh := SurfaceTool.new()
	wh.begin(Mesh.PRIMITIVE_TRIANGLES)
	for sx in [-0.28, 0.28]:
		var w := _cyl(0.09, 0.09, 0.05)
		wh.append_from(w, 0, Transform3D(Basis(Vector3.FORWARD, PI * 0.5), Vector3(sx, 0.09, 0.3)))
	mesh = wh.commit(mesh)
	var black := StandardMaterial3D.new()
	black.albedo_color = Color(0.08, 0.08, 0.08)
	mesh.surface_set_material(1, black)
	return mesh


func _trampoline_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var mat := _cyl(1.85, 1.85, 0.04)
	mat.radial_segments = 16
	st.append_from(mat, 0, Transform3D(Basis.IDENTITY, Vector3(0, 0.86, 0)))
	var mesh := st.commit()
	var black := StandardMaterial3D.new()
	black.albedo_color = Color(0.1, 0.1, 0.1)
	black.roughness = 0.9
	mesh.surface_set_material(0, black)
	var pad := SurfaceTool.new()
	pad.begin(Mesh.PRIMITIVE_TRIANGLES)
	var ring := TorusMesh.new()
	ring.inner_radius = 1.8
	ring.outer_radius = 2.15
	ring.rings = 16
	ring.ring_segments = 5
	pad.append_from(ring, 0, Transform3D(Basis.IDENTITY, Vector3(0, 0.9, 0)))
	mesh = pad.commit(mesh)
	var blue := StandardMaterial3D.new()
	blue.albedo_color = Color(0.1, 0.3, 0.6)
	mesh.surface_set_material(1, blue)
	var frame := SurfaceTool.new()
	frame.begin(Mesh.PRIMITIVE_TRIANGLES)
	for k in 6:
		var a := TAU * k / 6.0
		var leg := _cyl(0.025, 0.025, 0.88)
		frame.append_from(leg, 0, Transform3D(Basis.IDENTITY, Vector3(cos(a) * 1.9, 0.44, sin(a) * 1.9)))
		var pole := _cyl(0.02, 0.02, 2.0)
		frame.append_from(pole, 0, Transform3D(Basis.IDENTITY, Vector3(cos(a) * 2.05, 1.9, sin(a) * 2.05)))
	mesh = frame.commit(mesh)
	var steel := StandardMaterial3D.new()
	steel.albedo_color = Color(0.55, 0.55, 0.58)
	steel.metallic = 0.5
	mesh.surface_set_material(2, steel)
	var net := SurfaceTool.new()
	net.begin(Mesh.PRIMITIVE_TRIANGLES)
	var netm := _cyl(2.05, 2.05, 1.9)
	netm.radial_segments = 12
	net.append_from(netm, 0, Transform3D(Basis.IDENTITY, Vector3(0, 1.9, 0)))
	mesh = net.commit(mesh)
	var mesh_mat := StandardMaterial3D.new()
	mesh_mat.albedo_color = Color(0.2, 0.2, 0.2, 0.35)
	mesh_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mesh_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mesh.surface_set_material(3, mesh_mat)
	return mesh


func _porch_light_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var bracket := BoxMesh.new()
	bracket.size = Vector3(0.1, 0.16, 0.06)
	st.append_from(bracket, 0, Transform3D(Basis.IDENTITY, Vector3(0, 0, 0.03)))
	var mesh := st.commit()
	var black := StandardMaterial3D.new()
	black.albedo_color = Color(0.08, 0.08, 0.08)
	mesh.surface_set_material(0, black)
	var glass := SurfaceTool.new()
	glass.begin(Mesh.PRIMITIVE_TRIANGLES)
	var lamp := BoxMesh.new()
	lamp.size = Vector3(0.14, 0.22, 0.14)
	glass.append_from(lamp, 0, Transform3D(Basis.IDENTITY, Vector3(0, -0.02, -0.1)))
	mesh = glass.commit(mesh)
	mesh.surface_set_material(1, lamp_material)  # shares the street-lamp glow
	return mesh


func _cyl(top: float, bottom: float, height: float) -> CylinderMesh:
	var m := CylinderMesh.new()
	m.top_radius = top
	m.bottom_radius = bottom
	m.height = height
	m.radial_segments = 7
	m.rings = 1
	return m


func _cone(radius: float, height: float) -> CylinderMesh:
	var m := _cyl(0.0, radius, height)
	m.radial_segments = 8
	return m


func _sphere(radius: float) -> SphereMesh:
	var m := SphereMesh.new()
	m.radius = radius
	m.height = radius * 2.0
	m.radial_segments = 8
	m.rings = 5
	return m


## Draw range (m) per prop kind; 0 = always. Small things vanish first.
const RANGES := {"deciduous": 1200.0, "conifer": 1200.0, "scrub": 500.0, "light": 1000.0,
	"fence": 400.0, "mailbox": 250.0, "stop": 350.0, "hoop": 300.0, "bin": 250.0,
	"trampoline": 350.0, "porch_light": 250.0}


## One MultiMesh per map tile for a prop kind, under a group node, so the
## renderer culls tiles out of view or out of range.
func _multimesh(name: String, mesh: Mesh) -> Node3D:
	var group := Node3D.new()
	group.name = name.replace(":", "_")
	var kind := name.split(":")[0]
	var range_m: float = RANGES.get(kind, 900.0)
	var xfs: Array = instances[name]
	var cols: Array = _colors[name]
	var slots: Array = []
	slots.resize(xfs.size())
	_slots[name] = slots
	var by_tile := {}
	for i in xfs.size():
		var o: Vector3 = (xfs[i] as Transform3D).origin
		var key := Vector2i(floori(o.x / MapBuilder.TILE), floori(o.z / MapBuilder.TILE))
		if not by_tile.has(key):
			by_tile[key] = []
		by_tile[key].append(i)
	for key in by_tile:
		var ids: Array = by_tile[key]
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.mesh = mesh
		mm.instance_count = ids.size()
		for k in ids.size():
			mm.set_instance_transform(k, xfs[ids[k]])
			mm.set_instance_color(k, cols[ids[k]])
			slots[ids[k]] = [mm, k]
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "T%d_%d" % [key.x, key.y]
		mmi.multimesh = mm
		if range_m > 0.0:
			mmi.visibility_range_end = range_m
			mmi.visibility_range_end_margin = 15.0
			mmi.set_meta("base_range", range_m)
		group.add_child(mmi)
	return group


func _push(key: String, xf: Transform3D, color: Color) -> void:
	if not instances.has(key):
		instances[key] = []
		_colors[key] = []
	instances[key].append(xf)
	_colors[key].append(color)


# --- geometry helpers ------------------------------------------------------

func _length(pts: PackedVector2Array) -> float:
	var t := 0.0
	for i in pts.size() - 1:
		t += pts[i].distance_to(pts[i + 1])
	return t


## [point, unit direction] at distance d along the polyline.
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
	return [pts[n - 1], (pts[n - 1] - pts[n - 2]).normalized() if n >= 2 else Vector2.RIGHT]


func _signed_area(ring: PackedVector2Array) -> float:
	var a := 0.0
	for i in ring.size():
		var p := ring[i]
		var q := ring[(i + 1) % ring.size()]
		a += p.x * q.y - q.x * p.y
	return a * 0.5
