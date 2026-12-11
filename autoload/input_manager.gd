extends Node
# InputManager: owns InputMap setup, gamepad assignment, and normalized driving input.
# Keyboard mappings mirror the previous main.gd setup; gamepads are optional and safe.

signal joypads_changed
signal pause_pressed

const DEVICE_KEYBOARD := -1
const DEVICE_NONE := -2

const JOY_DEADZONE_DEFAULT := 0.2
const JOY_DEADZONE_MIN := 0.05
const JOY_DEADZONE_MAX := 0.4

# Godot standard virtual axis mapping:
#   0 = left stick X, 1 = left stick Y, 2 = right stick X, 3 = right stick Y, 4 = LT, 5 = RT
const AXIS_STEER := JOY_AXIS_LEFT_X
const AXIS_ACCEL := JOY_AXIS_TRIGGER_RIGHT
const AXIS_BRAKE := JOY_AXIS_TRIGGER_LEFT

# Existing keyboard mappings are preserved exactly.
const KEYBOARD_ACTIONS := {
	"accelerate": [KEY_W, KEY_UP],
	"brake": [KEY_S, KEY_DOWN],
	"steer_left": [KEY_A, KEY_LEFT],
	"steer_right": [KEY_D, KEY_RIGHT],
	"handbrake": [KEY_SPACE],
	"reset": [KEY_R],
	"nitro": [KEY_SHIFT],
	# Split screen player 1: WASD
	"p1_accelerate": [KEY_W],
	"p1_brake": [KEY_S],
	"p1_steer_left": [KEY_A],
	"p1_steer_right": [KEY_D],
	"p1_handbrake": [KEY_SPACE],
	"p1_reset": [KEY_R],
	"p1_nitro": [KEY_SHIFT],
	# Split screen player 2: arrows
	"p2_accelerate": [KEY_UP],
	"p2_brake": [KEY_DOWN],
	"p2_steer_left": [KEY_LEFT],
	"p2_steer_right": [KEY_RIGHT],
	"p2_handbrake": [KEY_CTRL],
	"p2_reset": [KEY_DELETE],
	"p2_nitro": [KEY_ENTER],
}

const DRIVE_ACTIONS := [
	"accelerate", "brake", "steer_left", "steer_right", "handbrake", "reset", "nitro",
	"p1_accelerate", "p1_brake", "p1_steer_left", "p1_steer_right", "p1_handbrake", "p1_reset", "p1_nitro",
	"p2_accelerate", "p2_brake", "p2_steer_left", "p2_steer_right", "p2_handbrake", "p2_reset", "p2_nitro",
]

var joy_deadzone := JOY_DEADZONE_DEFAULT
var vibration_enabled := false
var vibration_strength := 0.5

# Player device assignment. Keyboard remains available as fallback.
var p1_device := DEVICE_KEYBOARD
var p2_device := DEVICE_NONE

# While a race is running, new pads do not steal existing assignments.
var race_active := false

var _last_pads: Array = []
var _saving_settings := false


func _ready() -> void:
	# Keep listening for pause while the SceneTree is paused so ESC / Start can
	# resume the race. Driving input still only reaches cars while unpaused.
	process_mode = Node.PROCESS_MODE_ALWAYS
	_ensure_actions()
	_apply_keyboard_defaults()
	_sync_from_settings()
	_refresh_connected_joypads(false)
	Input.joy_connection_changed.connect(_on_joy_connection_changed)
	var sm := _settings_manager()
	if sm != null and sm.has_signal("input_settings_changed"):
		if not sm.input_settings_changed.is_connected(_on_settings_changed):
			sm.input_settings_changed.connect(_on_settings_changed)


func setup_input() -> void:
	# Called by main.gd during boot; idempotent.
	_ensure_actions()
	_apply_keyboard_defaults()
	_sync_from_settings()
	_refresh_connected_joypads(false)


func set_race_active(active: bool) -> void:
	# Race boundaries are the only safe moments to change device assignment.
	race_active = active
	_refresh_connected_joypads(false)


