extends CanvasLayer
## In-game overlay: control hints that fade once you know them, a street
## name banner when you turn onto a new street, a speedometer while
## driving, the clock, a "Press E" prompt and the GPS distance.

var hints: Label
var prompt: Label
var banner: Label
var speedo: Label
var speedo_unit: Label
var clock: Label
var gps: Label
var stars: Label
var busted: Label
var _busted_time := -1.0
var mission: Label
var collect: Label
var notice: Label
var _notice_time := -1.0
var damage_bar: ColorRect
var damage_fill: ColorRect

var _banner_time := 0.0
var _splash: Label
var _splash_dim: ColorRect
var _splash_time := -1.0
var _hints_time := 0.0
var _last_street := ""
var _last_hints := ""

const BANNER_HOLD := 3.5
const HINTS_HOLD := 9.0


func _ready() -> void:
	layer = 6
	hints = _label(Vector2(16, 12), 15, HORIZONTAL_ALIGNMENT_LEFT)
	hints.set_anchors_preset(Control.PRESET_TOP_LEFT)
	clock = _label(Vector2(0, 10), 18, HORIZONTAL_ALIGNMENT_CENTER)
	clock.set_anchors_preset(Control.PRESET_CENTER_TOP)
	clock.offset_left = -60
	clock.offset_right = 60
	clock.offset_top = 10
	prompt = _label(Vector2.ZERO, 22, HORIZONTAL_ALIGNMENT_CENTER)
	prompt.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	prompt.offset_left = -200
	prompt.offset_right = 200
	prompt.offset_top = -120
	banner = _label(Vector2.ZERO, 34, HORIZONTAL_ALIGNMENT_LEFT)
	banner.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	banner.offset_left = 24
	banner.offset_top = -78
	banner.offset_right = 600
	banner.modulate.a = 0.0
	speedo = _label(Vector2.ZERO, 44, HORIZONTAL_ALIGNMENT_RIGHT)
	speedo.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	speedo.offset_left = -220
	speedo.offset_right = -70
	speedo.offset_top = -96
	speedo.visible = false
	speedo_unit = _label(Vector2.ZERO, 14, HORIZONTAL_ALIGNMENT_LEFT)
	speedo_unit.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	speedo_unit.offset_left = -64
	speedo_unit.offset_right = -10
	speedo_unit.offset_top = -72
	speedo_unit.text = "km/h"
	speedo_unit.visible = false
	stars = _label(Vector2.ZERO, 26, HORIZONTAL_ALIGNMENT_CENTER)
	stars.set_anchors_preset(Control.PRESET_CENTER_TOP)
	stars.offset_left = -120
	stars.offset_right = 120
	stars.offset_top = 34
	stars.add_theme_color_override("font_color", Color(1.0, 0.85, 0.2))
	busted = _label(Vector2.ZERO, 72, HORIZONTAL_ALIGNMENT_CENTER)
	busted.set_anchors_preset(Control.PRESET_CENTER)
	busted.offset_left = -300
	busted.offset_right = 300
	busted.offset_top = -50
	busted.offset_bottom = 50
	busted.text = "BUSTED"
	busted.add_theme_color_override("font_color", Color(0.3, 0.5, 1.0))
	busted.visible = false
	mission = _label(Vector2.ZERO, 15, HORIZONTAL_ALIGNMENT_CENTER)
	mission.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	mission.offset_left = -300
	mission.offset_right = -16
	mission.offset_top = 294
	collect = _label(Vector2.ZERO, 14, HORIZONTAL_ALIGNMENT_RIGHT)
	collect.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	collect.offset_left = -246
	collect.offset_right = -16
	collect.offset_top = 316
	collect.add_theme_color_override("font_color", Color(1.0, 0.8, 0.3))
	notice = _label(Vector2.ZERO, 40, HORIZONTAL_ALIGNMENT_CENTER)
	notice.set_anchors_preset(Control.PRESET_CENTER)
	notice.offset_left = -400
	notice.offset_right = 400
	notice.offset_top = -120
	notice.offset_bottom = -60
	notice.add_theme_color_override("font_color", Color(1.0, 0.85, 0.3))
	notice.visible = false
	damage_bar = ColorRect.new()
	damage_bar.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	damage_bar.offset_left = -220
	damage_bar.offset_right = -16
	damage_bar.offset_top = -40
	damage_bar.offset_bottom = -32
	damage_bar.color = Color(0, 0, 0, 0.55)
	damage_bar.visible = false
	add_child(damage_bar)
	damage_fill = ColorRect.new()
	damage_fill.position = Vector2(1, 1)
	damage_fill.size = Vector2(0, 6)
	damage_fill.color = Color(0.3, 0.85, 0.3)
	damage_bar.add_child(damage_fill)
	gps = _label(Vector2.ZERO, 14, HORIZONTAL_ALIGNMENT_CENTER)
	gps.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	gps.offset_left = -246
	gps.offset_right = -16
	gps.offset_top = 272
	_splash_dim = ColorRect.new()
	_splash_dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	_splash_dim.color = Color(0, 0, 0, 1)
	_splash_dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_splash_dim.visible = false
	add_child(_splash_dim)
	_splash = _label(Vector2.ZERO, 64, HORIZONTAL_ALIGNMENT_CENTER)
	_splash.set_anchors_preset(Control.PRESET_CENTER)
	_splash.offset_left = -500
	_splash.offset_right = 500
	_splash.offset_top = -60
	_splash.offset_bottom = 60
	_splash.visible = false
	var credit := _label(Vector2.ZERO, 12, HORIZONTAL_ALIGNMENT_RIGHT)
	credit.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	credit.offset_left = -360
	credit.offset_right = -8
	credit.offset_top = -24
	credit.text = "Map data © OpenStreetMap contributors (ODbL)"
	credit.modulate.a = 0.7


