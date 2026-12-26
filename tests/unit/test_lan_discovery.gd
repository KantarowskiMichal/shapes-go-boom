extends TestCase
## LanDiscovery: a party's server found by a machine looking for games.

const OnlineScene := preload("res://ui/online/online_menu.tscn")
const PORT := 25617


func _game(id := "abc") -> Dictionary:
	return { "id": id, "name": "Hosty", "port": PORT, "players": 2, "locked": false,
		"protocol": NetSession.PROTOCOL_VERSION, "version": "0.1.0" }


func _packed(game: Dictionary) -> PackedByteArray:
	return (LanDiscovery.MAGIC + LanDiscovery.GAME + JSON.stringify(game)).to_utf8_buffer()


## One that only hears what the test gives it.
func _looking() -> LanDiscovery:
	var discovery: LanDiscovery = add_temp(LanDiscovery.new())
	discovery.set_process(false)
	return discovery


func test_a_server_is_found_and_forgotten() -> void:
	var server: GameServer = add_temp(GameServer.new())
	assert_eq(server.start(PORT), OK)
	var discovery: LanDiscovery = add_temp(LanDiscovery.new())
	var mine := func() -> Array:
		return discovery.games.filter(func(game: Dictionary) -> bool: return game["port"] == PORT)
	var deadline := Time.get_ticks_msec() + 5000
	while mine.call().is_empty() and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	assert_eq(mine.call().size(), 1, "found, once")
	if mine.call().is_empty():
		return
	var game: Dictionary = mine.call()[0]
	assert_eq(game["address"], "127.0.0.1:%d" % PORT, "the nearest way to it")
	assert_eq(game["version"], server.session.game_version())
	assert_false(game["locked"])
	server.stop(true)
	discovery.set_process(false)
	for found: Dictionary in discovery._heard.values():
		for address: String in found:
			found[address][1] -= LanDiscovery.FORGET_AFTER + 1.0
	discovery._update_games()
	assert_eq(mine.call(), [], "gone")


func test_a_game_on_wifi_and_tailscale_is_listed_once() -> void:
	var discovery := _looking()
	var data := _packed(_game())
	discovery._take(data, "100.101.1.2", 1, discovery._listener)
	assert_eq(discovery.games[0]["address"], "100.101.1.2:%d" % PORT, "on Tailscale alone")
	discovery._take(data, "192.168.1.20", 1, discovery._listener)
	assert_eq(discovery.games.size(), 1)
	assert_eq(discovery.games[0]["address"], "192.168.1.20:%d" % PORT, "Wi-Fi is nearer")
	discovery._take(_packed(_game("other")), "100.101.1.3", 1, discovery._listener)
	assert_eq(discovery.games.size(), 2, "another one, only on Tailscale")


func test_nothing_from_the_internet_or_malformed() -> void:
	var discovery := _looking()
	discovery._take(_packed(_game()), "203.0.113.5", 1, discovery._listener)
	assert_eq(discovery.games, [], "not a private network")
	var bad: Array[PackedByteArray] = [PackedByteArray(), "SGB1!".to_utf8_buffer(), "SGB1!{nope".to_utf8_buffer(),
		"SGB1![]".to_utf8_buffer(), PackedByteArray([0, 255, 3])]
	for change: Dictionary in [{ "port": 0 }, { "port": "1" }, { "name": 3 }, { "locked": 1 }, { "id": "" }, { "name": "x".repeat(2000) }]:
		bad.append(_packed(_game().merged(change, true)))
	for data in bad:
		assert_eq(LanDiscovery.parse_game(data), {}, data.get_string_from_ascii().left(60))


func test_private_addresses() -> void:
	for address: String in ["10.0.0.4", "172.16.0.1", "192.168.1.5", "169.254.3.4", "100.64.0.1", "127.0.0.1"]:
		assert_true(LanDiscovery.is_private(address), address)
	for address: String in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "192.169.1.1", "fe80::1", "example.com", ""]:
		assert_false(LanDiscovery.is_private(address), address)
	assert_eq(LanDiscovery.own_addresses(["127.0.0.1", "::1", "192.168.1.5", "100.70.1.2", "8.8.8.8"]),
		["192.168.1.5", "100.70.1.2"])


func test_tailscales_machines() -> void:
	var status := JSON.stringify({ "Self": { "TailscaleIPs": ["100.70.0.1"] }, "Peer": {
		"a": { "Online": true, "TailscaleIPs": ["100.70.0.2", "fd7a:115c::2"] },
		"b": { "Online": false, "TailscaleIPs": ["100.70.0.3"] }, "c": { "Online": true, "TailscaleIPs": null } } })
	assert_eq(LanDiscovery.parse_tailscale(status), ["100.70.0.2"], "those online, not us")
	assert_eq(LanDiscovery.parse_tailscale("not running"), [])
	assert_eq(LanDiscovery.parse_tailscale('{"Peer": null}'), [])


func test_the_online_screen_lists_them() -> void:
	var menu: Control = add_temp(OnlineScene.instantiate())
	menu._discovery.set_process(false)
	menu._discovery._heard.clear()
	menu._discovery._update_games()
	var version := Net.game_version()
	menu._discovery._take(_packed(_game().merged({ "version": version }, true)), "192.168.1.20", 1, menu._discovery._listener)
	var button: Button = menu._found_list.get_child(0)
	assert_false(button.disabled)
	assert_true(button.text.contains("Hosty") and button.text.contains("192.168.1.20"), button.text)
	assert_false(menu._found_none.visible)
	menu._discovery._take(_packed(_game().merged({ "version": version, "locked": true }, true)), "192.168.1.20", 1,
		menu._discovery._listener)
	assert_eq(menu._found_list.get_child(0), button, "the same button")
	assert_true(button.disabled, "playing a match")
	menu._discovery._take(_packed(_game().merged({ "version": "9.9" }, true)), "192.168.1.20", 1, menu._discovery._listener)
	assert_true(button.disabled, "another version")
	menu._discovery._heard.clear()
	menu._discovery._update_games()
	assert_eq(menu._found_list.get_child_count(), 0)
	assert_true(menu._found_none.visible)