func is_gamepad_connected() -> bool:
	return not Input.get_connected_joypads().is_empty()


func get_connected_joypads() -> Array:
	return Input.get_connected_joypads()


func get_p1_device() -> int:
	return p1_device


func get_p2_device() -> int:
	return p2_device


func get_device_name(device: int) -> String:
	if device == DEVICE_KEYBOARD:
		return "Keyboard"
	if device == DEVICE_NONE:
		return "Keyboard (P2 keys)"
	if Input.get_connected_joypads().has(device):
		return Input.get_joy_name(device)
	return "Disconnected"


func get_assignment_summary(two_player: bool) -> String:
	var p1 := get_device_name(p1_device)
	if p1_device >= 0:
		p1 += " + Keyboard"
	if two_player:
		var p2 := get_device_name(p2_device)
		if p2_device >= 0:
			p2 += " + Keyboard (P2 keys)"
		return "P1: %s | P2: %s" % [p1, p2]
	return "P1: %s" % p1


func set_deadzone(value: float, save := true) -> void:
	joy_deadzone = clampf(value, JOY_DEADZONE_MIN, JOY_DEADZONE_MAX)
	if save:
		_save_to_settings()


func set_vibration_enabled(enabled: bool, save := true) -> void:
	vibration_enabled = enabled
	if not vibration_enabled:
		stop_all_vibration()
	if save:
		_save_to_settings()


func set_vibration_strength(value: float, save := true) -> void:
	vibration_strength = clampf(value, 0.0, 1.0)
	if save:
		_save_to_settings()


func get_deadzone() -> float:
	return joy_deadzone


func is_vibration_enabled() -> bool:
	return vibration_enabled


func get_vibration_strength() -> float:
	return vibration_strength


func get_drive_input(prefix: String) -> Dictionary:
	# Returns normalized driving values for a player. Keyboard actions always work;
	# the assigned gamepad is merged in when available.
	var result := {
		"throttle": clampf(Input.get_action_strength(prefix + "accelerate"), 0.0, 1.0),
		"brake": clampf(Input.get_action_strength(prefix + "brake"), 0.0, 1.0),
		"steer": clampf(Input.get_axis(prefix + "steer_right", prefix + "steer_left"), -1.0, 1.0),
		"handbrake": Input.is_action_pressed(prefix + "handbrake"),
		"nitro": Input.is_action_pressed(prefix + "nitro"),
	}

	var device := _device_for_prefix(prefix)
	if device < 0 or not Input.get_connected_joypads().has(device):
		return result

	result["throttle"] = maxf(float(result["throttle"]), _joy_trigger(device, AXIS_ACCEL))
	result["brake"] = maxf(float(result["brake"]), _joy_trigger(device, AXIS_BRAKE))

	var pad_steer := _joy_axis(device, AXIS_STEER)
	if absf(pad_steer) > 0.001:
		# Godot reports left as negative. The car expects positive = steer left,
		# matching the existing Input.get_axis(right, left) convention.
		result["steer"] = clampf(-pad_steer, -1.0, 1.0)
	result["handbrake"] = bool(result["handbrake"]) or _joy_button_pressed(device, JOY_BUTTON_A)
	result["nitro"] = bool(result["nitro"]) or _joy_button_pressed(device, JOY_BUTTON_B)
	return result


func is_reset_just_pressed(prefix: String) -> bool:
	# Reset buttons are mapped into the action, so this is edge-triggered for
	# both keyboard and gamepad (holding the button respawns only once).
	return Input.is_action_just_pressed(prefix + "reset")


func rumble(player_index: int, weak: float, strong: float, duration: float) -> void:
	if not vibration_enabled:
		return
	var device := p1_device if player_index == 1 else p2_device
	if device < 0 or not Input.get_connected_joypads().has(device):
		return
	var scale := clampf(vibration_strength, 0.0, 1.0)
	Input.start_joy_vibration(
		device,
		clampf(weak * scale, 0.0, 1.0),
		clampf(strong * scale, 0.0, 1.0),
		maxf(duration, 0.0)
	)


