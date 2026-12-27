class_name ZoomPreview
extends Node
## Shows a real level as big as a round would at the arena zoom set
## (GameSettings.arena_zoom), a player walking about in it - so it's plain
## how much of the arena is on the screen and how the view follows - and
## changes the zoom right there: the slider, - and +, the mouse wheel, two
## fingers, the - and + keys, or the shoulder buttons. Opened from the
## settings (SettingsMenu.open_zoom_preview).

signal closed

const ArenaScene := preload("res://game/arena/arena.tscn")
## The arenas to look at: one of each size.
const LEVELS := ["res://levels/classic.json", "res://levels/grand_arena.json",
	"res://levels/ballroom.json", "res://levels/expanse.json"]
const FIRST_LEVEL := 1
## What - and +, the wheel and the keys change the zoom by (%).
const STEP := 10
const SLIDER_STEP := 5
## The room the score bar takes at the top of a match (px).
const TOP := PlayerPanels.SCORE_BAR_HEIGHT + 6.0
## How quickly the view gets to a new zoom (1/s).
const ZOOM_RATE := 12.0
const LAYER := 10

## The level shown.
var arena: Arena
## Whose walk the view follows.
var walker: PlayerSprite

var _level: LevelData
var _world := CanvasLayer.new()
var _players: Node2D
var _shown_zoom := 0.0
## The walk: the tiles from one spawn to another and back, how far along (tiles).
var _path: Array[Vector2i] = []
var _walked := 0.0
var _slider := HSlider.new()
var _percent := Label.new()
var _status := Label.new()
var _done := Button.new()
var _levels := OptionButton.new()
## Fingers on the screen (index -> where), and the pinch: how far apart the
## two were, and the zoom then.
var _fingers: Dictionary = {}
var _pinch_from := 0.0
var _pinch_zoom := 0.0


func _ready() -> void:
	var back := CanvasLayer.new()
	back.layer = LAYER
	add_child(back)
	var backdrop := MenuBackground.new()
	backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	back.add_child(backdrop)
	_world.layer = LAYER + 1
	add_child(_world)
	_build_panel()
	show_level(FIRST_LEVEL)
	_slider.grab_focus()


func _process(delta: float) -> void:
	_walk(delta)
	var target := target_zoom()
	_shown_zoom = target if absf(_shown_zoom - target) < 0.002 \
		else lerpf(_shown_zoom, target, 1.0 - exp(-ZOOM_RATE * delta))
	_place_view()


# =============================================================================
# THE ARENA
# =============================================================================

## Shows LEVELS[index].
func show_level(index: int) -> void:
	if arena:
		arena.queue_free()
		_players.queue_free()
	_level = LevelData.load_file(LEVELS[index])
	_path = _find_path()
	for cell in _path:  # (the way's clear of crates)
		if _level.get_tile(cell, LevelData.Layer.SOLID) == LevelData.Tile.SOFT_BLOCK:
			_level.clear_layer(cell, LevelData.Layer.SOLID)
	arena = ArenaScene.instantiate()
	arena.process_mode = Node.PROCESS_MODE_DISABLED  # (only to look at)
	_world.add_child(arena)
	arena.build(_level)
	_players = Node2D.new()
	_world.add_child(_players)
	var spawns := _level.get_spawn_points()
	for i: int in spawns:
		if Vector2i(spawns[i]) in _path.slice(1):
			continue  # (in the way)
		var sprite := PlayerSprite.new()
		sprite.position = Grid.grid_to_world(spawns[i])
		_players.add_child(sprite)
		sprite.setup(Cosmetics.default_outfit(), GameSettings.player_hitbox_size * 0.5,
			PlayerModels.get_color(i % PlayerModels.count()))
		if Vector2i(spawns[i]) == _path[0]:
			walker = sprite
	_walked = 0.0
	_levels.select(index)
	_shown_zoom = target_zoom()
	_show_values()
	_walk(0.0)
	_place_view()


