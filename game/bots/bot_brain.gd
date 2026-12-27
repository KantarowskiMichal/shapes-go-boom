class_name BotBrain
extends Node
## Plays a bot (see Bots), where the round is decided: looks at the arena
## (BotSight), makes up its mind a few times a second and holds the
## direction and presses the buttons a player would - through
## Player.controller, so it's bound by everything a player is.
##
## In order: get out of the way of fire (and whatever else kills); carry on
## with what it's doing while that's still safe; bomb someone who's in
## reach; use its item; else pick something to do - fetch a pickup, blow up
## crates, go after someone - whichever is worth most for the way there. It
## only puts a bomb down where it sees a way out in time.
##
## Ways are found by time: a tile is fine to cross before its fire comes or
## after it's gone, and to stay on only if none is coming. They go through
## teleporters and warp fields - and, with the blessing for it, through
## crates (juggernaut), others' bombs (sapper) and fire (force field, blink).
##
## The better ones do more with what they have (SKILLS "tricks"): kick and
## throw bombs at others, let belts, arrows and launchers take them there,
## press buttons.

## What sets the skills apart:
## - think: seconds between looks,
## - reaction: how old others' bombs are before it notices them (s),
## - chains: sees that bombs set each other off,
## - margin: how close to a fire it dares to cut it (s; less is riskier -
##   Easy's too optimistic),
## - spare: how many hiding places it wants to see before it puts down a
##   bomb with someone CLOSE (they may block the first),
## - attack: how likely it is to bomb someone in reach, each look,
## - wander: how often it does any odd thing instead of the best one,
## - items: how likely it is to use its item when it could, each look,
## - tricks: how likely it is to see what else a bomb could do (kicked,
##   thrown, on a belt), and what a button's for, each look,
## - steady: walks the right way while its controls are turned round.
const SKILLS := {
	Bots.EASY: { "think": 0.3, "reaction": 0.9, "chains": false, "margin": 0.04, "spare": 1, "attack": 0.12, "wander": 0.45,
		"items": 0.05, "tricks": 0.1, "steady": false },
	Bots.NORMAL: { "think": 0.22, "reaction": 0.5, "chains": true, "margin": 0.08, "spare": 1, "attack": 0.35, "wander": 0.2,
		"items": 0.15, "tricks": 0.4, "steady": true },
	Bots.HARD: { "think": 0.1, "reaction": 0.1, "chains": true, "margin": 0.12, "spare": 3, "attack": 0.85, "wander": 0.0,
		"items": 0.45, "tricks": 1.0, "steady": true },
}
## How many tiles it looks through for something to do, and for a way out.
const REACH := 140
const ESCAPE_REACH := 90
## How many of them it considers bombing from.
const BOMB_SPOTS := 60
## It thinks again about what to do after this long (s).
const CHANGE_MIND := 2.5
## Someone this near (tiles) may get in its way.
const CLOSE := 5.0
## Pushing without getting anywhere for this long (s): something's in the way.
const STUCK := 0.5
const NOWHERE := Vector2i(-1, -1)

## It leaves a bomb with less left than this (s) alone.
const KICK_TIME := 1.0
## ...and one with more left than this gives them time to walk away.
const KICK_LATE := 2.2
## It goes this long (s) to a bomb to kick it.
const KICK_WAY := 0.9
## A button it's pressed it leaves alone for this long (s).
const BUTTON_REST := 10.0
## Two portals nearer than this (tiles) are no use.
const PORTALS_APART := 5
## A floating ghost looks this far (tiles) for where to come down.
const FLOAT_REACH := 8
## ...and does so this long (s) before it has to.
const LANDING_TIME := 1.2

enum Aim { NONE, ESCAPE, PICKUP, BOMB, FOLLOW, RIDE, KICK }

var player: Player
var _sight: BotSight
var _skill: Dictionary
var _arena: Arena
var _rng := RandomNumberGenerator.new()
var _now := 0.0
var _think_in := 0.0
var _input := PlayerInput.new()

## The tiles still to walk, the next one first, and what for.
var _path: Array[Vector2i] = []
var _aim := Aim.NONE
var _aim_since := 0.0
## When which tiles burn (from _fires_at on).
var _fires: Dictionary = {}
var _fires_at := 0.0
var _last_position := Vector2.ZERO
var _moved_at := 0.0
## A tile it couldn't get into, and till when it leaves it alone.
var _blocked := NOWHERE
var _blocked_until := 0.0
var _remote_since := 0.0
## Till when (s from _fires_at) fire can't hurt it, it walks over others'
## bombs, and through crates (see _note_powers).
var _fireproof := 0.0
var _sapping := 0.0
var _smashing := 0.0
## This look, it thinks of tricks.
var _tricky := false
## Throwing the bomb it stands on: which way, and till when it may.
var _throw := Vector2i.ZERO
var _throw_until := 0.0
## Buttons it's been to: cell -> when it may again.
var _pressed: Dictionary = {}
## Where it put its first portal.
var _portal_at := NOWHERE

# The last search (_explore): the tiles in the order reached, where each was
# reached from, and when (s).
var _order: Array[Vector2i] = []
var _from: Dictionary = {}
var _at: Dictionary = {}
## How close to a fire that search cut it (s), and how many tiles to hide on
## _best_shelter found.
var _margin := 0.0
var _shelters := 0


func setup(bot: Player, sight: BotSight) -> void:
	player = bot
	_arena = bot.arena
	_sight = sight
	_skill = SKILLS.get(bot.device, SKILLS[Bots.NORMAL])
	_margin = _skill["margin"]
	_rng.randomize()
	_think_in = _rng.randf() * _skill["think"]  # (they don't all think at once)
	bot.controller = controls


## What the bot does now - for every body of its (see Arena.clone_player).
func controls() -> PlayerInput:
	return PlayerInput.new(_input.held, _input.bomb, _input.interact)


