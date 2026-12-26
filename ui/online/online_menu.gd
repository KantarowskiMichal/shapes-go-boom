extends Control
## Online Play: host a party, or join one - by address, or picked from those
## found on this machine's networks (see LanDiscovery). Then the Players
## screen (in party mode) is where everyone sets up their players.
##
## Hosting needs the port (UDP) forwarded on the router, or a tunnel/VPN that
## carries UDP (playit.gg, Tailscale...). Joining takes "host", "host:port"
## or "[ipv6]:port".

@onready var _port_spin: SpinBox = %PortSpin
@onready var _host_button: Button = %HostButton
@onready var _address_edit: LineEdit = %AddressEdit
@onready var _join_button: Button = %JoinButton
@onready var _status: Label = %Status
@onready var _back_button: Button = %BackButton
@onready var _found_none: Label = %FoundNone
@onready var _found_list: VBoxContainer = %FoundList

var _discovery := LanDiscovery.new()


func _ready() -> void:
	_port_spin.value = GameSettings.online_port
	_address_edit.text = GameSettings.online_address
	_host_button.pressed.connect(_on_host_pressed)
	_join_button.pressed.connect(_on_join_pressed)
	_address_edit.text_submitted.connect(func(_text: String) -> void: _on_join_pressed())
	_back_button.pressed.connect(_on_back_pressed)
	if Platform.is_phone():  # (it wouldn't all fit)
		(%HostHint as Label).hide()
		(%JoinHint as Label).hide()
		($Center/Layout as VBoxContainer).add_theme_constant_override("separation", 10)
	Net.state_changed.connect(_on_net_state_changed)
	Net.connection_ended.connect(_show_problem)
	_discovery.name = "Discovery"
	_discovery.also_ask.append(NetSession.parse_address(GameSettings.online_address).get("host", ""))
	_discovery.games_changed.connect(_show_found)
	add_child(_discovery)

	var message := SceneRouter.take_online_message()
	if message != "":
		_show_problem(message)
	else:
		_set_status("Host a lobby for your friends, or join theirs.")
	_host_button.grab_focus()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		_on_back_pressed()


func _on_host_pressed() -> void:
	var port := int(_port_spin.value)
	var err := Net.host(port)
	if err != OK:
		_show_problem(tr("Could not host on port %d - is something else using it? (error %d)") % [port, err])
		return
	GameSettings.online_port = port
	GameSettings.save_settings()
	_set_status(tr("Opening the lobby on port %d...") % port)  # (the lobby once we're in - see _on_net_state_changed)
	_join_button.disabled = true
	_host_button.disabled = true


func _on_join_pressed() -> void:
	var address := _address_edit.text.strip_edges()
	if NetSession.parse_address(address).is_empty():
		_show_problem("Enter the host's address, e.g. 203.0.113.5 or 203.0.113.5:25565.")
		_address_edit.grab_focus()
		return
	if _join(address):
		GameSettings.online_address = address
		GameSettings.save_settings()


func _join(address: String) -> bool:
	var err := Net.join(address)
	if err != OK:
		_show_problem(tr("Could not connect to %s (error %d).") % [address, err])
		return false
	_set_status(tr("Connecting to %s...") % address)
	_join_button.disabled = true
	_host_button.disabled = true
	_show_found()
	return true


## Lists the lobbies found, a button each. Those still there keep their
## button (it may have the focus).
func _show_found() -> void:
	var buttons := {}
	for button: Button in _found_list.get_children():
		buttons[button.get_meta("id")] = button
	for game in _discovery.games:
		var button: Button = buttons.get(game["id"])
		buttons.erase(game["id"])
		if button == null:
			button = Button.new()
			button.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED  # (a player's name in it)
			button.set_meta("id", game["id"])
			button.pressed.connect(func() -> void: _join(button.get_meta("address")))
			_found_list.add_child(button)
		button.set_meta("address", game["address"])
		var problem := _why_not(game)
		var lobby_name: String = tr("%s's lobby") % game["name"] if game["name"] != "" else tr("Lobby")
		button.text = "%s   -   %s   -   %s" % [lobby_name, problem if problem != "" \
			else tr_n("%d player", "%d players", game["players"]) % game["players"], game["address"]]
		button.disabled = problem != "" or _host_button.disabled  # (that: connecting already)
	for button: Button in buttons.values():
		if button.has_focus():
			_host_button.grab_focus()
		_found_list.remove_child(button)
		button.queue_free()
	_found_none.visible = _discovery.games.is_empty()


## Why `game` can't be joined now - "" if it can.
func _why_not(game: Dictionary) -> String:
	if not Net.is_compatible(game["protocol"], game["version"]):
		return tr("another game version (%s)") % game["version"]
	if game["locked"]:
		return tr("playing a match")
	return tr("full") if game["players"] >= Lobby.MAX_PLAYERS else ""


func _on_net_state_changed() -> void:
	if Net.state == NetSession.State.JOINED:
		SceneRouter.goto_lobby()
	elif Net.state == NetSession.State.OFFLINE:
		_join_button.disabled = false
		_host_button.disabled = false
		_show_found()


func _on_back_pressed() -> void:
	Net.leave()  # stop trying to connect
	SceneRouter.goto_main_menu()


func _set_status(text: String) -> void:
	_status.text = text
	_status.remove_theme_color_override("font_color")


func _show_problem(text: String) -> void:
	_status.text = text
	_status.add_theme_color_override("font_color", Color(1, 0.55, 0.5))
	_join_button.disabled = false
	_host_button.disabled = false
	_show_found()
	Audio.play_ui(&"ui_error")
