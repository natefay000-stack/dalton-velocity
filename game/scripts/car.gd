extends VehicleBody3D
## Drivable car built from primitives. Uses Godot's raycast vehicle model:
## rear-wheel drive, front-wheel steering.

@export var max_engine_force := 4200.0
@export var max_brake := 60.0
@export var max_steer := 0.55
@export var steer_speed := 3.0
@export var top_speed_kmh := 120.0
@export var body_color := Color(0.62, 0.10, 0.09)
## "sedan", "suv" or "pickup" (see car_mesh.gd).
@export var style := "sedan"
## Appearance of the person shown behind the wheel while driving.
@export var driver_look_seed := 1


func set_driving(on: bool) -> void:
	driving = on
	if driver != null:
		driver.visible = on

const CarMesh := preload("res://scripts/car_mesh.gd")
const Humanoid := preload("res://scripts/humanoid.gd")

## Crash with `severity` 0..1 at a world point.
signal crashed(severity: float, point: Vector3)
## Ran into a knockable prop's collision shape with this impulse (kg m/s).
signal hit_prop(shape: CollisionShape3D, impulse: Vector3)
## Ran into a pedestrian's body at this velocity.
signal hit_pedestrian(body: Node, velocity: Vector3)
## Ran into an AI car (police or not) at this velocity.
signal hit_vehicle(body: Node, velocity: Vector3, police: bool)

## Tyre grip multiplier from the weather (1 = dry).
var grip := 1.0:
	set(v):
		grip = v
		for w in get_children():
			if w is VehicleWheel3D:
				w.wheel_friction_slip = (2.8 if w.use_as_steering else 2.5) * grip

## 0 = pristine, 1 = wrecked (engine dead until R).
var damage := 0.0
var wrecked := false
var _vel_prev := Vector3.ZERO
var _vel_prev2 := Vector3.ZERO
var _pending_hits: Array = []
var _body_mesh: MeshInstance3D
var _smoke: GPUParticles3D

var driving := false
var driver: Node3D = null
var _headlights: Array[SpotLight3D] = []
## Brake lights: this car's own copy of the taillight material.
var _tail_mat: StandardMaterial3D
var _reverse_mat: StandardMaterial3D
var _night := false
var braking := false
var reversing := false
var skidding := false
## Where skid marks go (a skid_marks.gd node), set by main; null = none.
var skid_marks: Node = null
var _skid_acc := 0.0
var _smoke_rear: Array[GPUParticles3D] = []
## Rear wheels, for slip readings.
var _rear_wheels: Array[VehicleWheel3D] = []


func set_headlights(on: bool) -> void:
	_night = on
	for l in _headlights:
		l.visible = on
	_update_lights()


func _update_lights() -> void:
	if _tail_mat != null:
		_tail_mat.emission_energy_multiplier = 3.5 if braking else (1.6 if _night else 0.0)
	if _reverse_mat != null:
		_reverse_mat.emission_energy_multiplier = 3.0 if reversing else 0.0
## Seat position for a driver model (feet on the floor), local space.
var driver_seat := Vector3(-0.38, 0.0, -0.2)
## A passenger model (a taxi fare) in the other front seat; null when empty.
var passenger: Node3D = null