func _process(delta: float) -> void:
	_now += delta
	_input = PlayerInput.new()
	var body := _body()
	if body == null or not body.controls_enabled or body.is_airborne or _arena.finishing:
		_drop_plan()
		_moved_at = _now
		return
	if body.position.distance_to(_last_position) > 1.0:
		_last_position = body.position
		_moved_at = _now
	if _aim == Aim.KICK and (_path.is_empty() or not _arena.has_bomb_at(_path[-1])):
		_drop_plan()  # (off it slides - and not after it)
		_think_in = 0.0
	_think_in -= delta
	if _think_in <= 0.0 and _sight.take_turn(_now):
		_think_in = _skill["think"] * _rng.randf_range(0.8, 1.2)
		_think(body)
	if body.items.holds_still():
		_steer_item(body)
	elif _throw != Vector2i.ZERO and _now < _throw_until:
		_throw_bomb(body)
	else:
		_walk(body, delta)


## The body it looks out for: the first one still in the round - or the
## one whose tile burns first.
func _body() -> Player:
	if not is_instance_valid(player):
		return null
	var best: Player = null
	var soonest := INF
	for body in player.bodies():
		if is_instance_valid(body) and body.is_alive and not body.is_respawning:
			var burns := _first_fire(body.grid_pos, _fires)
			if best == null or burns < soonest:
				best = body
				soonest = burns
	return best


# =============================================================================
# THINKING
# =============================================================================

func _think(body: Player) -> void:
	_sight.look(_now)
	_fires = _sight.fires_for(player, _skill["reaction"], _skill["chains"])
	_fires_at = _now
	_note_powers(body)
	_tricky = _rng.randf() < _skill["tricks"]
	var here := body.grid_pos
	if body.is_ghost():
		_float(body)
		return

	if body.items.holds_still():
		if not _can_stay(body, here, 0.0) and body.items.is_aiming() \
				and body.items.held != Player.ItemType.TELEPORT:
			_input.bomb = true  # (puts it away)
		elif body.items.is_lasering() and not _can_stay(body, here, 0.0):
			_input.interact = true
		return

	if _aim == Aim.NONE or _path.is_empty() or not _way_is_safe(body):
		_drop_plan()
		if not _can_stay(body, here, 0.0):
			_escape(body)
			return
	if _aim == Aim.ESCAPE:
		if _can_use_items(body) and _rng.randf() < _skill["items"] * 2.0 and _save_itself(body):
			return
		if _tricky and not _throw_at_someone(body):
			_kick_at_someone(body)
		return

	if _set_off_remote(body):
		return
	if _can_use_items(body) and _rng.randf() < _skill["items"] and _use_item(body):
		return
	if _rng.randf() < _skill["attack"] and (_enemy_in_fire(body, here) and _drop_bomb(body) \
			or _tricky and _throw_at_someone(body)):
		return
	if _aim == Aim.NONE or _now - _aim_since > CHANGE_MIND:
		_pick_something(body)


## What its blessings let it do, and how long yet.
func _note_powers(body: Player) -> void:
	_fireproof = body.invulnerable_time
	_sapping = 0.0
	_smashing = 0.0
	if body.has_blessing(Player.BlessingType.FORCE_FIELD):
		_fireproof = maxf(_fireproof, body.get_blessing_time_left(Player.BlessingType.FORCE_FIELD))
	if body.has_blessing(Player.BlessingType.BLINK) \
			and (GameSettings.blessing_blink_charges <= 0 or body.blink_charges > 0):
		_fireproof = maxf(_fireproof, body.get_blessing_time_left(Player.BlessingType.BLINK))
	if body.has_blessing(Player.BlessingType.SAPPER):
		_sapping = body.get_blessing_time_left(Player.BlessingType.SAPPER)
	if body.has_blessing(Player.BlessingType.JUGGERNAUT):
		_smashing = body.get_blessing_time_left(Player.BlessingType.JUGGERNAUT)


func _drop_plan() -> void:
	_path.clear()
	_aim = Aim.NONE
	_margin = _skill["margin"]


func _go(to: Vector2i, what: Aim) -> void:
	_path = _way_to(to)
	_aim = what
	_aim_since = _now


## Still fine to walk on, and to stand at the end.
func _way_is_safe(body: Player) -> bool:
	var time := 0.0
	var from := body.grid_pos
	var last_counts := _aim != Aim.RIDE and _aim != Aim.KICK
	for cell in _path:
		if cell != from:
			var step := _step_time(body, from, cell) if _is_next_to(from, cell) else 0.0
			if step == INF or (last_counts or cell != _path[-1]) and not _can_enter(body, cell, time + step, step):
				return false
			time += step
			from = cell
	if _aim == Aim.KICK and _first_fire(_path[-1], _fires) < time + KICK_TIME * 0.7:
		return false
	return not last_counts or _can_stay(body, _path[-1], time)


# =============================================================================
# GETTING AWAY
# =============================================================================

func _escape(body: Player) -> void:
	# With no way that's surely in time, one that may just be.
	for margin: float in [_skill["margin"], 0.0, -0.08]:
		_margin = margin
		_explore(body, body.grid_pos, _fires, 0.0, ESCAPE_REACH, true)
		var best := _best_shelter(body, _fires)
		if best != NOWHERE:
			_go(best, Aim.ESCAPE)
			return
		if _defuse_what_burns(body):
			return
	_last_resort(body)


## A sapper with nowhere to hide: to a bomb it's in the way of, in time.
func _defuse_what_burns(body: Player) -> bool:
	if _sapping <= 0.0:
		return false
	for entry in _sight.bombs:
		var cell: Vector2i = entry["cell"]
		if body.grid_pos in entry["cells"] and _at.has(cell) and _arena.has_bomb_at(cell) \
				and _at[cell] < entry["left"] - 0.1:
			_go(cell, Aim.RIDE)
			return true
	return false


## The best tile of the last search to be safe on: near, and not a dead end.
func _best_shelter(body: Player, fires: Dictionary) -> Vector2i:
	var best := NOWHERE
	var best_score := -INF
	_shelters = 0
	for cell in _order:
		if not _can_stay(body, cell, _at[cell], fires):
			continue
		var score := -float(_at[cell])
		for direction in Grid.DIRECTIONS:
			if _is_open(cell + direction):
				score += 0.12
		if _arena.vents.fills(cell):
			score -= 1.5  # (there'll be gas)
		if score > best_score:
			best = cell
			best_score = score
		_shelters += 1
		if _shelters >= 5:
			break
	return best


