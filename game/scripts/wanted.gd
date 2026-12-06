extends Node
## Wanted level: crimes seen by the police raise stars, cruisers chase,
## losing them for a while lowers the stars, and stopping next to one
## gets you busted.

signal stars_changed(stars: int)
signal busted

const MAX_STARS := 3
const WITNESS_RANGE := 70.0   # a cruiser this close sees a crime
const LOSE_RANGE := 110.0     # no cruiser within this -> you're getting away
const LOSE_TIME := 18.0       # seconds out of sight per star lost
const BUST_RANGE := 7.0
const BUST_TIME := 2.5

var stars := 0
var traffic: Node = null
var _lose_timer := 0.0
var _bust_timer := 0.0
var _backup_for := 0  # stars level the current backup was called for
var _red_cooldown := 0.0
var _patrols := 0
var log: Array[String] = []  # recent crimes, for the HUD and tests


func setup(traffic_node: Node, patrols: int) -> void:
	traffic = traffic_node
	_patrols = patrols
	if traffic != null:
		traffic.spawn_police(patrols)


## A crime at `pos`. Serious ones (hitting people, hitting a cruiser) count
## even unseen; the rest need a cruiser within WITNESS_RANGE.
func report(crime: String, pos: Vector3, serious: bool = false) -> void:
	if not serious and nearest_police(pos) > WITNESS_RANGE:
		return
	if crime == "red_light":
		if _red_cooldown > 0.0:
			return
		_red_cooldown = 6.0
	log.append(crime)
	if log.size() > 8:
		log.pop_front()
	var before := stars
	stars = mini(MAX_STARS, stars + 1)
	_lose_timer = 0.0
	if stars != before:
		stars_changed.emit(stars)
		_call_backup(pos)


func nearest_police(pos: Vector3) -> float:
	if traffic == null:
		return INF
	var best := INF
	for c in traffic.police_cars():
		best = minf(best, (c["node"] as Node3D).global_position.distance_to(pos))
	return best


func _call_backup(pos: Vector3) -> void:
	if traffic == null or stars <= _backup_for:
		return
	_backup_for = stars
	traffic.spawn_police(stars * 2 - 1, pos, 90.0, 220.0)


## Per-frame: `pos` is the player (car or on foot), `speed` their speed.
func tick(delta: float, pos: Vector3, speed: float, in_car: bool) -> void:
	_red_cooldown = maxf(0.0, _red_cooldown - delta)
	if traffic == null:
		return
	if stars == 0:
		traffic.chase_pos = null
		return
	traffic.chase_pos = pos
	var d := nearest_police(pos)
	# Getting away.
	if d > LOSE_RANGE:
		_lose_timer += delta
		if _lose_timer >= LOSE_TIME:
			_lose_timer = 0.0
			stars -= 1
			stars_changed.emit(stars)
			if stars == 0:
				_clear()
	else:
		_lose_timer = maxf(0.0, _lose_timer - delta * 0.5)
	# Caught: standing (or crawling) next to a cruiser.
	if d < BUST_RANGE and speed < (1.5 if in_car else 2.5):
		_bust_timer += delta
		if _bust_timer >= BUST_TIME:
			_bust_timer = 0.0
			_clear()
			busted.emit()
	else:
		_bust_timer = maxf(0.0, _bust_timer - delta)


func _clear() -> void:
	stars = 0
	_lose_timer = 0.0
	_backup_for = 0
	if traffic != null:
		traffic.chase_pos = null
		traffic.dismiss_police(_patrols)
	stars_changed.emit(0)
