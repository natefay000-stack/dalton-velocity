extends Node3D
## Hidden pickups around the map: spinning glowing cubes in yards and on
## the open ground. Walk or drive within reach to collect; found ones are
## remembered in the map's save.

const SaveState := preload("res://scripts/save_state.gd")
const Occupancy := preload("res://scripts/occupancy.gd")

signal collected(index: int, found: int, total: int)

const COUNT := 20
const REACH := 3.0

var positions: Array[Vector3] = []
var found: Dictionary = {}  # index -> true
var _nodes: Array[MeshInstance3D] = []
var _map_name := ""
var _t := 0.0


func setup(occupancy: Occupancy, ground: Callable, map_name: String, seed: int = 1) -> void:
	_map_name = map_name
	var save := SaveState.load_for(map_name)
	for i in save.get("collectibles", []):
		found[int(i)] = true
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var bounds := occupancy.rect.grow(-40.0)
	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.6, 0.6, 0.6)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(1.0, 0.75, 0.1)
	mat.emission_enabled = true
	mat.emission = Color(1.0, 0.7, 0.1)
	mat.emission_energy_multiplier = 1.5
	mesh.material = mat
	var tries := 0
	while positions.size() < COUNT and tries < COUNT * 300:
		tries += 1
		var p := Vector2(rng.randf_range(bounds.position.x, bounds.end.x), rng.randf_range(bounds.position.y, bounds.end.y))
		if not occupancy.is_free(p.x, p.y, 1.5, Occupancy.BUILDING | Occupancy.ROAD | Occupancy.WATER | Occupancy.PROP):
			continue
		# Near something (a yard or a street), not lost in the hills.
		if occupancy.is_free(p.x, p.y, 25.0, Occupancy.BUILDING | Occupancy.ROAD):
			continue
		var spread := true
		for q in positions:
			if Vector2(q.x, q.z).distance_to(p) < 80.0:
				spread = false
				break
		if not spread:
			continue
		var pos := Vector3(p.x, ground.call(p.x, p.y) + 0.8, p.y)
		positions.append(pos)
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.position = pos
		mi.visible = not found.has(positions.size() - 1)
		add_child(mi)
		_nodes.append(mi)


func total() -> int:
	return positions.size()


func found_count() -> int:
	return found.size()


## Call each frame with the player's (or car's) position.
func check(p: Vector3, delta: float) -> void:
	_t += delta
	for i in positions.size():
		if found.has(i):
			continue
		var n := _nodes[i]
		n.rotation.y = _t * 1.5
		n.position.y = positions[i].y + sin(_t * 2.0 + i) * 0.15
		if positions[i].distance_to(p) < REACH:
			found[i] = true
			n.visible = false
			var save := SaveState.load_for(_map_name)
			var arr: Array = save.get("collectibles", [])
			arr.append(i)
			save["collectibles"] = arr
			SaveState.save_for(_map_name, save)
			collected.emit(i, found.size(), positions.size())