## Running, with fire about to come: an item that gets it out at once -
## swapping places, someone else gets the fire.
func _save_itself(body: Player) -> bool:
	var soon := _first_fire(body.grid_pos, _fires)
	if body.items.held == Player.ItemType.SWAP and soon < 0.9 and soon > GameSettings.item_swap_time:
		var other := body.items.swap_target()
		if other == null or _first_fire(other.grid_pos, _fires) < soon + 1.0:
			return false
	elif body.items.held != Player.ItemType.PANIC or soon > 0.3:
		return false
	_input.interact = true
	return true


## No way out: whatever might still help - an item, kicking or throwing the
## bomb that's in the way, or the tile that burns last.
func _last_resort(body: Player) -> void:
	var here := body.grid_pos
	var soon := _first_fire(here, _fires)
	if _can_use_items(body) and _skill["items"] > 0.1:
		var helps: Array[Player.ItemType] = [Player.ItemType.PANIC, Player.ItemType.SHOCKWAVE]
		if body.items.held in helps and soon < 1.0:
			_input.interact = true
			return
		if body.items.held == Player.ItemType.SWAP and soon < 0.9 and body.items.swap_target() != null:
			_input.interact = true
			return
		if body.items.held == Player.ItemType.TELEPORT and soon > 0.6:
			_input.interact = true
			return
	if body.can_kick():
		for direction in Grid.DIRECTIONS:
			var bomb_at: Vector2i = here + direction
			if _arena.has_bomb_at(bomb_at) and _arena.can_bomb_move_to(bomb_at + direction):
				_path = [bomb_at]
				_aim = Aim.RIDE
				_aim_since = _now
				return
	if body.can_throw() and _arena.has_bomb_at(here):
		for direction in Grid.DIRECTIONS:
			var end := _sight.thrown_to(here, direction, GameSettings.bomb_throw_distance)
			var lands: Vector2i = end[0]
			if end[1] == INF and (lands - here).length() > 3.0:
				_start_throw(direction)
				return
	var last := here
	var latest := soon
	for cell in _order:
		var burns := _first_fire(cell, _fires)
		if burns > latest + 0.1:
			last = cell
			latest = burns
	if last != here:
		_go(last, Aim.RIDE)


# =============================================================================
# SOMETHING TO DO
# =============================================================================

func _pick_something(body: Player) -> void:
	var here := body.grid_pos
	_explore(body, here, _fires, 0.0, REACH)
	var enemies := _enemies(body)
	var chased := _to_touch(body, enemies)
	if chased:
		_go(_nearest_to(chased.grid_pos), Aim.FOLLOW)
		return
	var bombs := _bombs_left(body) > 0
	var choices := []  # [score, cell, Aim]
	if _tricky:
		choices.append_array(_kicks(body, enemies))
	for i in _order.size():
		var cell := _order[i]
		var far: float = _at[cell] * body.get_speed() + 2.0
		if _sapping > 0.0 and cell != here and _arena.has_bomb_at(cell):
			choices.append([5.0 / far, cell, Aim.RIDE])
			continue
		if not _can_stay(body, cell, _at[cell]):
			continue
		if _smashing > 0.0 and _arena.get_cell_type(cell) == Arena.CellType.SOFT_BLOCK:
			choices.append([4.0 / far, cell, Aim.PICKUP])
			continue
		if cell != here:
			if _tricky and _is_button_worth_it(cell):
				choices.append([2.0 / far, cell, Aim.FOLLOW])
			elif _arena.get_mist(cell) == LevelData.Tile.SPEED_MIST and not body.is_speed_boosted():
				choices.append([1.5 / far, cell, Aim.PICKUP])
		var powerup := _arena.powerup_at(cell)
		if powerup:
			var worth := _worth(body, powerup.type)
			if worth > 0.0:
				choices.append([worth / far, cell, Aim.PICKUP])
		if bombs and i < BOMB_SPOTS and _can_bomb_from(cell):
			var gain := _bomb_gain(body, cell, enemies)
			if gain > 0.0:
				choices.append([gain / far, cell, Aim.BOMB])
	if _rng.randf() < _skill["wander"]:
		choices.shuffle()
	else:
		choices.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var ways_checked := 0
	var order := _order.duplicate()  # (looking for ways out searches again)
	var from := _from.duplicate()
	var at := _at.duplicate()
	for choice: Array in choices:
		var cell: Vector2i = choice[1]
		if choice[2] == Aim.KICK:
			_go_kick(cell, choice[3])
			return
		if choice[2] == Aim.BOMB:
			ways_checked += 1
			if ways_checked > 3:
				break
			if _way_out(body, cell, at[cell], _own_fire(body, cell, at[cell])).is_empty():
				continue
		_order = order
		_from = from
		_at = at
		if cell == here:
			if choice[2] == Aim.BOMB and _drop_bomb(body):
				return
			continue
		if _arena.wiring.is_button(cell):
			_pressed[cell] = _now + BUTTON_REST
		_go(cell, choice[2])
		return
	_order = order
	_from = from
	_at = at
	_approach(body, enemies)


## Nothing worth it in reach: nearer to someone - or, already as near as it
## gets, a ride out of here (a teleporter, launch pad or warp field).
func _approach(body: Player, enemies: Array[Player]) -> void:
	var here := body.grid_pos
	var to := NOWHERE
	if not enemies.is_empty():
		enemies.sort_custom(func(a: Player, b: Player) -> bool:
			return a.position.distance_squared_to(body.position) < b.position.distance_squared_to(body.position))
		to = _nearest_to(enemies[0].grid_pos)
	if to != NOWHERE and to != here and _bombs_left(body) > 0:
		_go(to, Aim.FOLLOW)
		return
	if (to == here or to == NOWHERE) and not enemies.is_empty() and body.items.held == Player.ItemType.TELEPORT \
			and _can_use_items(body):
		_input.interact = true  # (over to them - see _teleport_target)
		return
	if to == here or enemies.is_empty() or _order.size() < 12:
		for cell in _order:
			for direction in Grid.DIRECTIONS:
				var next: Vector2i = cell + direction
				if _sight.is_ride(next) and _first_fire(next, _fires) == INF:
					_go(cell, Aim.RIDE)
					_path.append(next)
					return
	# Nothing at all: a little walk.
	if _rng.randf() < 0.3 and _order.size() > 1:
		var cell: Vector2i = _order[_rng.randi_range(1, mini(_order.size() - 1, 12))]
		if _can_stay(body, cell, _at[cell]):
			_go(cell, Aim.FOLLOW)


