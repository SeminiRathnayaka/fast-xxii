extends Node
# Central settings owner: load/save ConfigFile, audio buses, and graphics presets.
# Kept independent from gameplay scripts so future input/display options can be added here.

signal settings_changed
signal graphics_preset_changed(preset: String)

const CONFIG_PATH := "user://settings.cfg"
const CONFIG_VERSION := 1

const BUS_MASTER := "Master"
const BUS_ENGINE := "Engine"
const BUS_SFX := "SFX"

const PRESET_LOW := "low"
const PRESET_MEDIUM := "medium"
const PRESET_HIGH := "high"
const GRAPHICS_PRESETS := [PRESET_LOW, PRESET_MEDIUM, PRESET_HIGH]

const DEFAULTS := {
	"graphics": {
		"preset": PRESET_MEDIUM,
	},
	"audio": {
		"master_volume": 0.8,
		"engine_volume": 0.8,
		"effects_volume": 0.8,
	},
	"meta": {
		"config_version": CONFIG_VERSION,
	},
}

# Low keeps the existing look but trims shadow cost for integrated GPUs.
# Medium is the project's original baseline.
# High gives a modest quality bump without changing the renderer.
const GRAPHICS_PRESET_VALUES := {
	PRESET_LOW: {
		"shadow_enabled": true,
		"shadow_distance": 90.0,
		"fog_enabled": true,
		"fog_density": 0.0008,
		"render_scale": 0.75,
	},
	PRESET_MEDIUM: {
		"shadow_enabled": true,
		"shadow_distance": 220.0,
		"fog_enabled": true,
		"fog_density": 0.0012,
		"render_scale": 1.0,
	},
	PRESET_HIGH: {
		"shadow_enabled": true,
		"shadow_distance": 320.0,
		"fog_enabled": true,
		"fog_density": 0.0012,
		"render_scale": 1.0,
	},
}

var graphics_preset: String = DEFAULTS["graphics"]["preset"]
var master_volume: float = DEFAULTS["audio"]["master_volume"]
var engine_volume: float = DEFAULTS["audio"]["engine_volume"]
var effects_volume: float = DEFAULTS["audio"]["effects_volume"]

var _config := ConfigFile.new()


func _ready() -> void:
	_ensure_audio_buses()
	load_settings()
	apply_all()
	get_tree().node_added.connect(_on_node_added)


func get_graphics_presets() -> Array:
	return GRAPHICS_PRESETS.duplicate()


func get_graphics_preset_label(preset: String) -> String:
	match preset:
		PRESET_LOW:
			return "Low"
		PRESET_MEDIUM:
			return "Medium"
		PRESET_HIGH:
			return "High"
		_:
			return "Medium"


func get_graphics_preset() -> String:
	return graphics_preset


func get_master_volume() -> float:
	return master_volume


func get_engine_volume() -> float:
	return engine_volume


func get_effects_volume() -> float:
	return effects_volume


func set_graphics_preset(value: String, save := true) -> void:
	var normalized := _normalize_preset(value)
	if graphics_preset == normalized:
		if save:
			save_settings()
		return
	graphics_preset = normalized
	apply_graphics_settings()
	if save:
		save_settings()
	graphics_preset_changed.emit(graphics_preset)
	settings_changed.emit()


func set_master_volume(value: float, save := true) -> void:
	master_volume = _clamp_volume(value)
	apply_audio_settings()
	if save:
		save_settings()
	settings_changed.emit()


func set_engine_volume(value: float, save := true) -> void:
	engine_volume = _clamp_volume(value)
	apply_audio_settings()
	if save:
		save_settings()
	settings_changed.emit()


func set_effects_volume(value: float, save := true) -> void:
	effects_volume = _clamp_volume(value)
	apply_audio_settings()
	if save:
		save_settings()
	settings_changed.emit()


func load_settings() -> void:
	var err := _config.load(CONFIG_PATH)
	if err != OK:
		# First launch or unreadable file: keep defaults and create a clean config.
		_reset_to_defaults()
		save_settings()
		return

	var loaded_preset := str(_config.get_value("graphics", "preset", DEFAULTS["graphics"]["preset"]))
	graphics_preset = _normalize_preset(loaded_preset)

	master_volume = _read_volume("audio", "master_volume", DEFAULTS["audio"]["master_volume"])
	engine_volume = _read_volume("audio", "engine_volume", DEFAULTS["audio"]["engine_volume"])
	effects_volume = _read_volume("audio", "effects_volume", DEFAULTS["audio"]["effects_volume"])


