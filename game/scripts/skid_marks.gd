extends MultiMeshInstance3D
## Tyre marks: a ring buffer of dark quads laid flat on the road wherever a
## wheel slips. Oldest marks are overwritten.

const CAPACITY := 800
const MARK_LEN := 0.5
const MARK_W := 0.22

var _next := 0
var _count := 0


func _ready() -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	var quad := QuadMesh.new()
	quad.size = Vector2(MARK_W, MARK_LEN)
	quad.orientation = PlaneMesh.FACE_Y
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.albedo_color = Color(1, 1, 1, 1)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.render_priority = 2
	quad.material = mat
	mm.mesh = quad
	mm.instance_count = CAPACITY
	for i in CAPACITY:
		mm.set_instance_transform(i, Transform3D(Basis.IDENTITY.scaled(Vector3.ZERO), Vector3(0, -1000, 0)))
	multimesh = mm
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


## A mark at `point` (road surface), heading along `dir`, `strength` 0..1.
func add(point: Vector3, dir: Vector3, strength: float) -> void:
	var d := Vector3(dir.x, 0.0, dir.z)
	if d.length_squared() < 1e-4:
		return
	d = d.normalized()
	var basis := Basis.looking_at(d, Vector3.UP)
	multimesh.set_instance_transform(_next, Transform3D(basis, point + Vector3(0, 0.02, 0)))
	multimesh.set_instance_color(_next, Color(0.05, 0.05, 0.05, clampf(0.25 + 0.5 * strength, 0.0, 0.75)))
	_next = (_next + 1) % CAPACITY
	_count = mini(_count + 1, CAPACITY)


func count() -> int:
	return _count
