class_name BotSight
extends RefCounted
## What there is to see in the arena, for the bots (BotBrain): which tiles
## will burn, and when, and what else to stay away from. All the bots of a
## round share one: it looks again only every REFRESH seconds.
##
## Only things a player can see on the screen are in it.

const REFRESH := 0.08
## Never over: a tile that's gone, a bomb that may go off any time.
const FOREVER := 1e6

## The bombs, as last seen: [{ "cell" (where it'll go off), "left" (seconds,
## chains counted), "own_left" (its own fuse), "age", "owner", "cells" (its
## fire) }].
var bombs: Array[Dictionary] = []
## Fire there already, or coming down from the sky: cell -> [Vector2(from,
## to), ...] in seconds from now.
var fires: Dictionary = {}
## What kills by touch: [[where (px), how near is too near (tiles), the
## player it is or null], ...].
var threats: Array = []

## Crates some fire will have broken: cell -> when (seconds from now) - a
## bomb that goes off later reaches past them.
var _broken: Dictionary = {}
var _arena: Arena
var _sudden_death: Callable
var _seen_at := -1.0
var _turn_at := -1.0
## Tiles looked up since the last look (is_open): cell -> bool.
var _open: Dictionary = {}


## `sudden_death`: returns the round's SuddenDeath, or null.
func _init(arena: Arena, sudden_death := Callable()) -> void:
	_arena = arena
	_sudden_death = sudden_death


func sudden_death() -> SuddenDeath:
	return _sudden_death.call() if _sudden_death.is_valid() else null


## Looks again if it's been long enough. `now`: the asking bot's clock.
func look(now: float) -> void:
	if _seen_at >= 0.0 and absf(now - _seen_at) < REFRESH:
		return
	_seen_at = now
	_open.clear()
	fires = {}
	_broken = {}
	_see_fire()
	_see_bombs()
	_see_threats()


## One bot thinks at a time (a tick): true if nobody has yet, `now`.
func take_turn(now: float) -> bool:
	if _turn_at == now:
		return false
	_turn_at = now
	return true


## Nothing solid on `cell`, no hole, and nothing that'd take a player
## elsewhere.
func is_open(cell: Vector2i) -> bool:
	if not _open.has(cell):
		_open[cell] = _arena.is_tile_walkable(cell) and not _arena.is_hole(cell) and not _arena.has_bomb_at(cell) \
			and not is_ride(cell)
	return _open[cell]


## Stepping there takes a player somewhere else.
func is_ride(cell: Vector2i) -> bool:
	return _arena.is_warp(cell) or ((_arena.has_teleporter(cell) or _arena.is_player_launcher(cell))
		and not _arena.wiring.is_switched_off(cell))


## Where a bomb thrown `tiles` far from `cell` comes down, or goes off on
## the way - flying through fire does that: [cell, seconds from now till
## that happens (INF: it gets there)]. `burning`: the fire to look out for.
func thrown_to(cell: Vector2i, direction: Vector2i, tiles: int, burning := fires) -> Array:
	var time := 0.0
	for i in tiles:
		var next := cell + direction
		if _arena.get_cell_type(next) == Arena.CellType.HARD_BLOCK or _arena.is_warp(next):
			break
		var there := time + GameSettings.bomb_fly_delay
		if _burns_between(burning, next, time - 0.1, there + 0.2):
			return [cell, time]
		cell = next
		time = there
	return [cell, INF]


static func _burns_between(burning: Dictionary, cell: Vector2i, from: float, to: float) -> bool:
	for fire: Vector2 in burning.get(cell, []):
		if fire.x <= to and fire.y >= from:
			return true
	return false


## Where stepping from `from` onto the teleporter or into the warp field on
## `ride` takes a player for sure (Arena.NO_EXIT: nowhere, or that's luck).
func exit_of(ride: Vector2i, from: Vector2i) -> Vector2i:
	var exit := _arena.sure_passage_exit(ride, from, ride - from)
	return Arena.NO_EXIT if exit == Arena.NO_EXIT or _arena.is_hole(exit) or _arena.is_player_launcher(exit) else exit


## When which tiles burn, as a bot with these eyes sees it: cell ->
## [Vector2(from, to), ...]. It doesn't see bombs of others younger than
## `reaction` seconds; without `chains` it doesn't see that a bomb goes off
## early in another's fire.
func fires_for(player: Player, reaction: float, chains: bool) -> Dictionary:
	var result := {}
	for cell: Vector2i in fires:
		result[cell] = fires[cell]
	for bomb in bombs:
		if bomb["age"] < reaction and not player.root().is_own_id(bomb["owner"]):
			continue
		add_fire(result, bomb["cells"], bomb["left"] if chains else bomb["own_left"], bomb["void"])
	return result


