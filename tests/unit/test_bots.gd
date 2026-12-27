extends TestCase
## Bots: in the lobby, what they see coming (BotSight), what they do about
## it (BotBrain), and in a round - offline and on a server.

const TMP_PATH := "user://test_tmp_bots_lobby.cfg"
const ArenaScene := preload("res://game/arena/arena.tscn")
const PlayerScene := preload("res://game/player/player.tscn")
const GameScene := preload("res://game/game.tscn")
const LobbyScene := preload("res://ui/lobby/lobby.tscn")
const TICK := 1.0 / 60.0
const PORT := 25687

var arena: Arena
var sight: BotSight


func after_each() -> void:
	if FileAccess.file_exists(TMP_PATH):
		DirAccess.remove_absolute(TMP_PATH)


func _arena(rows: Array[String]) -> void:
	arena = add_temp(ArenaScene.instantiate())
	arena.build(level_from_rows(rows))
	sight = BotSight.new(arena)


func _bot(cell: Vector2i, id := 1, skill := Bots.HARD) -> BotBrain:
	var player: Player = PlayerScene.instantiate()
	player.arena = arena
	player.player_id = id
	player.device = skill
	player.peer = Bots.peer_of(id - 1)
	add_temp(player)
	player.set_process(false)
	player.spawn_at(cell)
	arena.register_player(player)
	player.bomb_placed.connect(func(at: Vector2i) -> void:
		arena.place_player_bomb(player, at)
		player.increment_bomb_count())
	var brain := BotBrain.new()
	brain.setup(player, sight)
	add_temp(brain)
	brain.set_process(false)
	return brain


## Player and brain, a tick at a time (the arena's own clock doesn't run).
func _play(brain: BotBrain, ticks: int) -> void:
	for i in ticks:
		brain.player._process(TICK)
		brain._process(TICK)


## Plays till it stands on `cell` (the arena doesn't run: nothing's picked
## up) - false if it isn't there in `ticks`, or was on `never` first.
func _gets_to(brain: BotBrain, cell: Vector2i, ticks: int, never := Vector2i(-1, -1)) -> bool:
	for i in ticks:
		_play(brain, 1)
		if brain.player.grid_pos == cell:
			return true
		if brain.player.grid_pos == never:
			return false
	return false


# --- The lobby ----------------------------------------------------------------------

func test_a_person_and_bots_can_start() -> void:
	Lobby.remove_player(1)
	assert_true(Lobby.add_bot())
	assert_true(Lobby.add_bot())
	assert_eq(Lobby.players[1]["device"], Lobby.players[2]["device"], "both as good")
	assert_ne(Lobby.players[1]["name"], Lobby.players[2]["name"])
	assert_ne(Lobby.players[1]["model"], Lobby.players[2]["model"])
	assert_eq(Lobby.players_without_device(), [] as Array[int])
	assert_true(Lobby.can_start())
	assert_true(Lobby.each_on_own_machine(), "one screen, one person: extra large levels too")


func test_bots_alone_cant_start() -> void:
	Lobby.players.clear()
	Lobby.add_bot()
	Lobby.add_bot()
	assert_false(Lobby.can_start())


func test_the_lobby_takes_no_more_than_eight() -> void:
	for i in 6:
		assert_true(Lobby.add_bot())
	assert_false(Lobby.add_bot())
	assert_eq(Lobby.player_count(), 8)


func test_bots_are_remembered() -> void:
	Lobby.add_bot(Bots.HARD)
	Lobby.add_bot(Bots.HARD)
	var outfit: Dictionary = Lobby.players[2]["outfit"].duplicate()
	Lobby.save_lobby(TMP_PATH)
	Lobby.reset_to_default()
	Lobby.load_lobby(TMP_PATH)
	assert_eq(Lobby.player_count(), 4)
	assert_eq(Lobby.players[3]["device"], Bots.HARD)
	assert_eq(Lobby.players[2]["outfit"], outfit)
	assert_true(Lobby.players[2]["name"].begins_with("Bot"))


