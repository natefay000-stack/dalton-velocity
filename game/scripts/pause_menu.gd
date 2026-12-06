extends CanvasLayer
## Esc pauses the game with a simple menu: resume, controls, time of day,
## quit. Runs while the tree is paused.

signal resumed
signal time_chosen(hour: float)
signal map_chosen(path: String)
signal draw_distance_chosen(factor: float)
signal shadows_toggled(on: bool)
signal mission_chosen(kind: String)
signal weather_chosen(mode: String)
signal quit_requested

var open := false
var _root: Control
var _controls: Label
var _maps_row: HBoxContainer


func _ready() -> void:
	layer = 20
	process_mode = Node.PROCESS_MODE_ALWAYS
	_root = Control.new()
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.visible = false
	add_child(_root)
	var dim := ColorRect.new()
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0, 0, 0, 0.55)
	_root.add_child(dim)
	var panel := PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_CENTER)
	panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	_root.add_child(panel)
	var margin := MarginContainer.new()
	for side in ["margin_left", "margin_right", "margin_top", "margin_bottom"]:
		margin.add_theme_constant_override(side, 18)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 12)
	margin.add_child(box)
	var title := Label.new()
	title.text = "PAUSED"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 30)
	box.add_child(title)
	_button(box, "Resume", func() -> void: close())
	var times := HBoxContainer.new()
	times.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(times)
	for t in [["Dawn", 6.5], ["Noon", 12.0], ["Dusk", 19.5], ["Night", 23.0]]:
		var b := Button.new()
		b.text = t[0]
		b.pressed.connect(func() -> void: time_chosen.emit(t[1]))
		times.add_child(b)
	var gfx := HBoxContainer.new()
	gfx.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(gfx)
	var gl := Label.new()
	gl.text = "Draw distance "
	gfx.add_child(gl)
	for t in [["Near", 0.6], ["Normal", 1.0], ["Far", 1.8]]:
		var b := Button.new()
		b.text = t[0]
		b.pressed.connect(func() -> void: draw_distance_chosen.emit(t[1]))
		gfx.add_child(b)
	var sh := CheckButton.new()
	sh.text = "Shadows"
	sh.button_pressed = true
	sh.toggled.connect(func(on: bool) -> void: shadows_toggled.emit(on))
	gfx.add_child(sh)
	var wx := HBoxContainer.new()
	wx.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(wx)
	var wl := Label.new()
	wl.text = "Weather "
	wx.add_child(wl)
	for t in [["Clear", "clear"], ["Overcast", "overcast"], ["Rain", "rain"], ["Snow", "snow"], ["Auto", "auto"]]:
		var b := Button.new()
		b.text = t[0]
		b.pressed.connect(func() -> void: weather_chosen.emit(t[1]))
		wx.add_child(b)
	var jobs_label := Label.new()
	jobs_label.text = "Jobs"
	jobs_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(jobs_label)
	var jobs := HBoxContainer.new()
	jobs.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(jobs)
	for t in [["Delivery", "delivery"], ["Checkpoint race", "race"], ["Taxi", "taxi"], ["Cancel job", ""]]:
		var b := Button.new()
		b.text = t[0]
		b.pressed.connect(func() -> void:
			mission_chosen.emit(t[1])
			close())
		jobs.add_child(b)
	var maps_label := Label.new()
	maps_label.text = "Travel"
	maps_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(maps_label)
	_maps_row = HBoxContainer.new()
	_maps_row.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(_maps_row)
	_controls = Label.new()
	_controls.add_theme_font_size_override("font_size", 13)
	_controls.text = "\n".join([
		"On foot:  WASD / left stick move,  Shift sprint,  Ctrl walk,  Space / A jump",
		"Car:  W/S / triggers throttle & brake,  A/D / left stick steer,",
		"      Space / A handbrake,  H / Y horn,  R reset",
		"E / X  get in or out of the car         M / Back  map (click sets a waypoint)",
		"Mouse / right stick  look                 [ ]  time of day",
		"Esc / Start  this menu",
	])
	box.add_child(_controls)
	_button(box, "Quit", func() -> void: quit_requested.emit())


func _button(parent: Node, text: String, on_press: Callable) -> void:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(200, 36)
	b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	b.pressed.connect(on_press)
	parent.add_child(b)


## Buttons for every map; the current one is disabled.
func set_maps(maps: Array, current: String) -> void:
	for c in _maps_row.get_children():
		c.queue_free()
	for m in maps:
		var b := Button.new()
		b.text = String(m[0]).replace("_", " ").capitalize()
		b.disabled = m[1] == current
		var path: String = m[1]
		b.pressed.connect(func() -> void: map_chosen.emit(path))
		_maps_row.add_child(b)


func toggle() -> void:
	if open:
		close()
	else:
		show_menu()


func show_menu() -> void:
	open = true
	_root.visible = true
	get_tree().paused = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func close() -> void:
	open = false
	_root.visible = false
	get_tree().paused = false
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	resumed.emit()
