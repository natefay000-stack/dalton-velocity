extends Node3D
## Light rail: rail ways are joined into lines at shared endpoints and a
## train shuttles along each long enough line, stopping now and then as
## if at platforms. Trains are kinematic bodies: cars cannot drive
## through them.

const SNAP := 2.0
const MIN_LINE := 300.0
const SPEED := 13.0
const CAR_LEN := 24.0
const STOP_EVERY := 420.0
const STOP_FOR := 9.0

var trains: Array[Dictionary] = []
var ground: Callable
var _lines: Array[Dictionary] = []  # {pts, length, name}


func setup(rails: Array[Dictionary], ground_fn: Callable, seed: int = 1) -> void:
	ground = ground_fn
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	_lines = _join(rails)
	for line in _lines:
		if line["length"] < MIN_LINE:
			continue
		_spawn(line, rng.randf() * line["length"], 1 if rng.randf() < 0.5 else -1)


## Chains of rail ways that meet end to end (longest first).
static func _join(rails: Array[Dictionary]) -> Array[Dictionary]:
	var used := {}
	var out: Array[Dictionary] = []
	var key := func(p: Vector2) -> Vector2i: return Vector2i(roundi(p.x / SNAP), roundi(p.y / SNAP))
	for i in rails.size():
		if used.has(i):
			continue
		used[i] = true
		var pts: PackedVector2Array = (rails[i]["pts"] as PackedVector2Array).duplicate()
		var name: String = rails[i]["name"]
		# Grow at both ends while an unused way starts or ends where we stop.
		var grew := true
		while grew:
			grew = false
			for j in rails.size():
				if used.has(j):
					continue
				var q: PackedVector2Array = rails[j]["pts"]
				var head: Vector2i = key.call(pts[0])
				var tail: Vector2i = key.call(pts[pts.size() - 1])
				var qh: Vector2i = key.call(q[0])
				var qt: Vector2i = key.call(q[q.size() - 1])
				if qh == tail:
					for k in range(1, q.size()):
						pts.append(q[k])
				elif qt == tail:
					for k in range(q.size() - 2, -1, -1):
						pts.append(q[k])
				elif qt == head:
					var np := PackedVector2Array()
					for k in range(q.size() - 1):
						np.append(q[k])
					np.append_array(pts)
					pts = np
				elif qh == head:
					var np := PackedVector2Array()
					for k in range(q.size() - 1, 0, -1):
						np.append(q[k])
					np.append_array(pts)
					pts = np
				else:
					continue
				used[j] = true
				grew = true
				if name == "" and rails[j]["name"] != "":
					name = rails[j]["name"]
		var length := 0.0
		for k in pts.size() - 1:
			length += pts[k].distance_to(pts[k + 1])
		out.append({"pts": pts, "length": length, "name": name})
	out.sort_custom(func(a, b): return a["length"] > b["length"])
	return out


func lines() -> Array[Dictionary]:
	return _lines


func _spawn(line: Dictionary, dist: float, dir: int) -> void:
	var body := AnimatableBody3D.new()
	body.sync_to_physics = true
	body.set_meta("train", true)
	var cars: Array[Node3D] = []
	for i in 2:
		var car := Node3D.new()
		var mi := MeshInstance3D.new()
		mi.mesh = _car_mesh()
		car.add_child(mi)
		var shape := BoxShape3D.new()
		shape.size = Vector3(2.65, 3.6, CAR_LEN - 0.4)
		var cs := CollisionShape3D.new()
		cs.shape = shape
		cs.position = Vector3(0, 1.9, 0)
		car.add_child(cs)
		body.add_child(car)
		cars.append(car)
	add_child(body)
	trains.append({"node": body, "cars": cars, "line": line, "dist": dist, "dir": dir, "speed": 0.0,
		"next_stop": dist + dir * STOP_EVERY * 0.25, "stopped": 0.0})
	_place(trains[trains.size() - 1])


func _physics_process(delta: float) -> void:
	for t in trains:
		_drive(t, delta)


