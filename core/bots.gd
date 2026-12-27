class_name Bots
## Players the computer plays. A bot is a player like any other (a Lobby
## slot), only its device is a bot skill instead of a keyboard or
## controller. It belongs to the machine that added it, but nobody's
## screen is its own: in a round each has a "machine" of its own
## (peer_of), and where the round is decided - this machine offline, the
## server online - a BotBrain plays it. Clients just see it move.

const EASY := "bot_easy"
const NORMAL := "bot_normal"
const HARD := "bot_hard"
## The skills, easiest first.
const DEVICES: Array[String] = [EASY, NORMAL, HARD]
const SKILL_NAMES := { EASY: "Easy", NORMAL: "Normal", HARD: "Hard" }
const NAMES: Array[String] = ["Bot Fuse", "Bot Sparky", "Bot Ember", "Bot Boomer", "Bot Wick", "Bot Cinder",
	"Bot Blaze", "Bot Flint"]
## The bots' machines in a round (none of them real): this plus the
## player's index.
const FIRST_PEER := 2000


static func is_bot(device: String) -> bool:
	return device in DEVICES


static func is_bot_slot(slot: Dictionary) -> bool:
	return is_bot(str(slot.get("device", "")))


static func skill_name(device: String) -> String:
	return SKILL_NAMES.get(device, "")


## The machine a bot plays on in a round.
static func peer_of(player_index: int) -> int:
	return FIRST_PEER + player_index


## The first of the NAMES none of `slots` has.
static func free_name(slots: Array) -> String:
	for bot_name in NAMES:
		if not slots.any(func(slot: Dictionary) -> bool: return slot.get("name", "") == bot_name):
			return bot_name
	return "Bot"


## Something to tell a new bot by: a shape and a hat, picked at random.
static func random_outfit() -> Dictionary:
	var outfit := Cosmetics.default_outfit()
	for slot: String in ["shape", "hat"]:
		outfit[slot] = Cosmetics.choices(slot).pick_random()
	return outfit