## Someone it wants to bump into: chomping, anyone; playing tag, the one
## who's safe.
func _to_touch(body: Player, enemies: Array[Player]) -> Player:
	var death := _sight.sudden_death()
	var free := death.tag_free_id() if death else 0
	if free != 0 and free != body.get_player_id():
		return _arena.get_player_by_id(free)
	if not body.has_blessing(Player.BlessingType.CHOMP) or enemies.is_empty():
		return null
	var nearest := enemies[0]
	for enemy in enemies:
		if enemy.position.distance_to(body.position) < nearest.position.distance_to(body.position):
			nearest = enemy
	return nearest


## The tile of the last search nearest to `target` it can stay on.
func _nearest_to(target: Vector2i) -> Vector2i:
	var best := NOWHERE
	var best_far := INF
	for cell in _order:
		var far := Vector2(cell - target).length()
		if far < best_far and _first_fire(cell, _fires) == INF:
			best = cell
			best_far = far
	return best


## What a pickup is worth to it - 0 or less: nothing (it goes round curses).
func _worth(body: Player, type: Powerup.Type) -> float:
	if Powerup.is_curse(type):
		return 0.0
	if Powerup.is_item(type):
		return 0.0 if body.items.is_full() else 7.0
	if Powerup.is_blessing(type):
		return 9.0 if body.can_take_blessing() and not body.has_active_blessing() else 0.0
	match type:
		Powerup.Type.LIFE, Powerup.Type.CLONE:
			return 14.0
		Powerup.Type.KICK:
			return 2.0 if body.has_kick else 8.0
		Powerup.Type.THROW:
			return 1.0 if body.has_throw else 5.0
		Powerup.Type.RADAR:
			return 1.0
	return 10.0


## What a bomb put on `cell` would get it: crates, and players in its fire
## (or right next to it) - where it goes off, if a belt or an arrow takes it
## on.
func _bomb_gain(body: Player, cell: Vector2i, enemies: Array[Player]) -> float:
	if _arena.is_launcher(cell):
		return _launch_gain(cell, enemies)
	if _moves_bombs(cell):
		var end := _sight.where_it_goes_off(cell, Vector2i.ZERO, GameSettings.bomb_fuse_time)
		if end[2]:
			return 0.0
		cell = end[0]
	var gain := 0.0
	var reach := mini(_reach_of(body), 12)
	var pierces := body.fire_pierces()
	var crate := 6.0 if body.has_blessing(Player.BlessingType.LUCKY) else 4.0
	for direction in Grid.DIRECTIONS:
		for i in range(1, reach + 1):
			var next: Vector2i = cell + direction * i
			var type := _arena.get_cell_type(next)
			if type == Arena.CellType.HARD_BLOCK:
				break
			if type == Arena.CellType.SOFT_BLOCK:
				if not _fires.has(next):  # (one that's about to go anyway doesn't count)
					gain += crate
				if not pierces:
					break
			elif type == Arena.CellType.POWERUP:
				var powerup := _arena.powerup_at(next)
				if powerup and not Powerup.is_curse(powerup.type):
					gain -= 3.0  # (it'd burn)
	for enemy in enemies:
		var away := (enemy.grid_pos - cell).abs()
		if (away.x == 0 or away.y == 0) and away.x + away.y <= reach:
			gain += 9.0 * _skill["attack"]
		elif away.x + away.y <= 2:
			gain += 4.0 * _skill["attack"]
	return gain


## What a bomb shot out of the launcher on `cell` may get it: more if
## someone's where it lands.
func _launch_gain(cell: Vector2i, enemies: Array[Player]) -> float:
	if enemies.is_empty() or _arena.wiring.is_switched_off(cell):
		return 0.0
	var gain := 3.0
	if _arena.get_launcher_id(cell) >= 0:
		var targets := _arena.launch_targets(cell)
		if targets.size() < 60 and enemies.any(func(enemy: Player) -> bool: return enemy.grid_pos in targets):
			gain = 8.0
	return gain * _skill["attack"]


## A button that's off, and that it hasn't just been to. (One that has to be
## held down is no use to someone on their way.)
func _is_button_worth_it(cell: Vector2i) -> bool:
	var button := _arena.wiring.button_at(cell)
	return button != null and button.mode != "hold" and not _arena.wiring.is_channel_on(button.channel) \
		and _now >= _pressed.get(cell, 0.0)


## The other players it could get: in the round, on their feet, not itself.
func _enemies(body: Player) -> Array[Player]:
	var result: Array[Player] = []
	for other in _arena.players:
		if is_instance_valid(other) and other.root() != body.root() and other.is_alive and not other.is_respawning \
				and not other.is_airborne and not other.is_ghost():
			result.append(other)
	return result


# =============================================================================
# BOMBS
# =============================================================================

func _bombs_left(body: Player) -> int:
	if body.is_ghost() or body.has_curse(Player.CurseType.BOMBS) \
			or (body.has_blessing(Player.BlessingType.CHOMP) and not GameSettings.blessing_chomp_bombs):
		return 0
	if body.has_blessing(Player.BlessingType.FRENZY):
		return 1
	return body.get_max_bombs() - body.current_bombs


## A bomb can go down on `cell` - and it has an idea where that goes off.
func _can_bomb_from(cell: Vector2i) -> bool:
	return _arena.can_place_bomb(cell) and not _sight.is_ride(cell) and not _arena.vents.fills(cell) \
		and (_tricky or not _moves_bombs(cell))


## A bomb doesn't stay on `cell`.
func _moves_bombs(cell: Vector2i) -> bool:
	return _arena.is_launcher(cell) or _arena.get_conveyor_direction(cell) != Vector2i.ZERO \
		or _arena.get_arrow_direction(cell) != Vector2i.ZERO


## How far its fire reaches (tiles).
func _reach_of(body: Player) -> int:
	if body.has_max_fire_power() \
			or body.has_blessing(Player.BlessingType.MAX_FIRE) and GameSettings.blessing_max_fire_range <= 0:
		return maxi(_arena.width, _arena.height)
	if body.has_blessing(Player.BlessingType.MAX_FIRE):
		return body.get_bomb_range() + GameSettings.blessing_max_fire_range
	return body.get_bomb_range()


