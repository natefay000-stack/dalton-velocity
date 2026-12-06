extends Node3D
## Weather: clear, overcast, rain or snow (snow in the winter months).
## Changes on its own every few in-game hours, or from the pause menu.
## Clouds dim the sun and grey the sky through daylight.cloud; rain wets
## the road materials and cuts tyre grip; precipitation is a particle
## field that follows the camera.

signal changed(mode: String)

const MODES := ["clear", "overcast", "rain", "snow"]

var mode := "clear"
var auto := true
var cloud := 0.0        # 0..1 current
var wet := 0.0          # 0..1 current (rain)
var intensity := 0.0    # 0..1 precipitation now
var _target_cloud := 0.0
var _target_wet := 0.0
var _target_intensity := 0.0
var _rng := RandomNumberGenerator.new()
var _next_change := 0.0  # game hours until the next automatic change
var _daylight: Node
var _follow: Node3D
var _rain: GPUParticles3D
var _snow: GPUParticles3D
var _wet_materials: Array = []  # [material, dry roughness, dry metallic]
var winter := false
var thunder_timer := 0.0
var thunder_requests := 0  # audio reads and clears


func setup(daylight: Node, follow: Node3D, seed: int = 1) -> void:
	_daylight = daylight
	_follow = follow
	_rng.seed = seed
	var month: int = Time.get_date_dict_from_system()["month"]
	winter = month == 12 or month <= 2
	_rain = _make_particles(false)
	_snow = _make_particles(true)
	add_child(_rain)
	add_child(_snow)
	_schedule()


## Road-like materials that go shiny in the rain.
func add_wet_material(m: StandardMaterial3D) -> void:
	_wet_materials.append([m, m.roughness, m.metallic])


func set_mode(m: String, manual: bool = true) -> void:
	if not (m in MODES):
		return
	mode = m
	if manual:
		auto = false
	match m:
		"clear":
			_target_cloud = 0.0
			_target_wet = 0.0
			_target_intensity = 0.0
		"overcast":
			_target_cloud = 0.7
			_target_wet = 0.0
			_target_intensity = 0.0
		"rain":
			_target_cloud = 0.9
			_target_wet = 1.0
			_target_intensity = 1.0
		"snow":
			_target_cloud = 0.85
			_target_wet = 0.4
			_target_intensity = 1.0
	changed.emit(mode)


func set_auto() -> void:
	auto = true
	_schedule()
	_pick()


func _schedule() -> void:
	_next_change = _rng.randf_range(2.5, 6.0)


func _pick() -> void:
	var r := _rng.randf()
	var m := "clear"
	if r < 0.5:
		m = "clear"
	elif r < 0.75:
		m = "overcast"
	elif winter:
		m = "snow" if r < 0.95 else "rain"
	else:
		m = "rain"
	set_mode(m, false)


func _process(delta: float) -> void:
	if _daylight != null and auto:
		_next_change -= delta * _daylight.speed
		if _next_change <= 0.0:
			_schedule()
			_pick()
	var k := clampf(delta / 25.0, 0.0, 1.0)  # ~25 s transitions
	cloud = lerpf(cloud, _target_cloud, k)
	wet = lerpf(wet, _target_wet, k * 0.6)
	intensity = lerpf(intensity, _target_intensity, k)
	if _daylight != null:
		_daylight.cloud = cloud
	for entry in _wet_materials:
		var m: StandardMaterial3D = entry[0]
		m.roughness = lerpf(entry[1], 0.25, wet)
		m.metallic = lerpf(entry[2], 0.45, wet)
	_rain.emitting = mode == "rain" and intensity > 0.05
	_snow.emitting = mode == "snow" and intensity > 0.05
	_rain.amount_ratio = clampf(intensity, 0.05, 1.0)
	_snow.amount_ratio = clampf(intensity, 0.05, 1.0)
	if _follow != null:
		global_position = _follow.global_position + Vector3(0, 12.0, 0)
	if mode == "rain" and intensity > 0.5:
		thunder_timer -= delta
		if thunder_timer <= 0.0:
			thunder_timer = _rng.randf_range(20.0, 60.0)
			thunder_requests += 1


## Tyre grip factor for the player's car (1 = dry).
func grip() -> float:
	return 1.0 - 0.35 * wet - (0.25 * intensity if mode == "snow" else 0.0)


func _make_particles(snow: bool) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.name = "Snow" if snow else "Rain"
	p.amount = 900 if snow else 2200
	p.lifetime = 6.0 if snow else 1.6
	p.emitting = false
	p.local_coords = false
	p.visibility_aabb = AABB(Vector3(-40, -30, -40), Vector3(80, 60, 80))
	var m := ParticleProcessMaterial.new()
	m.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	m.emission_box_extents = Vector3(30, 2, 30)
	m.direction = Vector3.DOWN
	m.spread = 4.0 if snow else 1.0
	m.initial_velocity_min = 1.0 if snow else 11.0
	m.initial_velocity_max = 1.8 if snow else 14.0
	m.gravity = Vector3(0, -0.4, 0) if snow else Vector3(0, -4.0, 0)
	if snow:
		m.turbulence_enabled = true
		m.turbulence_noise_strength = 1.2
		m.turbulence_noise_scale = 6.0
	m.color = Color(1, 1, 1, 0.9) if snow else Color(0.75, 0.8, 0.9, 0.55)
	p.process_material = m
	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.09, 0.09, 0.09) if snow else Vector3(0.02, 0.45, 0.02)
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1, 1, 1, 0.8)
	mesh.material = mat
	p.draw_pass_1 = mesh
	return p