func test_a_changed_character_leaves_a_bots_name_alone() -> void:
	Lobby.add_bot()
	var bot_name: String = Lobby.players[2]["name"]
	Characters.create("Mike")
	assert_eq(Lobby.players[2]["name"], bot_name)


func test_the_lobby_screen_adds_a_bot() -> void:
	var screen: Control = add_temp(LobbyScene.instantiate())
	screen.get_node("%AddBotButton").pressed.emit()
	await get_tree().process_frame
	await get_tree().process_frame
	assert_eq(Lobby.player_count(), 3)
	assert_true(Lobby.is_bot(2))
	assert_eq(screen.get_node("%PlayerList").get_child_count(), 3)


# --- What they see ------------------------------------------------------------------

func test_a_bomb_goes_off_early_in_anothers_fire() -> void:
	_arena(["#######", "#.....#", "#.....#", "#######"])
	arena.place_bomb(Vector2i(1, 1), 2, Color.RED, 1.0)
	arena.place_bomb(Vector2i(3, 1), 2, Color.RED, 3.0)
	sight.look(0.0)
	var late: Dictionary = sight.bombs.filter(func(bomb: Dictionary) -> bool: return bomb["cell"].x == 3)[0]
	assert_almost_eq(late["left"], 1.0, 0.05)
	assert_almost_eq(late["own_left"], 3.0, 0.05)


func test_fire_reaches_past_a_crate_an_earlier_bomb_breaks() -> void:
	_arena(["########", "#..s...#", "########"])
	arena.place_bomb(Vector2i(2, 1), 1, Color.RED, 0.5)
	arena.place_bomb(Vector2i(5, 1), 3, Color.RED, 3.0)
	sight.look(0.0)
	var late: Dictionary = sight.bombs.filter(func(bomb: Dictionary) -> bool: return bomb["cell"].x == 5)[0]
	assert_true(Vector2i(2, 1) in late["cells"])


func test_a_bomb_on_a_belt_goes_off_where_it_takes_it() -> void:
	_arena(["########", "#>>>...#", "########"])
	arena.place_bomb(Vector2i(1, 1), 1, Color.RED, 3.0)
	sight.look(0.0)
	assert_eq(sight.bombs[0]["cell"], Vector2i(4, 1))


# --- What they do -------------------------------------------------------------------

func test_every_skill_gets_out_of_a_bombs_way() -> void:
	for skill in Bots.DEVICES:
		_arena(["#######", "#.....#", "#.###.#", "#.....#", "#######"])
		var brain := _bot(Vector2i(2, 1), 1, skill)
		arena.place_bomb(Vector2i(2, 1), 3, Color.RED, 3.0, &"bomb_place", 1)  # (its own: noticed at once)
		_play(brain, 150)  # (its fuse hasn't burnt: only the bot's clock ran)
		sight.look(1e6)
		assert_false(brain.player.grid_pos in sight.bombs[0]["cells"], "%s stood at %s" % [skill, brain.player.grid_pos])


func test_it_puts_no_bomb_down_where_it_couldnt_get_away() -> void:
	_arena(["#####", "#.s.#", "#####"])
	var brain := _bot(Vector2i(1, 1))
	_play(brain, 300)
	assert_true(arena.all_bombs().is_empty())
	assert_true(brain.player.is_alive)


func test_it_blows_up_a_crate_and_hides() -> void:
	_arena(["######", "#..s.#", "#.##.#", "#..###", "######"])
	var brain := _bot(Vector2i(1, 1))
	_play(brain, 200)
	assert_eq(arena.all_bombs().size(), 1)
	sight.look(1e6)
	assert_false(brain.player.grid_pos in sight.bombs[0]["cells"])


func test_it_fetches_a_pickup_but_no_curse() -> void:
	_arena(["########", "#......#", "########"])
	var brain := _bot(Vector2i(3, 1))
	arena.spawn_powerup(Vector2i(1, 1), Powerup.Type.CURSE_INVERT)
	arena.spawn_powerup(Vector2i(5, 1), Powerup.Type.SPEED)
	assert_true(_gets_to(brain, Vector2i(5, 1), 90, Vector2i(1, 1)))


