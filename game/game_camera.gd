class_name GameCamera
extends Camera2D
## The game's view of the arena (see Game): the whole level, fitted to the
## screen below the HUD at the top (fit) - or following this machine's player
## (follow): on extra large levels, when every player has a machine of their
## own, and on any level bigger than the screen at the zoom the player chose
## (GameSettings.arena_zoom). It shakes when the arena says so (Arena.shake_requested).
##
## Only what this machine shows - nothing in it changes the round.

## Screen shake dies down by this many px a second.
const SHAKE_DECAY := 20.0
## How quickly a glide catches up (1/s): over to another player, and
## (faster) back to the player from a crosshair or a laser's beam.
const GLIDE_RATE := 6.0
const FAST_GLIDE_RATE := 16.0
## Clones on screen together (GameSettings.CloneCamera.FRAME_BOTH): room
## kept round them (px), the furthest out the camera zooms, and how quickly
## the zoom follows (1/s).
const FRAME_MARGIN := 160.0
const MIN_FRAME_ZOOM := 0.55
const ZOOM_RATE := 4.0
## Playing with the touchscreen: at the level's left and right edges the view
## goes on this much further (design px), so the corners come out from under
## the thumbs (see TouchControls).
const TOUCH_SIDE_ROOM := 240.0

var arena: Arena
## The round's players (the Game's list - their clones are found through them).
var players: Array[Player] = []
## The level is extra large (LevelData.extra_large).
var extra_large := false
## How far down the screen the HUD at the top reaches (screen px).
var hud_top: Callable = func() -> float: return 0.0

## Following: the player the camera is on - this machine's own, or once
## they're out, a survivor (the next one when that one's out too).
var followed: Player = null

## How far (px) the view jolts now.
var _shake := 0.0
## Following: the camera glides over to a new target instead of jumping.
var _gliding := false
var _glide_rate := GLIDE_RATE
## Following: what the camera is on - the player, or what they aim (see
## follow_point) - so it glides when that changes.
var _following_what := ""
## Split screen (GameSettings.CloneCamera.SPLIT_SCREEN) while it shows.
var _split: SplitView = null


func setup(round_arena: Arena, round_players: Array[Player], level_extra_large: bool,
		top_of_room: Callable) -> void:
	arena = round_arena
	players = round_players
	extra_large = level_extra_large
	hud_top = top_of_room
	arena.shake_requested.connect(shake)


func _process(delta: float) -> void:
	_update_shake(delta)
	if follows_players():
		follow(delta)
	elif followed != null:  # (no longer: the whole level again)
		followed = null
		_show_split(false)
		fit()


## Shakes the screen: up to `strength` px.
func shake(strength: float) -> void:
	_shake = maxf(_shake, strength)


func _update_shake(delta: float) -> void:
	if _shake <= 0.0:
		return
	_shake = maxf(_shake - SHAKE_DECAY * delta, 0.0)
	# The clock, not randf(): that would change the round's random sequence.
	var t := Time.get_ticks_msec() * 0.001
	offset = Vector2(sin(t * 83.0), cos(t * 67.0)) * _shake


## The camera follows this machine's player instead of showing the whole
## level: on extra large levels when every player has a machine of their own,
## and where the player zoomed in too far for the level to fit (zoomed_in).
func follows_players() -> bool:
	return _follows_extra_large() or zoomed_in()


## The player's own zoom (GameSettings.arena_zoom) shows only part of a level
## everyone could see whole. Never on a screen several players share: they'd
## not all be on it.
func zoomed_in() -> bool:
	if chosen_zoom() <= 0.0 or _follows_extra_large():
		return false
	var here := players.filter(func(player: Player) -> bool: return is_instance_valid(player) and player.is_local())
	return here.size() == 1 and chosen_zoom() > fit_zoom(arena.get_pixel_size(), get_viewport_rect().size, hud_top.call())


func _follows_extra_large() -> bool:
	if not extra_large:
		return false
	var peers := {}
	for player in players:
		if peers.has(player.peer):
			return false
		peers[player.peer] = true
	return true