## `cells` burn `left` seconds from now (or are gone for good: `gone`).
static func add_fire(to: Dictionary, cells: Array, left: float, gone := false) -> void:
	var span := Vector2(left, FOREVER if gone else left + GameSettings.explosion_duration)
	for cell: Vector2i in cells:
		if to.has(cell):
			to[cell] = to[cell] + [span]  # (a new list: the old one may be another's)
		else:
			to[cell] = [span]


## The tiles a bomb at `center` would set on fire - gas it lights too (see
## Arena.blast_cells) - `left` seconds from now: crates broken by then don't
## stop it.
func blast(center: Vector2i, reach: int, pierce := false, super_bomb := false, left := 0.0) -> Array[Vector2i]:
	var cells: Array[Vector2i] = [center]
	for direction in Grid.DIRECTIONS:
		for i in range(1, reach + 1):
			var cell: Vector2i = center + direction * i
			var type := _arena.get_cell_type(cell)
			if type == Arena.CellType.HARD_BLOCK:
				if super_bomb and _arena.is_in_bounds(cell):
					cells.append(cell)
					if pierce:
						continue
				break
			cells.append(cell)
			if type == Arena.CellType.SOFT_BLOCK and not pierce and _broken.get(cell, INF) > left:
				break
	return _with_gas(cells)


## The square a void bomb at `center` takes.
static func void_square(center: Vector2i) -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	var size := GameSettings.item_void_bomb_size
	for x in range(center.x - size, center.x + size + 1):
		for y in range(center.y - size, center.y + size + 1):
			cells.append(Vector2i(x, y))
	return cells


# =============================================================================
# LOOKING
# =============================================================================

func _see_fire() -> void:
	for cell: Vector2i in _arena.burning_cells():
		add_fire(fires, [cell], 0.0)
		_note_broken([cell], 0.0)
	for cell: Vector2i in _arena.storm_targets():
		add_fire(fires, _with_gas([cell] as Array[Vector2i]), 0.2)
	for cell in _arena.gadgets.strikes_coming:
		var reach := ceili(GameSettings.item_orbital_radius) + GameSettings.item_orbital_range
		for x in range(cell.x - reach, cell.x + reach + 1):
			for y in range(cell.y - reach, cell.y + reach + 1):
				add_fire(fires, [Vector2i(x, y)], GameSettings.item_orbital_delay)
	for drop: Node in _arena.gadgets.get_children():
		if drop is SkyDrop:
			_see_drop(drop, GameSettings.item_orbital_range)
	var death := sudden_death()
	if not death:
		return
	for drop: Node in death.get_children():
		if drop is SkyDrop:
			_see_drop(drop, GameSettings.sky_bomb_range if drop.kind == SkyDrop.Kind.BOMB
				else GameSettings.sky_missile_range)
	var falling := death.next_void()
	if falling != Arena.NO_EXIT:
		add_fire(fires, [falling], 0.2, true)


func _see_drop(drop: SkyDrop, reach: int) -> void:
	if not drop.has_landed():
		var left := drop.time_left() + (GameSettings.sky_bomb_fuse if drop.kind == SkyDrop.Kind.BOMB else 0.0)
		add_fire(fires, blast(drop.cell, reach), left)


func _see_bombs() -> void:
	bombs = []
	var landing := _arena.lob_landings()
	for bomb in _arena.all_bombs():
		if bomb.has_exploded() or bomb.is_defused():
			continue
		var cell := bomb.grid_pos
		var left := bomb.fuse_left()
		if bomb.is_lobbed:
			var target: Variant = landing.find_key(bomb)
			if target == null:
				continue
			cell = target
		elif bomb.is_flying:
			var flight := bomb.flight_left()
			var end := thrown_to(cell, flight.sign(), absi(flight.x) + absi(flight.y))
			cell = end[0]
			left = minf(left, end[1])
		else:
			var end := where_it_goes_off(cell, bomb.slide_direction(), left)
			if end[2]:
				continue
			cell = end[0]
			left = end[1]
		# (a remote bomb goes off when its owner likes: any moment from now on)
		var own_left := 1.0 if bomb.remote and left > 1.0 else left
		bombs.append({ "cell": cell, "left": own_left, "own_left": own_left, "owner": bomb.owner_id,
			"age": FOREVER if bomb.remote else bomb.fuse_time - bomb.fuse_left(), "void": bomb.void_bomb, "bomb": bomb })
	_go_off_in_turn()


## The tiles `bomb` sets on fire from `cell`, `left` seconds from now.
func _fire_of(bomb: Bomb, cell: Vector2i, left: float) -> Array[Vector2i]:
	return void_square(cell) if bomb.void_bomb \
		else blast(cell, bomb.explosion_range, bomb.pierce, bomb.super_bomb, left)