## What its bomb put on `cell`, `time` seconds from now, sets on fire - from
## wherever it's taken from there.
func _blast_of(body: Player, cell: Vector2i, time := 0.0) -> Array[Vector2i]:
	if _moves_bombs(cell):
		var end := _sight.where_it_goes_off(cell, Vector2i.ZERO, GameSettings.bomb_fuse_time)
		if end[2]:
			return []
		cell = end[0]
	return _sight.blast(cell, _reach_of(body), body.fire_pierces(), body.fire_is_super(), time + GameSettings.bomb_fuse_time)


## The same, to be safe from: on the move, it may be stopped on its way.
func _own_fire(body: Player, cell: Vector2i, time := 0.0) -> Array[Vector2i]:
	var cells := _blast_of(body, cell, time)
	if _moves_bombs(cell) and not cells.is_empty():
		cells = cells + _sight.blast(cell, _reach_of(body), body.fire_pierces(), body.fire_is_super())
	return cells


func _enemy_in_fire(body: Player, cell: Vector2i) -> bool:
	if _bombs_left(body) <= 0 or not _can_bomb_from(cell):
		return false
	var cells := _blast_of(body, cell)
	return _enemies(body).any(func(enemy: Player) -> bool: return enemy.grid_pos in cells)


## Puts a bomb down where it stands, and off out of its way - if there's one.
func _drop_bomb(body: Player) -> bool:
	var here := body.grid_pos
	if _bombs_left(body) <= 0 or not _can_bomb_from(here):
		return false
	var out := _way_out(body, here, 0.0, _own_fire(body, here))
	if out.is_empty():
		return false
	_input.bomb = true
	_run(out)
	return true


func _run(out: Array[Vector2i]) -> void:
	_path = out
	_aim = Aim.ESCAPE
	_aim_since = _now


## The way to safety from a bomb put on `cell` at `time` (seconds from now)
## that sets `cells` on fire - [] if there's none in time. `fuse`: how long
## it burns (-1: a player's bomb).
func _way_out(body: Player, cell: Vector2i, time: float, cells: Array[Vector2i], fuse := -1.0,
		gone := false) -> Array[Vector2i]:
	var left := time + (GameSettings.bomb_fuse_time if fuse < 0.0 else fuse)
	left = minf(left, _first_fire(cell, _fires))  # (another bomb's fire sets it off)
	var fires := _fires.duplicate()  # (its lists aren't copies: add_fire doesn't touch them)
	BotSight.add_fire(fires, cells, left, gone)
	if _skill["chains"] and not gone:
		for bomb in _sight.bombs:  # (and it, others)
			if bomb["left"] > left and bomb["cell"] in cells:
				BotSight.add_fire(fires, bomb["cells"], left, bomb["void"])
	_explore(body, cell, fires, time, ESCAPE_REACH)
	var shelter := _best_shelter(body, fires)
	if shelter == NOWHERE:
		return []
	if shelter == cell:
		return [cell]  # (fire can't hurt it - or the bomb doesn't stay)
	if _shelters < _skill["spare"] and _enemies(body).any(func(enemy: Player) -> bool:
			return (enemy.grid_pos - cell).length() < CLOSE):
		return []
	return _way_to(shelter)


# =============================================================================
# KICKING AND THROWING
# =============================================================================

## The bombs it could kick at someone: [[score, bomb's cell, Aim.KICK, the
## tile to kick it from], ...] - by the last search.
func _kicks(body: Player, enemies: Array[Player]) -> Array:
	var result := []
	if not body.can_kick() or enemies.is_empty():
		return result
	for entry in _sight.bombs:
		if not is_instance_valid(entry["bomb"]):
			continue  # (it's gone off since)
		var bomb: Bomb = entry["bomb"]
		var cell: Vector2i = entry["cell"]
		if not bomb.is_settled() or cell != bomb.grid_pos or entry["void"]:
			continue
		for direction in Grid.DIRECTIONS:
			var from: Vector2i = cell - direction
			if _at.get(from, INF) > KICK_WAY or _others_fire(from, entry["left"]) < _at[from] + KICK_TIME or not _arena.can_bomb_move_to(cell + direction):
				continue
			var time: float = _at[from] + 0.4 / body.get_speed()
			var left: float = entry["left"] - time
			if left < KICK_TIME:
				continue
			var end := _sight.where_it_goes_off(cell, direction, left, _fires)
			if end[2] or end[0] == cell:
				continue
			var cells := _sight.blast(end[0], bomb.explosion_range, bomb.pierce, bomb.super_bomb, left)
			if from in cells and end[1] < KICK_TIME * 1.5:
				continue
			for enemy in enemies:
				if enemy.grid_pos in cells and enemy.grid_pos not in entry["cells"]:
					result.append([(9.0 if left < KICK_LATE else 3.0) * _skill["attack"] / (_at[from] * body.get_speed() + 2.0), cell, Aim.KICK, from])
					break
	return result


func _go_kick(bomb_at: Vector2i, from: Vector2i) -> void:
	_go(from, Aim.KICK)
	_path.append(bomb_at)


## On its way out of a bomb's reach: kicks it at someone instead, if it can.
func _kick_at_someone(body: Player) -> void:
	if not body.can_kick() or _sight.bombs.is_empty():
		return
	var enemies := _enemies(body)
	if enemies.is_empty():
		return
	_explore(body, body.grid_pos, _fires, 0.0, 12)
	var best := []
	for kick: Array in _kicks(body, enemies):
		if kick[0] * (_at[kick[3]] * body.get_speed() + 2.0) < 4.0 * _skill["attack"]:
			continue  # (too early: not worth staying for)
		if best.is_empty() or kick[0] > best[0]:
			best = kick
	if not best.is_empty():
		_go_kick(best[1], best[3])