func test_turned_round_controls_dont_stop_a_good_one() -> void:
	_arena(["########", "#......#", "########"])
	var brain := _bot(Vector2i(2, 1))
	brain.player.apply_curse(Player.CurseType.INVERT)
	arena.spawn_powerup(Vector2i(5, 1), Powerup.Type.SPEED)
	assert_true(_gets_to(brain, Vector2i(5, 1), 90))


func test_it_goes_through_a_teleporter() -> void:
	_arena(["#########", "#..A#A..#", "#########"])
	var brain := _bot(Vector2i(1, 1))
	arena.spawn_powerup(Vector2i(7, 1), Powerup.Type.SPEED)
	assert_true(_gets_to(brain, Vector2i(7, 1), 200))


func test_a_juggernaut_goes_through_crates() -> void:
	_arena(["########", "#..s...#", "########"])
	var brain := _bot(Vector2i(1, 1))
	brain.player.max_bombs = 0
	brain.player.add_blessing(Player.BlessingType.JUGGERNAUT, 20.0)
	assert_true(_gets_to(brain, Vector2i(3, 1), 120))


func test_a_sapper_defuses_anothers_bomb_but_not_its_own() -> void:
	for owner in [2, 1]:
		_arena(["#######", "#.....#", "#######"])
		var brain := _bot(Vector2i(1, 1))
		brain.player.max_bombs = 0
		brain.player.add_blessing(Player.BlessingType.SAPPER, 20.0)
		var bomb := arena.place_bomb(Vector2i(3, 1), 1, Color.RED, 30.0, &"bomb_place", owner)
		for i in 120:
			_play(brain, 1)
			arena._defuse_for_sappers()
		assert_eq(bomb.is_defused(), owner == 2)


func test_fire_doesnt_worry_it_in_a_force_field() -> void:
	_arena(["#####", "#...#", "#####"])
	var brain := _bot(Vector2i(2, 1))
	sight.look(0.0)
	var fires := {}
	BotSight.add_fire(fires, [Vector2i(2, 1)], 1.0)
	assert_false(brain._can_stay(brain.player, Vector2i(2, 1), 0.0, fires))
	brain.player.add_blessing(Player.BlessingType.FORCE_FIELD, 10.0)
	brain._note_powers(brain.player)
	assert_true(brain._can_stay(brain.player, Vector2i(2, 1), 0.0, fires))
	BotSight.add_fire(fires, [Vector2i(2, 1)], 1.0, true)
	assert_false(brain._can_stay(brain.player, Vector2i(2, 1), 0.0, fires), "a hole's a hole")


func test_it_kicks_a_bomb_at_someone() -> void:
	_arena(["############", "#..........#", "#.########.#", "############"])
	var brain := _bot(Vector2i(1, 1))
	_bot(Vector2i(10, 1), 2)
	brain.player.has_kick = true
	brain.player.max_bombs = 0
	arena.place_bomb(Vector2i(3, 1), 1, Color.RED, 1.9, &"bomb_place", 2)
	var kicked := false
	for i in 60:
		_play(brain, 1)
		kicked = kicked or arena.all_bombs().any(func(bomb: Bomb) -> bool: return bomb.slide_direction() == Vector2i.RIGHT)
	assert_true(kicked)


func test_it_throws_a_bomb_at_someone() -> void:
	_arena(["#########", "#.......#", "#.#####.#", "#.......#", "#########"])
	var brain := _bot(Vector2i(1, 1))
	_bot(Vector2i(5, 1), 2)
	brain.player.has_throw = true
	brain.player.bomb_range = 1
	var thrown := false
	for i in 90:
		_play(brain, 1)
		thrown = thrown or arena.all_bombs().any(func(bomb: Bomb) -> bool: return bomb.is_flying)
	assert_true(thrown)


func test_it_knows_where_arrows_and_launchers_take_a_bomb() -> void:
	_arena(["#######", "#..↓.L#", "#.....#", "#.....#", "#######"])
	sight.look(0.0)
	assert_eq(sight.where_it_goes_off(Vector2i(1, 1), Vector2i.RIGHT, 3.0), [Vector2i(3, 3), 3.0, false])
	assert_eq(sight.where_it_goes_off(Vector2i(1, 2), Vector2i.RIGHT, 3.0), [Vector2i(5, 2), 3.0, false])
	assert_true(sight.where_it_goes_off(Vector2i(4, 1), Vector2i.RIGHT, 3.0)[2], "shot off to who knows where")