func save_settings() -> void:
	_config.set_value("meta", "config_version", CONFIG_VERSION)
	_config.set_value("graphics", "preset", graphics_preset)
	_config.set_value("audio", "master_volume", master_volume)
	_config.set_value("audio", "engine_volume", engine_volume)
	_config.set_value("audio", "effects_volume", effects_volume)
	_config.save(CONFIG_PATH)


func apply_all() -> void:
	apply_audio_settings()
	apply_graphics_settings()


func apply_audio_settings() -> void:
	_ensure_audio_buses()
	_set_bus_volume_linear(BUS_MASTER, master_volume)
	_set_bus_volume_linear(BUS_ENGINE, engine_volume)
	_set_bus_volume_linear(BUS_SFX, effects_volume)


func apply_graphics_settings() -> void:
	_apply_graphics_to_tree(get_tree())


func apply_graphics_to_node(node: Node) -> void:
	# Used by the main scene after it builds its WorldEnvironment/DirectionalLight.
	var preset: Dictionary = GRAPHICS_PRESET_VALUES.get(graphics_preset, GRAPHICS_PRESET_VALUES[PRESET_MEDIUM])
	_apply_graphics_recursive(node, preset)


func _on_node_added(node: Node) -> void:
	# Keep runtime-created environment/light/viewport nodes in sync with the selected preset.
	if node is DirectionalLight3D or node is WorldEnvironment or node is Viewport:
		apply_graphics_to_node(node)


func _apply_graphics_to_tree(tree: SceneTree) -> void:
	if tree == null or tree.root == null:
		return
	apply_graphics_to_node(tree.root)


func _apply_graphics_recursive(node: Node, preset: Dictionary) -> void:
	if node is DirectionalLight3D:
		var sun := node as DirectionalLight3D
		sun.shadow_enabled = bool(preset["shadow_enabled"])
		sun.directional_shadow_max_distance = float(preset["shadow_distance"])
	elif node is WorldEnvironment:
		var we := node as WorldEnvironment
		if we.environment != null:
			we.environment.fog_enabled = bool(preset["fog_enabled"])
			we.environment.fog_density = float(preset["fog_density"])
	elif node is Viewport:
		var vp := node as Viewport
		vp.scaling_3d_scale = float(preset["render_scale"])

	for child in node.get_children():
		_apply_graphics_recursive(child, preset)


func _reset_to_defaults() -> void:
	graphics_preset = DEFAULTS["graphics"]["preset"]
	master_volume = float(DEFAULTS["audio"]["master_volume"])
	engine_volume = float(DEFAULTS["audio"]["engine_volume"])
	effects_volume = float(DEFAULTS["audio"]["effects_volume"])


func _normalize_preset(value: String) -> String:
	var v := value.strip_edges().to_lower()
	if GRAPHICS_PRESETS.has(v):
		return v
	return PRESET_MEDIUM


func _read_volume(section: String, key: String, fallback: float) -> float:
	var raw = _config.get_value(section, key, fallback)
	if typeof(raw) == TYPE_INT or typeof(raw) == TYPE_FLOAT:
		return _clamp_volume(float(raw))
	return _clamp_volume(fallback)


func _clamp_volume(value: float) -> float:
	return clampf(value, 0.0, 1.0)


func _ensure_audio_buses() -> void:
	_ensure_bus(BUS_ENGINE)
	_ensure_bus(BUS_SFX)


func _ensure_bus(bus_name: String) -> void:
	if AudioServer.get_bus_index(bus_name) != -1:
		return
	var idx := AudioServer.bus_count
	AudioServer.add_bus(idx)
	AudioServer.set_bus_name(idx, bus_name)
	AudioServer.set_bus_send(idx, BUS_MASTER)


func _set_bus_volume_linear(bus_name: String, linear: float) -> void:
	var idx := AudioServer.get_bus_index(bus_name)
	if idx == -1:
		return
	AudioServer.set_bus_volume_db(idx, linear_to_db(_clamp_volume(linear)))
	AudioServer.set_bus_mute(idx, linear <= 0.001)