## Throws the bomb it stands on - or puts one down to throw - if someone's
## where it lands.
func _throw_at_someone(body: Player) -> bool:
	var here := body.grid_pos
	if not body.can_throw():
		return false
	var lying := _arena.bombs_at(here)
	if lying.is_empty() and (_bombs_left(body) <= 0 or not _can_bomb_from(here) or _moves_bombs(here)):
		return false
	var left := GameSettings.bomb_fuse_time if lying.is_empty() else lying[0].fuse_left()
	if left < KICK_TIME or _others_fire(here, left if not lying.is_empty() else -1.0) < KICK_TIME:
		return false
	var reach := _reach_of(body) if lying.is_empty() else lying[0].explosion_range
	var enemies := _enemies(body)
	for direction in Grid.DIRECTIONS:
		var end := _sight.thrown_to(here, direction, GameSettings.bomb_throw_distance, _fires)
		var lands: Vector2i = end[0]
		if end[1] < INF or lands == here or _arena.is_hole(lands):
			continue
		var cells := _sight.blast(lands, reach, body.fire_pierces(), body.fire_is_super())
		if here in cells and left < KICK_TIME * 2.0 or not enemies.any(func(enemy: Player) -> bool: return enemy.grid_pos in cells):
			continue
		if lying.is_empty():
			if _way_out(body, here, 0.0, _own_fire(body, here)).is_empty():
				return false  # (it may not get to throw it)
			_input.bomb = true
		_start_throw(direction)
		return true
	return false


## When `cell` first burns, but for the bomb that goes off in `own` seconds.
func _others_fire(cell: Vector2i, own: float) -> float:
	var first := INF
	for fire: Vector2 in _fires.get(cell, []):
		if absf(fire.x - own) > 0.05:
			first = minf(first, fire.x)
	return first


func _start_throw(direction: Vector2i) -> void:
	_drop_plan()
	_throw = direction
	_throw_until = _now + 0.15


## Turns the way it's throwing and, with the bomb there, throws it.
func _throw_bomb(body: Player) -> void:
	_input.held = _turned(body, Vector2(_throw) * 0.2)
	if not _input.bomb and _arena.has_bomb_at(body.grid_pos):
		_input.bomb = true
		_throw = Vector2i.ZERO
		_think_in = 0.0


## Its remote bomb: set off once it's clear of it itself and it'd get
## someone - or after a while anyway.
func _set_off_remote(body: Player) -> bool:
	var bomb := body.items.remote_bomb()
	if bomb == null:
		_remote_since = _now
		return false
	var cells := _sight.blast(bomb.grid_pos, bomb.explosion_range, bomb.pierce, bomb.super_bomb)
	if body.grid_pos in cells:
		return false
	if _now - _remote_since > 4.0 \
			or _enemies(body).any(func(enemy: Player) -> bool: return enemy.grid_pos in cells):
		_input.interact = true
		return true
	return false


# =============================================================================
# GHOST
# =============================================================================

## A ghost: nothing hurts it, and it goes through everything - but it has to
## come down on free floor in time. It stays up for as long as that lasts,
## near someone, over a tile that's safe to come down on.
func _float(body: Player) -> void:
	var here := body.grid_pos
	var left := body.get_blessing_time_left(Player.BlessingType.GHOST)
	var enemies := _enemies(body)
	_fireproof = 0.0  # (it isn't any more, once it's down)
	var can_land := body.can_become_solid() and _sight.is_open(here) and _can_stay(body, here, 0.0)
	if _aim == Aim.FOLLOW and _now - _aim_since < 0.5 and not _path.is_empty():
		return
	var speed := body.get_speed()
	var reach := mini(FLOAT_REACH, floori(maxf(left - LANDING_TIME * 0.5, 0.0) * speed))
	var best := here
	var best_score := 0.0 if can_land else -INF
	for x in range(here.x - reach, here.x + reach + 1):
		for y in range(here.y - reach, here.y + reach + 1):
			var cell := Vector2i(x, y)
			var far := absi(x - here.x) + absi(y - here.y)
			if far > reach or not _sight.is_open(cell) or not _can_stay(body, cell, far / speed):
				continue
			var score := -far * (0.1 if left > LANDING_TIME * 2.0 else 1.0)
			var near := INF
			for enemy in enemies:
				near = minf(near, Vector2(enemy.grid_pos - cell).length())
			if near < INF:
				score -= absf(near - 3.5)
			if score > best_score or best_score == 0.0 and best == here:
				best = cell
				best_score = score
	_drop_plan()
	_aim = Aim.FOLLOW
	_aim_since = _now
	var at := here
	while at != best:
		at += Vector2i(signi(best.x - at.x), 0) if at.x != best.x else Vector2i(0, signi(best.y - at.y))
		_path.append(at)


# =============================================================================
# ITEMS
# =============================================================================

## Its interact button would use the item (not end a blessing).
func _can_use_items(body: Player) -> bool:
	return body.items.held != Player.ItemType.NONE and body.items.remote_bomb() == null and not body.is_ghost() \
		and not body.has_blessing(Player.BlessingType.CHOMP) and not body.is_emp_switched_off()


## Uses its item if now's a good time.
func _use_item(body: Player) -> bool:
	var here := body.grid_pos
	var near := INF  # (how far the nearest player is, tiles)
	for enemy in _enemies(body):
		near = minf(near, enemy.position.distance_to(body.position) / Grid.TILE_SIZE)
	var good := false
	var out: Array[Vector2i] = []
	match body.items.held:
		Player.ItemType.MEGA_BOMB, Player.ItemType.VOID_BOMB, Player.ItemType.REMOTE_BOMB:
			if not _can_bomb_from(here) or near > (3.5 if body.items.held == Player.ItemType.VOID_BOMB else 9.0):
				return false
			var gone := body.items.held == Player.ItemType.VOID_BOMB
			var fuse := -1.0
			var cells: Array[Vector2i] = []
			if gone:
				cells = BotSight.void_square(here)
			elif body.items.held == Player.ItemType.MEGA_BOMB:
				cells = _sight.blast(here, maxi(_arena.width, _arena.height), true, true)
				fuse = GameSettings.item_mega_bomb_fuse if GameSettings.item_mega_bomb_fuse > 0.0 else -1.0
			else:
				var reach := GameSettings.item_remote_bomb_range
				cells = _sight.blast(here, reach if reach > 0 else body.get_bomb_range())
			out = _way_out(body, here, 0.0, cells, fuse, gone)
			good = not out.is_empty()
		Player.ItemType.LASER, Player.ItemType.ORBITAL:
			good = near < 8.0 and near > 2.5
		Player.ItemType.SHOCKWAVE:
			good = near < GameSettings.item_shockwave_radius
		Player.ItemType.MINE, Player.ItemType.DECOY, Player.ItemType.SMOKE, Player.ItemType.GAS_VENT:
			good = near < 5.0
		Player.ItemType.CURSE_GRENADE:
			good = near < 9.0
		Player.ItemType.PORTAL:
			var second := body.items.is_busy()
			good = _arena.can_place_portal(here) \
				and ((here - _portal_at).length() >= PORTALS_APART if second else _way_ahead_is_wide(here))
			if good and not second:
				_portal_at = here
		Player.ItemType.SUPPLY_DROP:
			good = true
	if not good:
		return false  # (panic, swap and teleport are for getting away - see _last_resort)
	_input.interact = true
	if not out.is_empty():
		_run(out)
	return true