func stop_all_vibration() -> void:
	for device in Input.get_connected_joypads():
		Input.stop_joy_vibration(device)


func _unhandled_input(event: InputEvent) -> void:
	# Single place that turns ESC / gamepad Start into a pause request. main.gd
	# decides what that means for the current state (pause, resume, or menu).
	if event.is_action_pressed("pause") and not event.is_echo():
		pause_pressed.emit()
		get_viewport().set_input_as_handled()


# ---------------------------------------------------------------
# Internal
# ---------------------------------------------------------------
func _ensure_actions() -> void:
	for action in DRIVE_ACTIONS:
		if not InputMap.has_action(action):
			InputMap.add_action(action)
	# ESC / gamepad Start: main.gd decides whether this pauses or resumes.
	if not InputMap.has_action("pause"):
		InputMap.add_action("pause")


func _apply_keyboard_defaults() -> void:
	# Add missing keyboard events only (idempotent). Never clear existing mappings.
	for action in KEYBOARD_ACTIONS.keys():
		for keycode in KEYBOARD_ACTIONS[action]:
			if not _has_key_event(action, keycode):
				var ev := InputEventKey.new()
				ev.physical_keycode = keycode as Key
				InputMap.action_add_event(action, ev)

	if not _has_key_event("pause", KEY_ESCAPE):
		var esc := InputEventKey.new()
		esc.physical_keycode = KEY_ESCAPE
		InputMap.action_add_event("pause", esc)


func _has_key_event(action: String, keycode: int) -> bool:
	for ev in InputMap.action_get_events(action):
		if ev is InputEventKey:
			var k := ev as InputEventKey
			var code := k.physical_keycode
			if code == KEY_NONE:
				code = k.keycode
			if int(code) == keycode:
				return true
	return false


func _sync_from_settings() -> void:
	var sm := _settings_manager()
	if sm == null:
		return
	if sm.has_method("get_joypad_deadzone"):
		joy_deadzone = clampf(float(sm.call("get_joypad_deadzone")), JOY_DEADZONE_MIN, JOY_DEADZONE_MAX)
	if sm.has_method("is_vibration_enabled"):
		vibration_enabled = bool(sm.call("is_vibration_enabled"))
	if sm.has_method("get_vibration_strength"):
		vibration_strength = clampf(float(sm.call("get_vibration_strength")), 0.0, 1.0)


func _save_to_settings() -> void:
	var sm := _settings_manager()
	if sm == null or _saving_settings:
		return
	_saving_settings = true
	if sm.has_method("set_joypad_deadzone"):
		sm.call("set_joypad_deadzone", joy_deadzone, true)
	if sm.has_method("set_vibration_enabled"):
		sm.call("set_vibration_enabled", vibration_enabled, true)
	if sm.has_method("set_vibration_strength"):
		sm.call("set_vibration_strength", vibration_strength, true)
	_saving_settings = false


func _settings_manager() -> Node:
	return get_node_or_null("/root/SettingsManager")


func _on_settings_changed() -> void:
	if _saving_settings:
		return
	_sync_from_settings()


func _on_joy_connection_changed(_device: int, connected: bool) -> void:
	if not connected:
		# Never leave a pad buzzing after a disconnect.
		stop_all_vibration()
	_refresh_connected_joypads(true)
	joypads_changed.emit()


func _refresh_connected_joypads(announce: bool) -> void:
	var pads: Array = Input.get_connected_joypads()
	pads.sort()
	var old_p1 := p1_device
	var old_p2 := p2_device

	# Drop assignments to devices that are no longer connected. The keyboard
	# stays available, so a mid-race disconnect never locks a player out.
	if p1_device >= 0 and not pads.has(p1_device):
		p1_device = DEVICE_KEYBOARD
	if p2_device >= 0 and not pads.has(p2_device):
		p2_device = DEVICE_NONE

	if not race_active:
		# Default: first pad -> P1. Keyboard still works for P1.
		if p1_device < 0 and not pads.is_empty():
			p1_device = int(pads[0])
		# Second pad -> P2, but never share P1's pad.
		if p2_device < 0 or p2_device == p1_device:
			p2_device = DEVICE_NONE
			for pad in pads:
				if int(pad) != p1_device:
					p2_device = int(pad)
					break

	# Safety: a single pad is never shared between players.
	if p1_device >= 0 and p2_device == p1_device:
		p2_device = DEVICE_NONE

	var changed := p1_device != old_p1 or p2_device != old_p2
	if changed or _last_pads != pads:
		_last_pads = pads.duplicate()
		_rebuild_joypad_events()

	if announce:
		print("Input devices: " + get_assignment_summary(true))