func test_a_ghost_comes_down_on_free_floor() -> void:
	_arena(["###########", "#.####....#", "#.####....#", "###########"])
	var brain := _bot(Vector2i(1, 1))
	_bot(Vector2i(9, 1), 2)
	brain.player.add_blessing(Player.BlessingType.GHOST, 4.0)
	_play(brain, 300)
	assert_false(brain.player.is_ghost())
	assert_true(brain.player.is_alive)
	assert_true(brain.player.grid_pos.x >= 6, "through the wall, near the other")


func test_it_swaps_places_when_fires_coming() -> void:
	_arena(["#########", "#.......#", "#########"])
	var brain := _bot(Vector2i(2, 1))
	_bot(Vector2i(7, 1), 2)
	brain.player.facing_direction = Vector2i.RIGHT
	brain.player.items.take(Player.ItemType.SWAP)
	brain._fires = { Vector2i(2, 1): [Vector2(0.6, 1.1)] }
	assert_true(brain._save_itself(brain.player))
	brain._fires[Vector2i(7, 1)] = [Vector2(0.6, 1.1)]
	assert_false(brain._save_itself(brain.player), "no better there")


# --- In a round ---------------------------------------------------------------------

func test_a_bot_plays_in_a_local_round() -> void:
	GameSettings.round_countdown = false
	Lobby.remove_player(1)
	Lobby.add_bot(Bots.HARD)
	var game: Game = add_temp(GameScene.instantiate())
	var bot := game.players[1]
	assert_false(bot.is_local(), "nobody's screen follows it")
	assert_true(game.players[0].is_local())
	assert_false(game.players[0].controller.is_valid())
	var start := bot.position
	var deadline := Time.get_ticks_msec() + 5000
	while bot.position.distance_to(start) < 20.0 and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	assert_true(bot.position.distance_to(start) >= 20.0, "it's off")


func test_online_the_server_plays_the_hosts_bot() -> void:
	GameSettings.round_countdown = false
	var server: GameServer = add_temp(GameServer.new())
	var host := NetSession.new()
	add_temp(host)
	host.set_local_slots([{ "device": "kb_arrows", "model": 0, "name": "Host" },
		{ "device": Bots.EASY, "model": 1, "name": "Bot Fuse" }] as Array[Dictionary])
	var rounds := []
	host.round_received.connect(func(data: Dictionary) -> void: rounds.append(data))
	assert_eq(server.start(PORT, host.token), OK)
	host.join("127.0.0.1:%d" % PORT)
	assert_true(await _until(func() -> bool: return host.is_owner() and server.session.party.size() == 2))
	host.send_request("start_match", { "levels": ["res://levels/classic.json"], "wins": 1, "shuffle": false,
		"level_rules": true, "settings": {}, "custom": {} })
	assert_true(await _until(func() -> bool: return not rounds.is_empty()), "one person and a bot are enough")
	var bot := server.game.players[1]
	assert_true(bot.controller.is_valid(), "played there")
	assert_false(server.game.players[0].controller.is_valid())
	var shown: Game = GameScene.instantiate()
	shown.session = host
	shown.round_data = rounds[0]
	add_temp(shown)
	assert_false(shown.players[1].is_local(), "not the host's to steer")
	assert_false(shown.players[1].controller.is_valid(), "nor played twice")
	var start := bot.position
	assert_true(await _until(func() -> bool: return bot.position.distance_to(start) > 20.0), "it's off")
	assert_true(await _until(func() -> bool: return shown.players[1].position.distance_to(start) > 10.0), "and seen so")
	host.leave_now()
	server.stop(true)


func _until(condition: Callable, seconds := 5.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000)
	while not condition.call():
		if Time.get_ticks_msec() > deadline:
			return false
		await get_tree().process_frame
	return true