## Not in a corridor: a portal there would only be in its own way.
func _way_ahead_is_wide(cell: Vector2i) -> bool:
	return Grid.DIRECTIONS.filter(func(direction: Vector2i) -> bool: return _is_open(cell + direction)).size() >= 3


## Aiming, or its laser on: the crosshair (or beam) onto the nearest player -
## teleporting, onto somewhere safe.
func _steer_item(body: Player) -> void:
	var items := body.items
	var from := items.aim if items.is_aiming() else items.laser_pos
	var to := from
	if items.held == Player.ItemType.TELEPORT and not _can_stay(body, body.grid_pos, 0.0):
		var cell := _teleport_target(body)
		if cell == NOWHERE:
			_input.bomb = true
			return
		to = Grid.grid_to_world(cell)
	elif items.held == Player.ItemType.TELEPORT:
		to = _next_to_someone(body)
	else:
		var nearest := INF
		for enemy in _enemies(body):
			if enemy.position.distance_to(from) < nearest:
				nearest = enemy.position.distance_to(from)
				to = enemy.position
	var way := to - from
	_input.held = _turned(body, (way / 24.0).limit_length(1.0))
	if items.is_aiming() and way.length() < Grid.TILE_SIZE * 0.4:
		_input.interact = true


## Not running from anything: a safe place near the nearest player.
func _next_to_someone(body: Player) -> Vector2:
	var best := body.items.aim
	var best_score := INF
	for enemy in _enemies(body):
		for x in range(-3, 4):
			for y in range(-3, 4):
				var cell := enemy.grid_pos + Vector2i(x, y)
				if absi(x) + absi(y) < 2 or not body.items.can_teleport_to(cell) or not _sight.is_open(cell) \
						or not _can_stay(body, cell, 0.0):
					continue
				var score := Grid.grid_to_world(cell).distance_to(body.items.aim)
				if score < best_score:
					best = Grid.grid_to_world(cell)
					best_score = score
	return best


func _teleport_target(body: Player) -> Vector2i:
	var best := NOWHERE
	var best_far := INF
	for x in range(body.grid_pos.x - 7, body.grid_pos.x + 8):
		for y in range(body.grid_pos.y - 7, body.grid_pos.y + 8):
			var cell := Vector2i(x, y)
			var far := Grid.grid_to_world(cell).distance_to(body.items.aim)
			if far < best_far and body.items.can_teleport_to(cell) and _can_stay(body, cell, 0.0):
				best = cell
				best_far = far
	return best


# =============================================================================
# FINDING THE WAY
# =============================================================================

## Goes over the tiles it can get to from `start`, leaving at `time`,
## nearest first, `most` of them at most: fills _order, _from and _at.
## `desperate`: over curses too.
func _explore(body: Player, start: Vector2i, fires: Dictionary, time: float, most: int, desperate := false) -> void:
	_order = [start]
	_from = { start: start }
	_at = { start: time }
	var next := 0
	while next < _order.size() and _order.size() < most:
		var cell := _order[next]
		next += 1
		for direction in Grid.DIRECTIONS:
			var to: Vector2i = cell + direction
			if _from.has(to):
				continue
			if not _can_go(to, _at[cell]):
				if _sight.is_ride(to) and to != _blocked:
					_ride(body, cell, to, fires, desperate)
				continue
			var step := _step_time(body, cell, to)
			if step == INF:
				continue
			var at: float = _at[cell] + step
			if not _can_enter(body, to, at, step, fires, desperate):
				continue
			_from[to] = cell
			_at[to] = at
			_order.append(to)


## The search goes on through the teleporter or warp field on `ride`, if
## it's sure where that comes out.
func _ride(body: Player, cell: Vector2i, ride: Vector2i, fires: Dictionary, desperate: bool) -> void:
	var exit := _sight.exit_of(ride, cell)
	if exit == Arena.NO_EXIT or _from.has(exit):
		return
	var step := _step_time(body, cell, ride)
	if step == INF:
		return
	var at: float = _at[cell] + step
	if not _can_enter(body, ride, at, step, fires, desperate) or not _can_enter(body, exit, at, step, fires, desperate):
		return
	_from[ride] = cell
	_at[ride] = at
	_from[exit] = ride
	_at[exit] = at
	_order.append(exit)


## The way the last search found to `cell` (without where it starts).
func _way_to(cell: Vector2i) -> Array[Vector2i]:
	var way: Array[Vector2i] = []
	while _from.has(cell) and _from[cell] != cell:
		way.push_front(cell)
		cell = _from[cell]
	return way


## Nothing solid there, no hole, and nothing that'd take it elsewhere.
func _is_open(cell: Vector2i) -> bool:
	return _sight.is_open(cell) and not (cell == _blocked and _now < _blocked_until)


## It can walk onto `cell` at `time`: it's open - or a blessing makes it so.
func _can_go(cell: Vector2i, time: float) -> bool:
	if _is_open(cell):
		return true
	if time > _smashing - 0.4 and time > _sapping - 0.4 or cell == _blocked and _now < _blocked_until:
		return false
	if _arena.has_bomb_at(cell):
		return time < _sapping - 0.4 and _arena.bombs_at(cell).all(func(bomb: Bomb) -> bool:
			return not player.root().is_own_id(bomb.owner_id))
	return time < _smashing - 0.4 and _arena.get_cell_type(cell) == Arena.CellType.SOFT_BLOCK