func _ready() -> void:
	mass = 1200.0 if style == "sedan" else 1700.0
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0, 0.35, 0)
	angular_damp = 0.5

	var d := CarMesh.dims(style)
	var shape := BoxShape3D.new()
	shape.size = d["box_size"] - Vector3(0.1, 0.0, 0.1)
	var cs := CollisionShape3D.new()
	cs.shape = shape
	cs.position = d["box_center"]
	add_child(cs)

	var body := MeshInstance3D.new()
	body.name = "Body"
	body.mesh = CarMesh.build_body(style, body_color)
	add_child(body)
	_body_mesh = body
	# Own taillight material so the brakes can light it; reverse lamps beside them.
	_tail_mat = CarMesh.taillight_material.duplicate()
	body.mesh.surface_set_material(4, _tail_mat)
	_reverse_mat = StandardMaterial3D.new()
	_reverse_mat.albedo_color = Color(0.95, 0.95, 0.9)
	_reverse_mat.emission_enabled = true
	_reverse_mat.emission = Color(1, 1, 0.95)
	_reverse_mat.emission_energy_multiplier = 0.0
	for sx in [-1.0, 1.0]:
		var rl := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(0.16, 0.1, 0.05)
		bm.material = _reverse_mat
		rl.mesh = bm
		rl.position = Vector3(sx * (d["width"] * 0.5 - 0.62), d["floor"] + 0.52, d["length"] * 0.5 + 0.02)
		body.add_child(rl)
	contact_monitor = true
	max_contacts_reported = 6
	body_shape_entered.connect(_on_body_shape_entered)
	_smoke = _make_smoke(Vector3(0, d["height"] * 0.6, -d["length"] * 0.3))
	add_child(_smoke)
	driver_seat = Vector3(-0.38, d["floor"], -0.2)

	driver = Humanoid.new()
	driver.name = "Driver"
	driver.look_seed = driver_look_seed
	driver.build()
	driver.pose_seated()
	# Feet a little under the floor pan so the head clears the roof.
	driver.position = driver_seat + Vector3(0, -0.14, 0.35)
	driver.visible = false
	add_child(driver)

	for sx in [-1.0, 1.0]:
		var l := SpotLight3D.new()
		l.position = Vector3(sx * (d["width"] * 0.5 - 0.3), d["floor"] + 0.45, -d["length"] * 0.5 + 0.05)
		l.rotation_degrees = Vector3(-8.0, 0.0, 0.0)  # points along -Z, dipped
		l.spot_range = 45.0
		l.spot_angle = 32.0
		l.light_energy = 6.0
		l.light_color = Color(1.0, 0.97, 0.9)
		l.shadow_enabled = false
		l.visible = false
		add_child(l)
		_headlights.append(l)

	var wheel_mesh := CarMesh.build_wheel(style)
	var positions := CarMesh.wheel_positions(style)
	for i in positions.size():
		_wheel(positions[i], i < 2, wheel_mesh)
	for w in get_children():
		if w is VehicleWheel3D and not w.use_as_steering:
			_rear_wheels.append(w)
			var sm := _make_tyre_smoke()
			sm.position = w.position + Vector3(0, -CarMesh.wheel_radius(style) + 0.1, 0.2)
			add_child(sm)
			_smoke_rear.append(sm)


func _wheel(pos: Vector3, front: bool, mesh: ArrayMesh) -> void:
	var w := VehicleWheel3D.new()
	w.position = pos + Vector3(0, 0.12, 0)
	w.use_as_steering = front
	w.use_as_traction = not front
	w.wheel_radius = CarMesh.wheel_radius(style)
	w.wheel_rest_length = 0.12
	w.suspension_travel = 0.2
	w.suspension_stiffness = 40.0
	w.suspension_max_force = 12000.0
	w.damping_compression = 2.0
	w.damping_relaxation = 2.5
	w.wheel_friction_slip = 2.8 if front else 2.5
	w.wheel_roll_influence = 0.15
	add_child(w)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	w.add_child(mi)


## Signed speed along the car's forward axis, m/s.
func forward_speed() -> float:
	return linear_velocity.dot(-global_basis.z)


