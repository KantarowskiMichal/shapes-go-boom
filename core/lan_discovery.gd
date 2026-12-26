class_name LanDiscovery
extends Node
## Finding games on the networks this machine is on - Wi-Fi, a cable, a VPN -
## without typing an address. A party's server has one that says it's there
## (`about` set - see GameServer), the Online screen one that looks (`games`).
##
## Both talk every SEND_INTERVAL: the server says what game it has, the one
## looking asks, and a server answers whoever asks. Either way round is
## enough, so it's found as long as one of the two has no firewall in the
## way (PORTS, UDP). Each message goes:
## - to everyone on each network (a broadcast from each of our addresses);
## - to each machine on our Tailscale network: broadcasts don't go through
##   Tailscale, so we ask it who's there (see _ask_tailscale). A phone can't
##   ask, but hears from machines that can;
## - looking, also to each address around ours now and then (SWEEP_INTERVAL):
##   a firewall lets an answer in only from an address we wrote to, and some
##   VPNs and Wi-Fi networks don't pass broadcasts on;
## - looking, also to the games found so far and to `also_ask`.
##
## Only machines on private networks are answered or listened to: a game
## isn't shown to the internet, even with these ports open to it.
## A game is where its message came from, so an address needs no guessing;
## one reached in several ways (Wi-Fi and Tailscale) is listed once, at its
## nearest address.

## The games found changed (looking).
signal games_changed

## Listens on the first one free (several games may run on a machine); sends
## to all of them.
const PORTS: Array[int] = [25564, 25563, 25562]
const SEND_INTERVAL := 2.0
const SWEEP_INTERVAL := 10.0
## Addresses of a sweep written to each frame.
const SWEEP_PER_FRAME := 32
## A game not heard of for this long (s) is gone.
const FORGET_AFTER := 7.0
const TAILSCALE_INTERVAL := 30.0
## What every message starts with, then what it is.
const MAGIC := "SGB1"
const ASK := "?"
const GAME := "!"
const MAX_MESSAGE_BYTES := 1024
const MAX_GAMES := 32
## Messages read a frame at most, from each socket.
const MAX_READ := 64

const _TAILSCALE_PATHS: Array[String] = [
	"/usr/bin/tailscale", "/usr/local/bin/tailscale", "/usr/sbin/tailscale", "/opt/homebrew/bin/tailscale",
	"/run/current-system/sw/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
	"C:/Program Files/Tailscale/tailscale.exe",
]

## The server's: returns what to say about its game - "name", "port",
## "players", "locked", "protocol", "version". Not set: looking for games.
var about := Callable()
## Looking: the games there are - what `about` says of each, and its "id" and
## "address" (to join it at: "host:port").
var games: Array[Dictionary] = []
## Looking: more addresses (no ports) to ask at.
var also_ask: Array[String] = []

var _id := ""
## Listens on one of PORTS (closed if they're all taken), and sends to
## single addresses.
var _listener := PacketPeerUDP.new()
## A socket on each of our addresses: a broadcast goes out on its network.
var _senders: Dictionary = {}  # address -> PacketPeerUDP
## Looking: id -> { address -> [what it says, when (s)] }
var _heard: Dictionary = {}
var _send_in := 0.0
var _sweep_in := 0.0
var _to_sweep: Array[String] = []
var _tailscale_in := 0.0
var _tailscale_machines: Array[String] = []
var _tailscale_thread: Thread = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS  # (a paused game is still there)
	Platform.hear_broadcasts(true)
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	_id = "%08x%08x" % [rng.randi(), rng.randi()]
	for port in PORTS:
		if _listener.bind(port, "0.0.0.0") == OK:
			break
	if not _listener.is_bound():
		_listener.bind(0, "0.0.0.0")  # (can still ask, and be answered)


func _exit_tree() -> void:
	Platform.hear_broadcasts(false)
	_listener.close()
	for sender: PacketPeerUDP in _senders.values():
		sender.close()
	_senders.clear()
	if _tailscale_thread:
		_tailscale_thread.wait_to_finish()
		_tailscale_thread = null


func _process(delta: float) -> void:
	_read(_listener)
	for sender: PacketPeerUDP in _senders.values():
		_read(sender)
	_ask_tailscale(delta)
	_send_in -= delta
	if _send_in <= 0.0:
		_send_in = SEND_INTERVAL
		_open_senders()
		_send_to_all()
		_update_games()
	if not is_server():
		_sweep(delta)