func _is_next_to(a: Vector2i, b: Vector2i) -> bool:
	return absi(a.x - b.x) + absi(a.y - b.y) == 1


## Seconds from one tile to the next (INF: a belt's too fast against it).
func _step_time(body: Player, from: Vector2i, to: Vector2i) -> float:
	var speed := body.get_speed()
	if _arena.is_sticky(to) and not _arena.is_sticky(body.grid_pos):
		speed *= 1.0 - GameSettings.sticky_slowdown / 100.0
	var belt := _arena.get_conveyor_direction(from)
	if belt != Vector2i.ZERO and not _arena.wiring.is_switched_off(from):
		speed += Vector2(belt).dot(Vector2(to - from)) * GameSettings.conveyor_player_push
	return 1.0 / speed if speed > 0.4 else INF


## It could be at the middle of `cell` at `time` and come to no harm, going
## in and out again (`step`: how long a tile takes).
func _can_enter(body: Player, cell: Vector2i, time: float, step: float, fires := _fires, desperate := false) -> bool:
	for fire: Vector2 in fires.get(cell, []):
		if fire.y < BotSight.FOREVER and time + step < _fireproof - 0.3:
			continue
		if fire.x < time + step * 0.5 + _margin and fire.y > time - step * 0.5 - _margin * 0.5:
			return false
	if _arena.bridges.has(cell) and _arena.bridges.time_up(cell) < time + step + 0.3:
		return false
	var mine := _arena.gadgets.mine_at(cell)
	if mine and (mine.owner_id == body.get_player_id() or _skill["reaction"] < 0.5):
		return false
	if not desperate:
		var powerup := _arena.powerup_at(cell)
		if powerup and Powerup.is_curse(powerup.type) and _skill["wander"] < 0.3 and body.can_take_curse():
			return false
	return not _is_threatened(body, cell, 0.5)


## Nothing will happen to it on `cell` from `time` on.
func _can_stay(body: Player, cell: Vector2i, time: float, fires := _fires) -> bool:
	for fire: Vector2 in fires.get(cell, []):
		if fire.y > time - 0.1 and fire.y > _fireproof - 0.3:
			return false
	if _arena.is_hole(cell) or _arena.bridges.has(cell) or _sight.is_ride(cell):
		return false
	var mist := _arena.get_mist(cell)
	if mist == LevelData.Tile.POISON_MIST or mist == LevelData.Tile.STORM_MIST or mist == LevelData.Tile.DAZE_MIST:
		return false
	return not _is_threatened(body, cell, 1.0)


## Too near something that kills by touch (`of`: how much of its distance
## counts).
func _is_threatened(body: Player, cell: Vector2i, of: float) -> bool:
	if _sight.threats.is_empty():
		return false
	var at := Grid.grid_to_world(cell)
	for threat: Array in _sight.threats:
		if threat[2] != null and (threat[2] as Player).root() == body.root():
			continue
		if body.has_blessing(Player.BlessingType.CHOMP) and threat[2] != null:
			continue
		if at.distance_to(threat[0]) < threat[1] * of * Grid.TILE_SIZE:
			return true
	return false


## When `cell` first burns (INF: never).
func _first_fire(cell: Vector2i, fires: Dictionary) -> float:
	var first := INF
	for fire: Vector2 in fires.get(cell, []):
		first = minf(first, fire.x)
	return first


# =============================================================================
# WALKING
# =============================================================================

## Holds the direction to the next tile of its way - to the middle of its
## own if it's going nowhere.
func _walk(body: Player, delta: float) -> void:
	var here := body.grid_pos
	var step := body.get_speed() * Grid.TILE_SIZE * delta
	if _path.size() > 1 and _path[1] == here and not _is_next_to(_path[0], here):
		_path.pop_front()  # (it's come out of a teleporter or warp field)
	while not _path.is_empty() and _path[0] == here:
		var turning := _path.size() < 2 or (_path[1] - here) != Player.to_cardinal(body.velocity)
		if turning and body.position.distance_to(Grid.grid_to_world(here)) > maxf(7.0, step * 1.2):
			break
		_path.pop_front()
		if _path.is_empty():
			_arrived(body)
	var target := Grid.grid_to_world(_path[0] if not _path.is_empty() else here)
	var way := target - body.position
	var held := Vector2.ZERO
	if _path.is_empty() or _path[0] == here:
		held = (way / maxf(step * 2.0, 8.0)).limit_length(1.0) if way.length() > 3.0 else Vector2.ZERO
	else:
		var next := _path[0] - here
		if absi(next.x) + absi(next.y) > 1:
			_drop_plan()  # (it's been moved: think again)
			_think_in = 0.0
			return
		# Along the way - lining up with the next tile first if it's off to a side.
		var along := Vector2(next)
		var across := Vector2(along.y, along.x).abs()
		var off := way.dot(across)
		held = (along * (1.0 if absf(off) < 7.0 else 0.35) + across * clampf(off / 8.0, -1.0, 1.0)).limit_length(1.0)
		if _now - _moved_at > STUCK:
			_blocked = _path[0]
			_blocked_until = _now + 1.0
			_moved_at = _now
			_drop_plan()
			_think_in = 0.0
	if held == Vector2.ZERO:
		_moved_at = _now
		if body.has_curse(Player.CurseType.AUTORUN):
			held = way.normalized() * 0.05 if way.length() > 0.5 else Vector2.UP * 0.02  # (or it runs off)
	_input.held = _turned(body, held)


## With its controls turned round, a steady one holds the other way.
func _turned(body: Player, held: Vector2) -> Vector2:
	return body.apply_curse_to_direction(held) if _skill["steady"] else held


## At the end of its way.
func _arrived(body: Player) -> void:
	var what := _aim
	_drop_plan()
	if what == Aim.BOMB and _fires_at > 0.0:
		_fires = _sight.fires_for(player, _skill["reaction"], _skill["chains"])
		if _can_stay(body, body.grid_pos, 0.0):
			_drop_bomb(body)
	if what != Aim.ESCAPE:
		_think_in = minf(_think_in, _skill["think"] * 0.5)