func _physics_process(delta: float) -> void:
	# Two frames of velocity history: a collision shows up as the change
	# between the frame before it and now.
	if not _pending_hits.is_empty():
		var dv := (_vel_prev2 - linear_velocity).length()
		var hits := _pending_hits
		_pending_hits = []
		_resolve_hits(hits, dv)
	_vel_prev2 = _vel_prev
	_vel_prev = linear_velocity
	var throttle := 0.0
	var steer_input := 0.0
	var handbrake := false
	if driving:
		throttle = Input.get_axis("move_back", "move_forward")
		steer_input = Input.get_axis("move_right", "move_left")
		handbrake = Input.is_action_pressed("jump")

	var v := forward_speed()
	var force := 0.0
	var brake_force := 0.0
	if throttle > 0.0:
		if v < -0.5:
			brake_force = max_brake * throttle
		elif v * 3.6 < top_speed_kmh:
			force = max_engine_force * throttle
	elif throttle < 0.0:
		if v > 0.5:
			brake_force = max_brake * -throttle
		elif v * 3.6 > -25.0:
			force = max_engine_force * 0.5 * throttle
	elif not driving:
		brake_force = max_brake * 0.5
	if handbrake:
		brake_force = max_brake * 2.0
	# Handbrake lets the rear step out.
	for w in _rear_wheels:
		w.wheel_friction_slip = 2.5 * grip * (0.55 if handbrake and absf(v) > 3.0 else 1.0)
	var was_braking := braking
	var was_reversing := reversing
	braking = brake_force > 0.0 and driving and (throttle != 0.0 or handbrake)
	reversing = driving and v < -0.5
	if braking != was_braking or reversing != was_reversing:
		_update_lights()
	_skid(delta, v, handbrake)

	# Steering eases off at speed so highway lane changes aren't twitchy.
	var speed_factor := clampf(1.0 - absf(v) / 50.0, 0.35, 1.0)
	steering = move_toward(steering, steer_input * max_steer * speed_factor, steer_speed * delta)
	# Damage saps the engine; a wreck has none.
	force *= 1.0 - 0.5 * damage
	if wrecked:
		force = 0.0
	# VehicleBody3D drives along its local +Z; this car's nose is -Z.
	engine_force = -force
	brake = brake_force


## Slipping tyres leave marks and smoke.
func _skid(delta: float, v: float, handbrake: bool) -> void:
	var slip := 0.0
	for w in _rear_wheels:
		if w.is_in_contact():
			slip = maxf(slip, 1.0 - w.get_skidinfo())
	var lateral: float = absf(linear_velocity.dot(global_basis.x))
	var hard := (handbrake and absf(v) > 3.0) or lateral > 4.0 or slip > 0.55
	skidding = hard and absf(v) > 2.0
	for sm in _smoke_rear:
		sm.emitting = skidding
	if not skidding or skid_marks == null:
		return
	_skid_acc += absf(v) * delta
	if _skid_acc < 0.45:
		return
	_skid_acc = 0.0
	var dir := linear_velocity
	for w in _rear_wheels:
		if w.is_in_contact():
			var contact: Vector3 = w.global_position - Vector3(0, w.wheel_radius, 0)
			skid_marks.add(contact, dir, clampf(maxf(slip, lateral / 8.0), 0.3, 1.0))


func _make_tyre_smoke() -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.amount = 24
	p.lifetime = 1.1
	p.emitting = false
	p.local_coords = false
	var m := ParticleProcessMaterial.new()
	m.direction = Vector3(0, 1, 1)
	m.spread = 35.0
	m.initial_velocity_min = 1.0
	m.initial_velocity_max = 2.5
	m.gravity = Vector3(0, 0.8, 0)
	m.scale_min = 0.3
	m.scale_max = 0.7
	m.color = Color(0.8, 0.8, 0.8, 0.45)
	p.process_material = m
	var mesh := SphereMesh.new()
	mesh.radius = 0.25
	mesh.height = 0.5
	mesh.radial_segments = 6
	mesh.rings = 3
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mesh.material = mat
	p.draw_pass_1 = mesh
	return p


func _on_body_shape_entered(_rid: RID, body: Node, body_shape_index: int, _local: int) -> void:
	_pending_hits.append([body, body_shape_index])