func is_server() -> bool:
	return about.is_valid()


# =============================================================================
# SENDING
# =============================================================================

## A socket for each address we have now (networks come and go).
func _open_senders() -> void:
	var own := own_addresses(IP.get_local_addresses())
	for address: String in _senders.keys():
		if address not in own:
			(_senders[address] as PacketPeerUDP).close()
			_senders.erase(address)
	for address in own:
		if _senders.has(address):
			continue
		var sender := PacketPeerUDP.new()
		if sender.bind(0, address) == OK:
			sender.set_broadcast_enabled(true)
			_senders[address] = sender


func _send_to_all() -> void:
	var message := _message()
	for address: String in _senders:
		if not is_tailscale(address):
			_send(_senders[address], "255.255.255.255", message)
			_send(_senders[address], _network_of(address) + "255", message)
	var single := { "127.0.0.1": true }
	for address in _tailscale_machines:
		single[address] = true
	if not is_server():
		for address in also_ask:
			if is_private(address):
				single[address] = true
		for found: Dictionary in _heard.values():
			for address: String in found:
				single[address] = true
	for address: String in single:
		_send(_listener, address, message)


func _send(socket: PacketPeerUDP, address: String, message: PackedByteArray, ports := PORTS) -> void:
	for port in ports:
		if socket.set_dest_address(address, port) == OK:
			socket.put_packet(message)  # (no way there: never mind)


## Looking: asks each address around ours, a few a frame.
func _sweep(delta: float) -> void:
	_sweep_in -= delta
	if _sweep_in <= 0.0:
		_sweep_in = SWEEP_INTERVAL
		_to_sweep.clear()
		for address: String in _senders:
			if not is_tailscale(address):
				for i in range(1, 255):
					_to_sweep.append(_network_of(address) + str(i))
	var message := _message()
	for i in mini(SWEEP_PER_FRAME, _to_sweep.size()):
		_send(_listener, _to_sweep.pop_back(), message, [PORTS[0]] as Array[int])


func _message() -> PackedByteArray:
	if not is_server():
		return (MAGIC + ASK).to_utf8_buffer()
	var says: Dictionary = about.call()
	says["id"] = _id
	return (MAGIC + GAME + JSON.stringify(says)).to_utf8_buffer()


# =============================================================================
# HEARING
# =============================================================================

func _read(socket: PacketPeerUDP) -> void:
	for i in MAX_READ:
		if socket.get_available_packet_count() <= 0:
			return
		var data := socket.get_packet()
		_take(data, socket.get_packet_ip().trim_prefix("::ffff:"), socket.get_packet_port(), socket)


## `data` came from `address`: the server answers a question, the one looking
## notes a game.
func _take(data: PackedByteArray, address: String, port: int, socket: PacketPeerUDP) -> void:
	if not is_private(address):
		return
	if is_server():
		if data == (MAGIC + ASK).to_utf8_buffer() and socket.set_dest_address(address, port) == OK:
			socket.put_packet(_message())
		return
	var game := parse_game(data)
	if game.is_empty() or (_heard.size() >= MAX_GAMES and not _heard.has(game["id"])):
		return
	if not _heard.has(game["id"]):
		_heard[game["id"]] = {}
	_heard[game["id"]][address] = [game, _now()]
	_update_games()


## The game `data` tells of (see about) - {} if it's anything else.
static func parse_game(data: PackedByteArray) -> Dictionary:
	var start := (MAGIC + GAME).to_utf8_buffer()
	if data.size() > MAX_MESSAGE_BYTES or data.slice(0, start.size()) != start:
		return {}
	var json := JSON.new()  # (parse_string would print an error for a bad one)
	if json.parse(data.slice(start.size()).get_string_from_utf8()) != OK or not json.data is Dictionary:
		return {}
	var says: Dictionary = json.data
	for key: String in ["id", "name", "version"]:
		if not says.get(key) is String:
			return {}
	for key: String in ["port", "players", "protocol"]:
		if not says.get(key) is float:  # (all JSON numbers are)
			return {}
	if says["id"] == "" or says["port"] < 1 or says["port"] > 65535 or not says.get("locked") is bool:
		return {}
	return { "id": says["id"].left(32), "name": Lobby.clean_name(says["name"]), "version": says["version"].left(16),
		"port": int(says["port"]), "players": clampi(int(says["players"]), 0, Lobby.MAX_PLAYERS),
		"protocol": int(says["protocol"]), "locked": says["locked"] }