## Centers the camera on the arena and zooms out if the level is bigger than
## the screen (never zooms in) - keeping it clear of the HUD at the top (the
## score bar): if it would reach up under it, it's fitted into the room below
## and moved down just enough. When it follows players (follows_players),
## it's on the player, at following_zoom.
func fit() -> void:
	if follows_players():
		zoom = Vector2.ONE * following_zoom(extra_large)
		_gliding = false
		follow(0.0)
		return
	var arena_size := arena.get_pixel_size()
	var view_size := get_viewport_rect().size
	var top: float = hud_top.call()
	position = whole_center(arena_size, view_size, top)
	zoom = Vector2.ONE * fit_zoom(arena_size, view_size, top)


## The zoom that shows a whole level below the HUD (`top`, screen px) - never
## more than full size.
static func fit_zoom(arena_size: Vector2, view_size: Vector2, top: float) -> float:
	return minf(1.0, minf(view_size.x / arena_size.x, (view_size.y - top) / arena_size.y))


## Where the camera goes (arena px) to show a whole level (at fit_zoom).
static func whole_center(arena_size: Vector2, view_size: Vector2, top: float) -> Vector2:
	var scale_down := fit_zoom(arena_size, view_size, top)
	# Screen pixels between the arena's top and the screen's when centered.
	var gap_above := (view_size.y - arena_size.y * scale_down) * 0.5
	return arena_size * 0.5 - Vector2(0.0, maxf(0.0, top - gap_above) / scale_down)


## The zoom the player chose (GameSettings.arena_zoom; 1: full size), or 0:
## always the whole level.
static func chosen_zoom() -> float:
	var percent := GameSettings.arena_zoom
	return percent / 100.0 if percent > GameSettings.ARENA_ZOOM_WHOLE else 0.0


## The zoom when following a player: the one they chose - on extra large
## levels never less than full size, so nobody sees further than the others.
static func following_zoom(on_extra_large: bool) -> float:
	return maxf(chosen_zoom(), 1.0) if on_extra_large else chosen_zoom()


## How much further the view goes past the level's sides (screen px) - see
## TOUCH_SIDE_ROOM.
static func touch_side_room() -> float:
	return TOUCH_SIDE_ROOM / Platform.ui_scale()


func _side_room() -> float:
	return touch_side_room() if players.any(func(player: Player) -> bool:
		return is_instance_valid(player) and player.is_local() and Controls.is_touch(player.device)) else 0.0