func _resolve_hits(hits: Array, dv: float) -> void:
	var severity := clampf((dv - 2.0) / 20.0, 0.0, 1.0)
	var approach := _vel_prev2
	for h in hits:
		var body: Node = h[0]
		if body == null or not is_instance_valid(body):
			continue
		# Knockable prop: the shape carries its prop record.
		if body is StaticBody3D and body.has_meta("props") and body is CollisionObject3D:
			var owner_id: int = body.shape_find_owner(h[1])
			var cs: Object = body.shape_owner_get_owner(owner_id)
			if cs is CollisionShape3D and cs.has_meta("prop"):
				hit_prop.emit(cs, approach * mass)
		elif body.has_meta("walker"):
			hit_pedestrian.emit(body, approach)
		elif body is AnimatableBody3D and body.get_parent() != null and body.get_parent().name == "Traffic":
			hit_vehicle.emit(body, approach, body.has_meta("police"))
	if severity <= 0.02:
		return
	take_damage(severity, approach)


## Record a crash: dent the bodywork where we were heading, add damage.
func take_damage(severity: float, approach: Vector3) -> void:
	var d := CarMesh.dims(style)
	var local_dir := (global_basis.inverse() * approach)
	local_dir.y = 0.0
	if local_dir.length_squared() < 1e-3:
		local_dir = Vector3.FORWARD
	local_dir = local_dir.normalized()
	# Point on the box boundary in that direction, at bumper height.
	var sx: float = (d["width"] * 0.5) / maxf(absf(local_dir.x), 1e-3)
	var sz: float = (d["length"] * 0.5) / maxf(absf(local_dir.z), 1e-3)
	var point := local_dir * minf(sx, sz) + Vector3(0, d["floor"] + 0.45, d["box_center"].z)
	CarMesh.dent(_body_mesh.mesh, point, 0.9 + severity * 0.8, 0.05 + 0.22 * severity)
	damage = minf(1.0, damage + severity)
	if damage >= 1.0:
		wrecked = true
	_update_smoke()
	crashed.emit(severity, global_transform * point)


func _update_smoke() -> void:
	if _smoke == null:
		return
	_smoke.emitting = damage > 0.45
	_smoke.amount_ratio = clampf((damage - 0.45) / 0.55, 0.1, 1.0)
	var m: ParticleProcessMaterial = _smoke.process_material
	m.color = Color(0.25, 0.25, 0.25, 0.6).lerp(Color(0.08, 0.08, 0.08, 0.85), damage)


func _make_smoke(at: Vector3) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.name = "Smoke"
	p.position = at
	p.amount = 40
	p.lifetime = 2.2
	p.emitting = false
	p.local_coords = false
	var m := ParticleProcessMaterial.new()
	m.direction = Vector3.UP
	m.spread = 20.0
	m.initial_velocity_min = 1.0
	m.initial_velocity_max = 2.2
	m.gravity = Vector3(0, 0.6, 0)
	m.scale_min = 0.25
	m.scale_max = 0.6
	m.color = Color(0.25, 0.25, 0.25, 0.6)
	p.process_material = m
	var mesh := SphereMesh.new()
	mesh.radius = 0.3
	mesh.height = 0.6
	mesh.radial_segments = 8
	mesh.rings = 4
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1, 1, 1, 0.4)
	mesh.material = mat
	p.draw_pass_1 = mesh
	return p


## Seat a passenger (humanoid look seed) or clear the seat with -1.
func set_passenger(look_seed: int) -> void:
	if passenger != null:
		passenger.queue_free()
		passenger = null
	if look_seed < 0:
		return
	passenger = Humanoid.new()
	passenger.name = "Passenger"
	passenger.look_seed = look_seed
	passenger.build()
	passenger.pose_seated()
	passenger.position = Vector3(-driver_seat.x, driver_seat.y, driver_seat.z) + Vector3(0, -0.14, 0.35)
	add_child(passenger)


## Fresh bodywork and a working engine (R).
func repair() -> void:
	damage = 0.0
	wrecked = false
	_body_mesh.mesh = CarMesh.build_body(style, body_color)
	_update_smoke()



func reset_upright(at: Vector3) -> void:
	var yaw := global_rotation.y
	global_transform = Transform3D(Basis(Vector3.UP, yaw), at + Vector3.UP * 1.0)
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	repair()