## Where a bomb on `start` goes off, and when: [cell, seconds from now,
## true if it won't there - it falls into a hole, or a launcher shoots it
## off to who knows where] - sliding `direction`, turned by arrows, carried
## by belts, for the `left` seconds its fuse has, or into fire that's
## burning on the way (`burning`: the fire to look out for).
func where_it_goes_off(start: Vector2i, direction: Vector2i, left: float, burning := fires) -> Array:
	var cell := start
	var time := 0.0
	for i in 60:
		if _arena.is_launcher(cell) and not _arena.wiring.is_switched_off(cell):
			return [cell, left, true]
		var arrow := _arena.get_arrow_direction(cell)
		if arrow != Vector2i.ZERO:
			direction = arrow
		elif _arena.is_sticky(cell) and GameSettings.sticky_bomb_slowdown >= 100.0:
			direction = Vector2i.ZERO  # (stuck in the goo)
		var step := direction
		var takes := GameSettings.bomb_move_delay
		if step == Vector2i.ZERO and not _arena.wiring.is_switched_off(cell):
			step = _arena.get_conveyor_direction(cell)
			takes = GameSettings.conveyor_move_interval
		if step == Vector2i.ZERO:
			break
		var next := cell + step
		if not (_arena.can_bomb_move_to(next) or next == start):
			if direction == Vector2i.ZERO or arrow != Vector2i.ZERO:
				break
			direction = Vector2i.ZERO  # (it stops there - and a belt takes it on)
			continue
		time += maxf(takes, 0.03)
		if time > left:
			break
		if _burns_between(burning, next, time - takes, time):
			return [cell, maxf(time - takes, 0.0), false]
		cell = next
		if _arena.is_hole(cell):
			return [cell, left, true]
	return [cell, left, false]


## The bombs in the order they'll go off: what each sets on fire - the
## crates earlier ones broke are gone by then - and the bombs in it, which
## go off with it.
func _go_off_in_turn() -> void:
	var at := {}
	for i in bombs.size():
		at.get_or_add(bombs[i]["cell"], []).append(i)
	var waiting := range(bombs.size())
	while not waiting.is_empty():
		var first: int = waiting[0]
		for i: int in waiting:
			if bombs[i]["left"] < bombs[first]["left"]:
				first = i
		waiting.erase(first)
		var entry := bombs[first]
		var left: float = entry["left"]
		var bomb: Bomb = entry["bomb"]
		var cell: Vector2i = entry["cell"]
		var cells := _fire_of(bomb, cell, left)
		if cell != bomb.grid_pos and not bomb.is_lobbed and left < 1.2:
			# (on the move, about to go off: it may not get as far as it seems)
			for i in 3:
				var short := bomb.grid_pos + (cell - bomb.grid_pos).clampi(-1, 1) * i
				for other in _fire_of(bomb, short, left):
					if other not in cells:
						cells.append(other)
		entry["cells"] = cells
		if entry["void"]:
			continue
		_note_broken(cells, left)
		for burning in cells:
			for other: int in at.get(burning, []):
				if other in waiting:
					bombs[other]["left"] = minf(bombs[other]["left"], left)


## Fire on `cells` at `left`: the crates there break as it goes out.
func _note_broken(cells: Array, left: float) -> void:
	for cell: Vector2i in cells:
		if _arena.get_cell_type(cell) == Arena.CellType.SOFT_BLOCK:
			_broken[cell] = minf(_broken.get(cell, INF), left + GameSettings.explosion_duration)


func _see_threats() -> void:
	threats = []
	for player in _arena.players:
		if not is_instance_valid(player) or not player.is_alive:
			continue
		if player.has_blessing(Player.BlessingType.CHOMP) and not player.is_ghost():
			threats.append([player.position, 3.0, player])
		if player.items.is_lasering():
			threats.append([player.items.laser_pos, 2.5, player])
	var death := sudden_death()
	if death:
		for threat: Array in death.threats():
			threats.append([threat[0], threat[1], null])


## `cells` and the gas their fire would light: a cloud goes up whole.
func _with_gas(cells: Array[Vector2i]) -> Array[Vector2i]:
	var lit := {}
	var queue: Array[Vector2i] = []
	for cell in cells:
		if _arena.get_mist(cell) == LevelData.Tile.GAS_MIST and not lit.has(cell):
			lit[cell] = true
			queue.append(cell)
	if queue.is_empty():
		return cells
	var result := cells.duplicate()
	while not queue.is_empty():
		var cell: Vector2i = queue.pop_back()
		if cell not in cells:
			result.append(cell)
		for direction in Grid.DIRECTIONS:
			var next: Vector2i = cell + direction
			if not lit.has(next) and _arena.get_mist(next) == LevelData.Tile.GAS_MIST:
				lit[next] = true
				queue.append(next)
	return result