func _rebuild_joypad_events() -> void:
	# Remove old joypad events we own, then add current ones for assigned devices.
	for action in DRIVE_ACTIONS:
		if not InputMap.has_action(action):
			continue
		for ev in InputMap.action_get_events(action):
			if ev is InputEventJoypadButton or ev is InputEventJoypadMotion:
				InputMap.action_erase_event(action, ev)
	if InputMap.has_action("pause"):
		for ev in InputMap.action_get_events("pause"):
			if ev is InputEventJoypadButton or ev is InputEventJoypadMotion:
				InputMap.action_erase_event("pause", ev)

	# P1 uses unprefixed actions in 1P and p1_ actions in 2P.
	_add_pad_for_action_set("", p1_device)
	_add_pad_for_action_set("p1_", p1_device)
	_add_pad_for_action_set("p2_", p2_device)

	# Every connected pad can pause/resume, regardless of player assignment.
	for device in Input.get_connected_joypads():
		_add_joy_button("pause", device, JOY_BUTTON_START)


func _add_pad_for_action_set(prefix: String, device: int) -> void:
	if device < 0 or not Input.get_connected_joypads().has(device):
		return
	# Analog steering and triggers are read directly by get_drive_input() so the
	# configurable deadzone is applied exactly once. Actions only carry buttons.
	# Shoulder-button fallback helps pads that report triggers as digital buttons.
	_add_joy_button(prefix + "accelerate", device, JOY_BUTTON_RIGHT_SHOULDER)
	_add_joy_button(prefix + "brake", device, JOY_BUTTON_LEFT_SHOULDER)
	# Buttons: A = handbrake, B = nitro, Y = reset.
	_add_joy_button(prefix + "handbrake", device, JOY_BUTTON_A)
	_add_joy_button(prefix + "nitro", device, JOY_BUTTON_B)
	_add_joy_button(prefix + "reset", device, JOY_BUTTON_Y)


func _add_joy_button(action: String, device: int, button: JoyButton) -> void:
	if not InputMap.has_action(action):
		InputMap.add_action(action)
	var ev := InputEventJoypadButton.new()
	ev.device = device
	ev.button_index = button
	ev.pressed = true
	InputMap.action_add_event(action, ev)


func _joy_button_pressed(device: int, button: JoyButton) -> bool:
	if device < 0:
		return false
	return Input.is_joy_button_pressed(device, button)


func _joy_axis(device: int, axis: JoyAxis) -> float:
	if device < 0:
		return 0.0
	return _apply_deadzone(Input.get_joy_axis(device, axis))


func _joy_trigger(device: int, axis: JoyAxis) -> float:
	if device < 0:
		return 0.0
	var value := Input.get_joy_axis(device, axis)
	# Some platforms report triggers as -1..1, others 0..1.
	if value < -0.01:
		value = (value + 1.0) * 0.5
	return _apply_deadzone(clampf(value, 0.0, 1.0))


func _apply_deadzone(value: float) -> float:
	var dz := clampf(joy_deadzone, JOY_DEADZONE_MIN, JOY_DEADZONE_MAX)
	var sgn := 1.0 if value >= 0.0 else -1.0
	var a := absf(value)
	if a <= dz:
		return 0.0
	# Rescale so the usable range stays smooth all the way to full lock.
	return sgn * clampf((a - dz) / (1.0 - dz), 0.0, 1.0)


func _device_for_prefix(prefix: String) -> int:
	if prefix == "p2_":
		return p2_device
	return p1_device