## The way from the first spawn to the one furthest from it, over plain floor
## (and crates).
func _find_path() -> Array[Vector2i]:
	var spawns := _level.get_spawn_points()
	var start: Vector2i = spawns[spawns.keys().min()]
	var came_from := { start: start }
	var queue: Array[Vector2i] = [start]
	var last := start
	while not queue.is_empty():
		var cell: Vector2i = queue.pop_front()
		if cell in spawns.values():
			last = cell  # (found nearest first: ends as the furthest)
		for step: Vector2i in [Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT, Vector2i.UP]:
			var next := cell + step
			if not came_from.has(next) and _can_walk(next):
				came_from[next] = cell
				queue.append(next)
	var path: Array[Vector2i] = [last]
	while path[0] != start:
		path.push_front(came_from[path[0]])
	return path


func _can_walk(cell: Vector2i) -> bool:
	var floor_tile := _level.get_tile(cell, LevelData.Layer.FLOOR)
	return _level.is_in_bounds(cell) \
		and _level.get_tile(cell, LevelData.Layer.SOLID) in [LevelData.Tile.EMPTY, LevelData.Tile.SOFT_BLOCK] \
		and (floor_tile == LevelData.Tile.EMPTY or LevelData.is_spawn(floor_tile))


func _walk(delta: float) -> void:
	var length := _path.size() - 1
	if length < 1:
		return
	_walked = fmod(_walked + GameSettings.player_speed * delta, length * 2.0)
	var back := _walked >= length
	var at := length * 2.0 - _walked if back else _walked
	var from := mini(int(at), length - 1)
	var step := _path[from + 1] - _path[from]
	walker.position = Grid.grid_to_world(_path[from]).lerp(Grid.grid_to_world(_path[from + 1]), at - from)
	walker.look(-step if back else step)


# =============================================================================
# THE VIEW - as GameCamera has it in a round
# =============================================================================

func _view_size() -> Vector2:
	return get_viewport().get_visible_rect().size


## The zoom this level's shown at in a round with one player on the screen.
func target_zoom() -> float:
	var whole := GameCamera.fit_zoom(arena.get_pixel_size(), _view_size(), TOP)
	return GameCamera.following_zoom(true) if _level.extra_large else maxf(whole, GameCamera.chosen_zoom())


## The whole level is on the screen at the zoom set.
func shows_whole() -> bool:
	return target_zoom() <= GameCamera.fit_zoom(arena.get_pixel_size(), _view_size(), TOP)


func _place_view() -> void:
	var arena_size := arena.get_pixel_size()
	var view_size := _view_size()
	var center := GameCamera.whole_center(arena_size, view_size, TOP)
	if _shown_zoom > GameCamera.fit_zoom(arena_size, view_size, TOP):
		var side := GameCamera.touch_side_room() if Platform.is_mobile() else 0.0
		center = GameCamera.camera_center(walker.position, arena_size, view_size, _shown_zoom, TOP, side)
	_world.transform = Transform2D(0.0, Vector2.ONE * _shown_zoom, 0.0, view_size * 0.5 - center * _shown_zoom)


# =============================================================================
# CHANGING THE ZOOM
# =============================================================================

func set_zoom(percent: float) -> void:
	GameSettings.arena_zoom = clampi(roundi(snappedf(percent, SLIDER_STEP)),
		GameSettings.ARENA_ZOOM_WHOLE, GameSettings.ARENA_ZOOM_MAX)
	_show_values()


## One step closer - from a zoom at which this level's whole anyway, straight
## to the first that shows it bigger.
func zoom_in() -> void:
	var now := floorf(target_zoom() * 100.0 / SLIDER_STEP) * SLIDER_STEP
	set_zoom(maxf(GameSettings.arena_zoom, now) + STEP)


func zoom_out() -> void:
	set_zoom(GameSettings.arena_zoom - STEP)


func close() -> void:
	closed.emit()
	queue_free()


## Before the menu underneath sees any of it.
func _input(event: InputEvent) -> void:
	var used := true
	if event.is_action_pressed("ui_cancel"):
		close.call_deferred()
	elif event.is_action_pressed("ui_tab_next") or _is_key(event, [KEY_EQUAL, KEY_PLUS, KEY_KP_ADD]):
		zoom_in()
	elif event.is_action_pressed("ui_tab_previous") or _is_key(event, [KEY_MINUS, KEY_KP_SUBTRACT]):
		zoom_out()
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_UP:
		zoom_in()
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
		zoom_out()
	else:
		used = _pinch(event)
	if used:
		get_viewport().set_input_as_handled()


