extends TestCase
## The player's own arena zoom (GameSettings.arena_zoom): what the camera
## does with it, what it adds for what's off the screen, and its preview.

const GameScene := preload("res://game/game.tscn")
const SettingsScene := preload("res://ui/settings_menu/settings_menu.tscn")
const CLASSIC := "res://levels/classic.json"
const EXPANSE := "res://levels/expanse.json"


func _start(path := CLASSIC, own_machines := true) -> Game:
	GameSettings.custom_level_path = path
	var game: Game = GameScene.instantiate()
	add_temp(game)
	if own_machines:
		game.players[1].peer = 2
	game.camera.fit()
	return game


# --- The camera ----------------------------------------------------------------------

func test_the_whole_arena_by_default() -> void:
	var game := _start()
	assert_false(game.camera.follows_players())
	assert_true(game.camera.zoom.x <= 1.0)


func test_zoomed_in_the_camera_follows_the_player() -> void:
	GameSettings.arena_zoom = 180
	var game := _start()
	assert_true(game.camera.follows_players())
	assert_almost_eq(game.camera.zoom.x, 1.8)
	game.players[0].position = game._arena.get_pixel_size() * 0.5
	game.camera._process(0.016)
	assert_eq(game.camera.position, GameCamera.camera_center(game.players[0].position,
		game._arena.get_pixel_size(), game.get_viewport_rect().size, 1.8, game._hud_top()))


func test_an_arena_that_fits_at_the_zoom_shows_whole() -> void:
	GameSettings.arena_zoom = 45
	var game := _start()
	assert_false(game.camera.follows_players())
	assert_true(game.camera.zoom.x > 0.45, "as big as it fits")


func test_players_sharing_a_screen_see_the_whole_arena() -> void:
	GameSettings.arena_zoom = 180
	var game := _start(CLASSIC, false)
	assert_false(game.camera.follows_players())
	assert_true(game.camera.zoom.x <= 1.0)


func test_extra_large_levels_are_never_smaller_than_full_size() -> void:
	GameSettings.arena_zoom = 60
	assert_eq(_start(EXPANSE).camera.zoom.x, 1.0)
	GameSettings.arena_zoom = 150
	var game := _start(EXPANSE)
	assert_eq(game.camera.zoom.x, 1.5)
	assert_false(game.camera.zoomed_in(), "others don't see it whole either")


func test_going_back_to_the_whole_arena_mid_round() -> void:
	GameSettings.arena_zoom = 180
	var game := _start()
	game.camera._process(0.016)
	GameSettings.arena_zoom = GameSettings.ARENA_ZOOM_WHOLE
	game.camera._process(0.016)
	assert_true(game.camera.zoom.x <= 1.0)
	assert_null(game.camera.followed)


func test_touch_controls_leave_room_past_the_sides() -> void:
	var at := GameCamera.camera_center(Vector2.ZERO, Vector2(4000, 3000), Vector2(1280, 720), 2.0, 0.0, 200.0)
	assert_eq(at, Vector2(320 - 100, 180))
	at = GameCamera.camera_center(Vector2(4000, 3000), Vector2(4000, 3000), Vector2(1280, 720), 2.0, 0.0, 200.0)
	assert_eq(at, Vector2(4000 - 320 + 100, 3000 - 180))


# --- What's off the screen ----------------------------------------------------------

func test_arrows_point_to_players_off_the_screen() -> void:
	GameSettings.arena_zoom = 200
	var game := _start()
	var radar: RadarHud = game.get_node("RadarHud")
	game.players[0].position = Grid.grid_to_world(Vector2i(1, 1))
	game.players[1].position = Grid.grid_to_world(Vector2i(11, 9))
	game.camera._process(0.016)
	game.camera.force_update_scroll()
	assert_eq(radar.arrows().size(), 1)
	game._arena.visions.darkness = 1.0
	assert_true(radar.arrows().is_empty(), "not on a dark screen")
	game._arena.visions.darkness = 0.0
	GameSettings.arena_zoom = GameSettings.ARENA_ZOOM_WHOLE
	game.camera._process(0.016)
	game.camera.force_update_scroll()
	assert_true(radar.arrows().is_empty(), "everyone's on the screen")


func test_only_bombs_off_the_screen_warn() -> void:
	GameSettings.arena_zoom = 200
	var game := _start()
	game.players[0].position = Grid.grid_to_world(Vector2i(1, 1))
	game.camera._process(0.016)
	game.camera.force_update_scroll()
	var warning := game._arena.blast_warning
	game._arena.place_bomb(Vector2i(1, 1), 1)
	assert_true(warning.tints().is_empty(), "on the screen")
	game._arena.place_bomb(Vector2i(11, 9), 1)
	assert_true(warning.tints().has(Vector2i(11, 9)))
	assert_false(warning.tints().has(Vector2i(1, 1)))
	GameSettings.bomb_blast_warning = GameSettings.BlastWarning.OFF
	assert_true(warning.tints().is_empty(), "switched off for the match")


# --- The preview ---------------------------------------------------------------------

func _open_preview() -> ZoomPreview:
	SceneRouter._settings_request = { "menu": SettingsCatalog.USER, "return_to": SceneRouter.MAIN_MENU }
	var menu: Control = add_temp(SettingsScene.instantiate())
	menu.show_tab(2)
	return menu.open_zoom_preview()


func test_the_preview_changes_the_setting() -> void:
	var preview := _open_preview()
	var menu: Control = preview.get_parent()
	assert_false((menu.get_node("Margin") as Control).visible)
	preview.set_zoom(120)
	assert_eq(GameSettings.arena_zoom, 120)
	assert_false(preview.shows_whole())
	preview.zoom_out()
	assert_eq(GameSettings.arena_zoom, 110)
	preview.close()
	assert_true((menu.get_node("Margin") as Control).visible)
	assert_eq((menu.get_option("arena_zoom") as HSlider).value, 110.0, "the settings show it")


func test_the_first_step_closer_is_seen_at_once() -> void:
	var preview := _open_preview()
	for i in ZoomPreview.LEVELS.size():
		GameSettings.arena_zoom = GameSettings.ARENA_ZOOM_WHOLE
		preview.show_level(i)
		var before := preview.target_zoom()
		preview.zoom_in()
		assert_true(preview.target_zoom() > before, ZoomPreview.LEVELS[i])


func test_the_preview_walks_across_every_level() -> void:
	var preview := _open_preview()
	for i in ZoomPreview.LEVELS.size():
		preview.show_level(i)
		assert_true(preview._path.size() > 10, "%s: %d" % [ZoomPreview.LEVELS[i], preview._path.size()])
		for frame in 40:
			preview._process(0.3)
			var cell := Grid.world_to_grid(preview.walker.position)
			assert_true(cell in preview._path)


func test_two_fingers_zoom() -> void:
	var preview := _open_preview()
	preview.set_zoom(100)
	for i in 2:
		var touch := InputEventScreenTouch.new()
		touch.index = i
		touch.pressed = true
		touch.position = Vector2(400 + 200 * i, 300)
		preview._pinch(touch)
	var drag := InputEventScreenDrag.new()
	drag.index = 1
	drag.position = Vector2(700, 300)
	assert_true(preview._pinch(drag))
	assert_eq(GameSettings.arena_zoom, 150)