## Forgets the games not heard of lately, and lists the rest.
func _update_games() -> void:
	var listed: Array[Dictionary] = []
	for id: String in _heard.keys():
		var found: Dictionary = _heard[id]
		for address: String in found.keys():
			if _now() - found[address][1] > FORGET_AFTER:
				found.erase(address)
		if found.is_empty():
			_heard.erase(id)
			continue
		var addresses := found.keys()
		addresses.sort_custom(func(a: String, b: String) -> bool:
			return [_distance(a), a] < [_distance(b), b])
		var game: Dictionary = found[addresses[0]][0].duplicate()
		game["address"] = "%s:%d" % [addresses[0], game["port"]]
		listed.append(game)
	if listed != games:
		games = listed
		games_changed.emit()


static func _now() -> float:
	return Time.get_ticks_msec() / 1000.0


# =============================================================================
# ADDRESSES
# =============================================================================

## Of all this machine's addresses, those (IPv4) to look for games from.
static func own_addresses(all: PackedStringArray) -> Array[String]:
	var own: Array[String] = []
	for address in all:
		if is_private(address) and not address.begins_with("127.") and address not in own:
			own.append(address)
	return own


## An IPv4 address of a home network, a VPN or this machine - not the
## internet's.
static func is_private(address: String) -> bool:
	if not address.is_valid_ip_address() or ":" in address:
		return false
	var parts := address.split(".")
	var a := parts[0].to_int()
	var b := parts[1].to_int()
	return a == 10 or a == 127 or (a == 172 and b >= 16 and b < 32) or (a == 192 and b == 168) \
		or (a == 169 and b == 254) or is_tailscale(address)


## In the range Tailscale gives its machines addresses from (100.64.0.0/10).
static func is_tailscale(address: String) -> bool:
	var parts := address.split(".")
	return parts.size() == 4 and parts[0] == "100" and parts[1].to_int() >= 64 and parts[1].to_int() < 128


## Which way to a game is best: this machine, the network here, Tailscale.
static func _distance(address: String) -> int:
	return 0 if address.begins_with("127.") else 2 if is_tailscale(address) else 1


## "192.168.1." for "192.168.1.20": the addresses around it (Godot doesn't
## say how big the network is; home ones are nearly always this).
static func _network_of(address: String) -> String:
	return address.substr(0, address.rfind(".") + 1)


# =============================================================================
# TAILSCALE
# =============================================================================

## Now and then, if we're on a Tailscale network: which machines are on it.
## Its own program says; that takes a moment, so in a thread.
func _ask_tailscale(delta: float) -> void:
	if _tailscale_thread:
		if not _tailscale_thread.is_alive():
			_tailscale_machines.assign(_tailscale_thread.wait_to_finish())
			_tailscale_thread = null
			_send_in = 0.0
		return
	_tailscale_in -= delta
	if _tailscale_in > 0.0 or not _senders.keys().any(is_tailscale):
		return
	_tailscale_in = TAILSCALE_INTERVAL
	for path in _TAILSCALE_PATHS:
		if FileAccess.file_exists(path):
			_tailscale_thread = Thread.new()
			_tailscale_thread.start(_run_tailscale.bind(path))
			return


static func _run_tailscale(path: String) -> Array[String]:
	var output := []
	if OS.execute(path, ["status", "--json"], output) != 0 or output.is_empty():
		return []
	return parse_tailscale(output[0])


## The addresses (IPv4) of the other machines online, from what "tailscale
## status --json" says.
static func parse_tailscale(text: String) -> Array[String]:
	var addresses: Array[String] = []
	var json := JSON.new()
	if json.parse(text) != OK or not json.data is Dictionary or not json.data.get("Peer") is Dictionary:
		return addresses
	for peer: Variant in json.data["Peer"].values():
		if not peer is Dictionary or peer.get("Online") != true or not peer.get("TailscaleIPs") is Array:
			continue
		for address: Variant in peer["TailscaleIPs"]:
			if address is String and is_tailscale(address):
				addresses.append(address)
	return addresses