static func _is_key(event: InputEvent, keys: Array) -> bool:
	return event is InputEventKey and event.pressed and (event as InputEventKey).keycode in keys


## Two fingers moving apart or together. Returns whether it was that.
func _pinch(event: InputEvent) -> bool:
	if event is InputEventScreenTouch:
		var touch := event as InputEventScreenTouch
		if touch.pressed:
			_fingers[touch.index] = touch.position
		else:
			_fingers.erase(touch.index)
		_pinch_from = _finger_gap()
		_pinch_zoom = target_zoom() * 100.0
	elif event is InputEventScreenDrag and _fingers.has((event as InputEventScreenDrag).index):
		_fingers[(event as InputEventScreenDrag).index] = (event as InputEventScreenDrag).position
		if _pinch_from > 0.0:
			set_zoom(_pinch_zoom * _finger_gap() / _pinch_from)
			return true
	return false


## How far apart the two fingers are (0: not two).
func _finger_gap() -> float:
	if _fingers.size() != 2:
		return 0.0
	var at := _fingers.values()
	return (at[0] as Vector2).distance_to(at[1])


# =============================================================================
# THE PANEL
# =============================================================================

func _build_panel() -> void:
	var layer := CanvasLayer.new()
	layer.layer = LAYER + 2
	add_child(layer)
	var room := MarginContainer.new()
	room.set_anchors_preset(Control.PRESET_FULL_RECT)
	room.add_theme_constant_override("margin_bottom", 4 if Platform.is_mobile() else 12)
	layer.add_child(room)
	var panel := PanelContainer.new()
	panel.theme_type_variation = &"Card"
	panel.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	panel.size_flags_vertical = Control.SIZE_SHRINK_END
	panel.self_modulate.a = 0.7 if Platform.is_mobile() else 0.88
	room.add_child(panel)
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 2 if Platform.is_mobile() else 6)
	panel.add_child(rows)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	rows.add_child(row)
	for i in LEVELS.size():
		var info := LevelLibrary.level_info(LEVELS[i])
		_levels.add_item(tr("%s arena (%d x %d)") % [tr(LevelLibrary.SIZE_NAMES[info["size"]]), info["width"], info["height"]])
	_levels.item_selected.connect(show_level)
	row.add_child(_levels)
	row.add_child(_make_step_button("ZoomOut", "-", zoom_out))
	_slider.min_value = GameSettings.ARENA_ZOOM_WHOLE
	_slider.max_value = GameSettings.ARENA_ZOOM_MAX
	_slider.step = SLIDER_STEP
	_slider.custom_minimum_size.x = 220
	_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_slider.value_changed.connect(set_zoom)
	row.add_child(_slider)
	row.add_child(_make_step_button("ZoomIn", "+", zoom_in))
	_percent.custom_minimum_size.x = 64
	_percent.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(_percent)
	_done.text = "Done"
	_done.theme_type_variation = &"PrimaryButton"
	_done.custom_minimum_size.x = 120
	_done.pressed.connect(close)
	row.add_child(_done)

	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	rows.add_child(_status)
	if Platform.is_mobile():  # (little room, and hardly ever a shared screen)
		return
	var hint := Label.new()
	hint.theme_type_variation = &"MutedLabel"
	hint.text = "Players sharing a screen always see the whole arena."
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	rows.add_child(hint)


func _make_step_button(button_name: String, text: String, action: Callable) -> Button:
	var button := Button.new()
	button.name = button_name
	button.text = text
	button.custom_minimum_size.x = 52
	button.pressed.connect(action)
	return button


func _show_values() -> void:
	_slider.set_value_no_signal(GameSettings.arena_zoom)
	_percent.text = "%d%%" % GameSettings.arena_zoom
	_status.text = "The whole arena is on the screen" if shows_whole() \
		else "Part of the arena is on the screen - the view follows you"