func _drive(t: Dictionary, delta: float) -> void:
	var line: Dictionary = t["line"]
	var length: float = line["length"]
	if t["stopped"] > 0.0:
		t["stopped"] -= delta
		t["speed"] = 0.0
		_place(t)
		return
	var to_stop: float = (t["next_stop"] - t["dist"]) * t["dir"]
	var to_end: float = (length - t["dist"]) if t["dir"] > 0 else t["dist"]
	var target := SPEED
	target = minf(target, 1.0 + maxf(0.0, minf(to_stop, to_end)) * 0.35)
	if target > t["speed"]:
		t["speed"] = minf(target, t["speed"] + 1.2 * delta)
	else:
		t["speed"] = maxf(target, t["speed"] - 1.8 * delta)
	t["dist"] += t["speed"] * delta * t["dir"]
	if to_stop <= 0.2 or to_end <= 0.2:
		t["stopped"] = STOP_FOR
		if to_end <= 0.2:
			t["dir"] = -t["dir"]
			t["dist"] = clampf(t["dist"], 0.0, length)
		t["next_stop"] = t["dist"] + t["dir"] * STOP_EVERY
	_place(t)


func _place(t: Dictionary) -> void:
	var line: Dictionary = t["line"]
	var pts: PackedVector2Array = line["pts"]
	var body: Node3D = t["node"]
	var cars: Array = t["cars"]
	# Lead car centred on the train position, second car behind it along the track.
	for i in cars.size():
		var d: float = clampf(t["dist"] - t["dir"] * (i * (CAR_LEN + 0.6)), 0.0, line["length"])
		var at := _point_at(pts, d)
		var p: Vector2 = at[0]
		var dir: Vector2 = at[1] * t["dir"]
		var y: float = ground.call(p.x, p.y)
		var xf := Transform3D(Basis(Vector3.UP, atan2(-dir.x, -dir.y)), Vector3(p.x, y + 0.1, p.y))
		if i == 0:
			body.global_transform = xf
		(cars[i] as Node3D).global_transform = xf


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


static var _mesh: ArrayMesh


static func _car_mesh() -> ArrayMesh:
	if _mesh != null:
		return _mesh
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var body := BoxMesh.new()
	body.size = Vector3(2.6, 2.6, CAR_LEN)
	st.append_from(body, 0, Transform3D(Basis.IDENTITY, Vector3(0, 1.9, 0)))
	var skirt := BoxMesh.new()
	skirt.size = Vector3(2.4, 0.5, CAR_LEN - 1.0)
	st.append_from(skirt, 0, Transform3D(Basis.IDENTITY, Vector3(0, 0.4, 0)))
	_mesh = st.commit()
	var paint := StandardMaterial3D.new()
	paint.albedo_color = Color(0.9, 0.9, 0.88)
	paint.metallic = 0.3
	paint.roughness = 0.4
	_mesh.surface_set_material(0, paint)
	var band := SurfaceTool.new()
	band.begin(Mesh.PRIMITIVE_TRIANGLES)
	var stripe := BoxMesh.new()
	stripe.size = Vector3(2.64, 0.5, CAR_LEN)
	band.append_from(stripe, 0, Transform3D(Basis.IDENTITY, Vector3(0, 1.0, 0)))
	_mesh = band.commit(_mesh)
	var red := StandardMaterial3D.new()
	red.albedo_color = Color(0.75, 0.12, 0.1)
	_mesh.surface_set_material(1, red)
	var glass := SurfaceTool.new()
	glass.begin(Mesh.PRIMITIVE_TRIANGLES)
	for sx in [-1.0, 1.0]:
		var win := BoxMesh.new()
		win.size = Vector3(0.05, 1.0, CAR_LEN - 2.0)
		glass.append_from(win, 0, Transform3D(Basis.IDENTITY, Vector3(sx * 1.31, 2.3, 0)))
	var front := BoxMesh.new()
	front.size = Vector3(2.0, 1.0, 0.05)
	glass.append_from(front, 0, Transform3D(Basis.IDENTITY, Vector3(0, 2.3, -CAR_LEN * 0.5 - 0.01)))
	_mesh = glass.commit(_mesh)
	var gm := StandardMaterial3D.new()
	gm.albedo_color = Color(0.2, 0.28, 0.35)
	gm.metallic = 0.5
	gm.roughness = 0.1
	_mesh.surface_set_material(2, gm)
	return _mesh
