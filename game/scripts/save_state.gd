extends RefCounted
## Per-map progress on disk: best race times, deliveries made, collectibles
## found. One small JSON file per map under user://.


static func path_for(map_name: String) -> String:
	return "user://save_%s.json" % map_name.validate_filename()


static func load_for(map_name: String) -> Dictionary:
	var p := path_for(map_name)
	if not FileAccess.file_exists(p):
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(p))
	return parsed if parsed is Dictionary else {}


static func save_for(map_name: String, data: Dictionary) -> void:
	var f := FileAccess.open(path_for(map_name), FileAccess.WRITE)
	if f == null:
		push_warning("Could not write save %s" % path_for(map_name))
		return
	f.store_string(JSON.stringify(data, "  "))
	f.close()