func _label(pos: Vector2, size: int, align: int) -> Label:
	var l := Label.new()
	l.position = pos
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.9))
	l.add_theme_constant_override("shadow_offset_x", 2)
	l.add_theme_constant_override("shadow_offset_y", 2)
	l.horizontal_alignment = align
	add_child(l)
	return l


## A line of gold text in the middle for a few seconds (job done, pickup).
func show_notice(text: String) -> void:
	notice.text = text
	notice.visible = true
	notice.modulate.a = 1.0
	_notice_time = 0.0


## Big blue BUSTED for a few seconds.
func show_busted() -> void:
	busted.visible = true
	busted.modulate.a = 1.0
	_busted_time = 0.0


## Title card on load: black, the place name, then both fade away.
func splash(title: String) -> void:
	_splash.text = title
	_splash.visible = true
	_splash_dim.visible = true
	_splash_time = 0.0


## Called every frame by main with the current state.
func update(delta: float, state: Dictionary) -> void:
	if _splash_time >= 0.0:
		_splash_time += delta
		_splash_dim.color.a = clampf(1.0 - (_splash_time - 1.2) / 1.5, 0.0, 1.0)
		_splash.modulate.a = minf(clampf(_splash_time / 0.6, 0.0, 1.0), clampf(1.0 - (_splash_time - 3.0) / 1.2, 0.0, 1.0))
		if _splash_time > 4.5:
			_splash_time = -1.0
			_splash.visible = false
			_splash_dim.visible = false
	# Hints: shown on any change of mode, then fade out.
	var h: String = state.get("hints", "")
	if h != _last_hints:
		_last_hints = h
		_hints_time = 0.0
		hints.text = h
	_hints_time += delta
	hints.modulate.a = clampf(1.0 - (_hints_time - HINTS_HOLD) / 1.5, 0.0, 1.0)

	prompt.text = state.get("prompt", "")
	clock.text = state.get("clock", "")

	var street: String = state.get("street", "")
	if street != _last_street:
		_last_street = street
		if street != "":
			banner.text = street
			_banner_time = 0.0
	_banner_time += delta
	var fade_in := clampf(_banner_time / 0.35, 0.0, 1.0)
	var fade_out := clampf(1.0 - (_banner_time - BANNER_HOLD) / 1.0, 0.0, 1.0)
	banner.modulate.a = minf(fade_in, fade_out)

	var driving: bool = state.get("driving", false)
	speedo.visible = driving
	speedo_unit.visible = driving
	if driving:
		speedo.text = "%d" % roundi(absf(state.get("speed_ms", 0.0)) * 3.6)

	mission.text = state.get("mission", "")
	collect.text = state.get("collect", "")
	if _notice_time >= 0.0:
		_notice_time += delta
		notice.modulate.a = clampf(1.0 - (_notice_time - 3.0) / 1.0, 0.0, 1.0)
		if _notice_time > 4.0:
			_notice_time = -1.0
			notice.visible = false
	var n: int = state.get("stars", 0)
	stars.text = "" if n == 0 else "★".repeat(n) + "☆".repeat(3 - n)
	if _busted_time >= 0.0:
		_busted_time += delta
		busted.modulate.a = clampf(1.0 - (_busted_time - 2.5) / 1.0, 0.0, 1.0)
		if _busted_time > 3.5:
			_busted_time = -1.0
			busted.visible = false
	var dmg: float = state.get("damage", 0.0)
	damage_bar.visible = driving
	if driving:
		damage_fill.size.x = 202.0 * (1.0 - dmg)
		damage_fill.color = Color(0.3, 0.85, 0.3).lerp(Color(0.9, 0.15, 0.1), dmg)
	var dist: float = state.get("gps_m", -1.0)
	if dist < 0.0:
		gps.text = ""
	elif dist >= 1000.0:
		gps.text = "⟶ %.1f km" % (dist / 1000.0)
	else:
		gps.text = "⟶ %d m" % roundi(dist)