## Following: puts the camera on the followed player - or on what they're
## aiming (see follow_point) - see camera_center. A player with clones is
## shown as GameSettings.clone_camera says: every body on the screen (zoomed
## out as far as MIN_FRAME_ZOOM - further apart, it stays on the original),
## the original alone, or split screen (SplitView: a clone on the right).
func follow(delta: float) -> void:
	var team := _follow_target()
	var in_play: Array[Player] = []
	if team:
		in_play.assign(team.bodies().filter(func(body: Player) -> bool: return body.is_in_round()))
	var target: Player = in_play[0] if not in_play.is_empty() else team
	if target != followed:
		_gliding = followed != null  # (the first one: straight there)
		_glide_rate = GLIDE_RATE
		followed = target
	var mode := GameSettings.clone_camera if in_play.size() > 1 else -1
	_show_split(mode == GameSettings.CloneCamera.SPLIT_SCREEN)
	if followed == null:
		return
	var point := follow_point(followed)
	var view_size := get_viewport_rect().size
	var top: float = hud_top.call()
	var full_zoom := following_zoom(extra_large)
	var wanted_zoom := full_zoom
	var side := _side_room()
	if mode == GameSettings.CloneCamera.FRAME_BOTH:
		var frame := Rect2(point[1], Vector2.ZERO)
		for body in in_play:
			frame = frame.expand(body.position)
		frame = frame.grow(FRAME_MARGIN)
		var room := Vector2(view_size.x, view_size.y - top)
		var fits := minf(room.x / frame.size.x, room.y / frame.size.y)
		var furthest := minf(maxf(MIN_FRAME_ZOOM, fit_zoom(arena.get_pixel_size(), view_size, top)), full_zoom)
		wanted_zoom = clampf(fits, furthest, full_zoom)
		if fits >= furthest:
			point = ["frame", frame.get_center()]
	elif mode == GameSettings.CloneCamera.SPLIT_SCREEN:
		view_size.x *= 0.5
		side = 0.0
	if point[0] != _following_what:
		if _following_what != "" and not _gliding:
			_gliding = true
			_glide_rate = FAST_GLIDE_RATE
		_following_what = point[0]
	var new_zoom := wanted_zoom if delta <= 0.0 or absf(zoom.x - wanted_zoom) < 0.002 \
		else lerpf(zoom.x, wanted_zoom, 1.0 - exp(-ZOOM_RATE * delta))
	if not is_equal_approx(new_zoom, zoom.x):  # (setting it moves the view at once)
		zoom = Vector2.ONE * new_zoom
	var center := camera_center(point[1], arena.get_pixel_size(), view_size, zoom.x, top, side)
	if mode == GameSettings.CloneCamera.SPLIT_SCREEN:
		center.x += view_size.x * 0.5 / zoom.x  # (the left half's middle, not the screen's)
		_split.camera.position = camera_center(in_play[1].position, arena.get_pixel_size(), view_size,
			zoom.x, top)
		_split.camera.zoom = zoom
	if _gliding:
		var glided := position.lerp(center, 1.0 - exp(-_glide_rate * delta))
		_gliding = glided.distance_to(center) > 2.0
		if _gliding:
			center = glided
	position = center


## Split screen is showing (see follow).
func is_split() -> bool:
	return _split != null


func _show_split(on: bool) -> void:
	if on and _split == null:
		_split = SplitView.new()
		_split.name = "SplitView"
		add_child(_split)
	elif not on and _split != null:
		_split.queue_free()
		_split = null
		make_current()


## What the camera follows of `player`: [what, where (arena px)] - the
## crosshair while they aim an item, its beam while their laser burns, else
## the player (a quick glide back once a target's picked).
static func follow_point(player: Player) -> Array:
	var items := player.items
	if items.is_lasering():
		return ["laser", items.laser_pos]
	if items.is_aiming():
		return ["aim", items.aim]
	return ["player", player.position]


## This machine's player while they're in (any body of theirs - see
## Player.clones); then the one followed already, while they're in; then
## the first player still in (null: nobody). The player, not the body.
func _follow_target() -> Player:
	for player in players:
		if is_instance_valid(player) and player.is_local() and player.team_in_round():
			return player
	if is_instance_valid(followed) and followed.root().team_in_round():
		return followed.root()
	for player in players:
		if is_instance_valid(player) and player.team_in_round():
			return player
	return null


## Where the camera goes (arena px) to show `at` in the middle of the room
## below the HUD at the top (`top`, screen px) - but never past the level's
## edges: at an edge it stops, and if the level is narrower (or shorter)
## than the screen, it's centered that way. `side`: how much further it goes
## past the left and right edges (screen px).
static func camera_center(at: Vector2, arena_size: Vector2, view_size: Vector2, view_zoom: float,
		top: float, side := 0.0) -> Vector2:
	var half := view_size / (2.0 * view_zoom)
	var past := side / view_zoom
	var x := clampf(at.x, half.x - past, arena_size.x - half.x + past) \
		if arena_size.x + past * 2.0 >= view_size.x / view_zoom \
		else arena_size.x * 0.5
	var lowest := half.y - top / view_zoom  # (the level's top edge right under the HUD)
	var highest := arena_size.y - half.y
	var y := clampf(at.y - top / (2.0 * view_zoom), lowest, highest) if lowest <= highest \
		else arena_size.y * 0.5 - top / (2.0 * view_zoom)
	return Vector2(x, y)
