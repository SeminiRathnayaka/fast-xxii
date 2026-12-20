extends Node3D
# Builds the whole world in code: track, scenery, light, cameras, cars, UI.

const CarScript := preload("res://car.gd")

const TRACK_WIDTH := 16.0
const STEPS_PER_POINT := 14
const RACER_COUNT := 6
const P1_SLOT := 2
const P2_SLOT := 3
const DEFAULT_LAPS := 3
const LAP_OPTIONS := [1, 2, 3, 5, 8]

const RACER_NAMES := ["Viper", "Blaze", "Ghost", "Nitro", "Bolt"]

const CAR_COLORS := [
	Color(0.95, 0.14, 0.11),
	Color(0.98, 0.5, 0.06),
	Color(1.0, 0.83, 0.08),
	Color(0.18, 0.82, 0.26),
	Color(0.08, 0.75, 0.7),
	Color(0.12, 0.42, 0.95),
	Color(0.55, 0.22, 0.92),
	Color(0.96, 0.32, 0.68),
	Color(0.93, 0.93, 0.96),
	Color(0.1, 0.1, 0.12),
]
const COLOR_NAMES := ["Rosso Red", "Sunset Orange", "Racing Yellow", "Acid Green", "Teal",
	"Monaco Blue", "Violet", "Pink", "Pearl White", "Midnight Black"]
const CAR_MODEL_NAMES := ["SUPRA", "DODGE DEMON HPE1200"]
# Automatic AI colour order: distinct, bright colours first so rivals stand out
# from the default player colours. Every AI takes the first unused entry.
const AI_COLOR_ORDER := [2, 3, 9, 8, 4, 1, 6, 7, 0, 5]

# Track shape: the cars drive through these points in order.
var control_points: Array[Vector2] = [
	Vector2(0, 0), Vector2(60, 0), Vector2(120, 0), Vector2(200, -40), Vector2(240, -120),
	Vector2(200, -200), Vector2(110, -220), Vector2(45, -185), Vector2(-25, -235),
	Vector2(-120, -230), Vector2(-190, -160), Vector2(-170, -70), Vector2(-100, -30), Vector2(-50, 0),
]

var track: Array[Vector3] = []
var curvature: PackedFloat32Array = PackedFloat32Array()
var map_min := Vector2.ZERO
var map_max := Vector2.ZERO

# Cameras
var cam: Camera3D
var cam_p1: Camera3D
var cam_p2: Camera3D
var vp_p1: SubViewport
var vp_p2: SubViewport
var split_layer: CanvasLayer
var split_root: Control

# Race state
enum State { MENU, RACING, PAUSED, FINISHED }
var state: State = State.MENU
var race_started := false
var race_time := 0.0
var countdown := 3.0
var go_timer := 0.0
var menu_clock := 0.0

# Wrong-way detection (human cars only).
const WRONG_WAY_MIN_SPEED := 5.0        # m/s (~18 km/h)
const WRONG_WAY_DOT := -0.45           # velocity vs track direction
const WRONG_WAY_TRIGGER := 1.1         # seconds of sustained wrong travel
const WRONG_WAY_TRACK_WIDTH := 1.35    # allow a little run-off before warning

# Settings
var two_player := false
var selected_laps := DEFAULT_LAPS
var race_laps := DEFAULT_LAPS
# The model selection is global; paint colours are assigned per vehicle.
var selected_model := 0
var p1_color_index := 0
var p2_color_index := 5
# Active AI slot lineup. When a mode change alters it, AI colours are assigned
# afresh from AI_COLOR_ORDER; restarts keep the lineup and preserve the colours.
var _ai_color_lineup := ""

var racers: Array[Dictionary] = []
var racer_by_body := {}
var player_racer: Dictionary = {}
var player2_racer: Dictionary = {}

# UI
var hud: Label
var hud2: Label
var countdown_label: Label
var wrong_way_p1: Label
var wrong_way_p2: Label
var minimap: Control
var menu_root: Control
var color_root: Control
var vehicle_root: Control
var settings_root: Control
var pause_root: Control
var pause_resume_btn: Button
var exit_confirm_root: Control
var exit_no_btn: Button
var result_root: Control
var victory_root: Control
var result_label: Label
var victory_title: Label
var victory_label: Label
var menu_subtitle: Label
var laps_label: Label
var players_btn: Button
var controls_label: Label
var color_buttons_p1: Array[Button] = []
var color_buttons_p2: Array[Button] = []
var p1_selected_label: Label
var p2_selected_label: Label
var p2_color_section: Control
var vehicle_buttons_p1: Array[Button] = []
var vehicle_buttons_p2: Array[Button] = []
var p1_vehicle_label: Label
var p2_vehicle_label: Label
var p2_vehicle_section: Control
var graphics_preset_value: Label
var master_value_label: Label
var engine_value_label: Label
var effects_value_label: Label
var master_slider: HSlider
var engine_slider: HSlider
var effects_slider: HSlider
var deadzone_slider: HSlider
var deadzone_value_label: Label
var vibration_check: CheckBox

# Audio
var applause_player: AudioStreamPlayer


func _ready() -> void:
	_setup_input()
	var im := _input_manager()
	if im != null and im.has_signal("joypads_changed"):
		im.joypads_changed.connect(_on_joypads_changed)
	if im != null and im.has_signal("pause_pressed"):
		im.pause_pressed.connect(_on_pause_pressed)
	_sample_track()
	_compute_curvature()
	_build_environment()
	_build_track()
	_build_scenery()
	_build_camera()
	_build_cars()
	_build_split_screen()
	_build_ui()
	_build_applause()
	_configure_field()
	_make_gate(0, true)
	_make_gate(int(track.size() / 2.0), false)
	_show_menu()


# ---------------------------------------------------------------
# Input
# ---------------------------------------------------------------
func _setup_input() -> void:
	# InputManager owns InputMap setup, keyboard mappings, and gamepad assignment.
	var im := _input_manager()
	if im == null:
		push_error("InputManager autoload is missing; controls will not be set up.")
		return
	im.setup_input()


# ---------------------------------------------------------------
# World
# ---------------------------------------------------------------
func _mat(c: Color, rough := 0.8, metal := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.metallic = metal
	return m


func _box(size: Vector3, xf: Transform3D, mat: Material, collide := false) -> StaticBody3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	if collide:
		var body := StaticBody3D.new()
		body.transform = xf
		body.add_child(mi)
		var cs := CollisionShape3D.new()
		var bs := BoxShape3D.new()
		bs.size = size
		cs.shape = bs
		body.add_child(cs)
		add_child(body)
		return body
	else:
		mi.transform = xf
		add_child(mi)
		return null


func _build_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.24, 0.48, 0.85)
	sky_mat.sky_horizon_color = Color(0.72, 0.82, 0.92)
	sky_mat.ground_horizon_color = Color(0.55, 0.66, 0.62)
	sky_mat.ground_bottom_color = Color(0.2, 0.28, 0.22)
	sky.sky_material = sky_mat
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.fog_enabled = true
	env.fog_light_color = Color(0.72, 0.8, 0.9)
	env.fog_density = 0.0012
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-48, -35, 0)
	sun.light_energy = 1.15
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 220.0
	add_child(sun)
	_apply_graphics_settings()

	# Big grass ground
	var ground := _box(Vector3(1800, 1, 1800), Transform3D(Basis.IDENTITY, Vector3(20, -0.6, -110)),
			_mat(Color(0.2, 0.4, 0.17), 1.0), true)
	if ground != null:
		ground.set_meta("surface", "grass")


func _sample_track() -> void:
	var n := control_points.size()
	for i in n:
		var p0 := control_points[(i - 1 + n) % n]
		var p1 := control_points[i]
		var p2 := control_points[(i + 1) % n]
		var p3 := control_points[(i + 2) % n]
		for s in STEPS_PER_POINT:
			var t := float(s) / STEPS_PER_POINT
			var p := p1.cubic_interpolate(p2, p0, p3, t)
			track.append(Vector3(p.x, 0.0, p.y))

	map_min = Vector2(INF, INF)
	map_max = Vector2(-INF, -INF)
	for p in track:
		map_min.x = minf(map_min.x, p.x)
		map_min.y = minf(map_min.y, p.z)
		map_max.x = maxf(map_max.x, p.x)
		map_max.y = maxf(map_max.y, p.z)


# 0 = almost straight, >0 = sharp corner. Value is curvature in rad/m.
func _compute_curvature() -> void:
	var n := track.size()
	curvature.resize(n)
	for i in n:
		var a := track[i]
		var b := track[(i + 3) % n]
		var c := track[(i + 6) % n]
		var d1 := (b - a).normalized()
		var d2 := (c - b).normalized()
		var arc := a.distance_to(b) + b.distance_to(c)
		curvature[i] = d1.angle_to(d2) / maxf(arc, 0.001)


func _build_track() -> void:
	var road_mat := _mat(Color(0.13, 0.13, 0.14), 0.9)
	var white := _mat(Color(0.9, 0.9, 0.9), 0.7)
	var red := _mat(Color(0.8, 0.1, 0.1), 0.7)
	var wall_mat := _mat(Color(0.6, 0.6, 0.63), 0.9)
	var n := track.size()
	for i in n:
		var a := track[i]
		var b := track[(i + 1) % n]
		var d := b - a
		var seg_len := d.length()
		var dir := d / seg_len
		var bs := Basis.looking_at(dir, Vector3.UP)
		var mid := (a + b) * 0.5
		var piece := seg_len + 1.8   # overlap so there are no gaps in curves

		var road := _box(Vector3(TRACK_WIDTH, 0.2, piece),
				Transform3D(bs, mid + Vector3(0, -0.05, 0)), road_mat, true)
		if road != null:
			road.set_meta("surface", "asphalt")

		for side in [-1.0, 1.0]:
			var off: Vector3 = bs.x * side
			# red/white kerb (visual only)
			_box(Vector3(1.0, 0.12, seg_len + 0.05),
					Transform3D(bs, mid + off * (TRACK_WIDTH * 0.5 - 0.5) + Vector3(0, 0.06, 0)),
					red if i % 2 == 0 else white)
			# wall (solid)
			_box(Vector3(1.0, 1.1, piece + 0.6),
					Transform3D(bs, mid + off * (TRACK_WIDTH * 0.5 + 1.2) + Vector3(0, 0.5, 0)),
					wall_mat, true)

		if i % 2 == 0:  # dashed centre line
			_box(Vector3(0.25, 0.02, seg_len * 0.5),
					Transform3D(bs, mid + Vector3(0, 0.06, 0)), white)

	# Start / finish line
	var sdir := (track[1] - track[0]).normalized()
	_box(Vector3(TRACK_WIDTH, 0.02, 1.5),
			Transform3D(Basis.looking_at(sdir, Vector3.UP), track[0] + Vector3(0, 0.06, 0)), white)


# ---------------------------------------------------------------
# Scenery: layered pine and oak trees, bushes and rocks
# ---------------------------------------------------------------
func _build_scenery() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 20260609

	var trunk_mat := _mat(Color(0.31, 0.2, 0.12), 1.0)
	var trunk_mat_light := _mat(Color(0.42, 0.29, 0.18), 1.0)
	var leaf_mats: Array[StandardMaterial3D] = [
		_mat(Color(0.07, 0.25, 0.1), 0.95),
		_mat(Color(0.1, 0.33, 0.12), 0.95),
		_mat(Color(0.14, 0.4, 0.14), 0.95),
		_mat(Color(0.09, 0.29, 0.16), 0.95),
		_mat(Color(0.18, 0.42, 0.13), 0.95),
		_mat(Color(0.06, 0.22, 0.09), 0.95),
	]
	var bush_mats: Array[StandardMaterial3D] = [
		_mat(Color(0.16, 0.36, 0.14), 1.0),
		_mat(Color(0.22, 0.42, 0.17), 1.0),
	]
	var rock_mat := _mat(Color(0.47, 0.47, 0.45), 0.95)

	# Trees
	var placed := 0
	var tries := 0
	while placed < 175 and tries < 6000:
		tries += 1
		var pos := Vector3(rng.randf_range(-430.0, 470.0), 0.0, rng.randf_range(-530.0, 210.0))
		if _too_close_to_track(pos, 19.0):
			continue
		var tree := _make_tree(rng, trunk_mat, trunk_mat_light, leaf_mats)
		tree.position = pos
		tree.rotation.y = rng.randf() * TAU
		var s := rng.randf_range(0.85, 1.55)
		tree.scale = Vector3(s, s, s)
		add_child(tree)
		placed += 1

	# Bushes
	placed = 0
	tries = 0
	while placed < 110 and tries < 3000:
		tries += 1
		var pos := Vector3(rng.randf_range(-430.0, 470.0), 0.0, rng.randf_range(-530.0, 210.0))
		if _too_close_to_track(pos, 13.0):
			continue
		var bush := Node3D.new()
		bush.position = pos
		var blobs := rng.randi_range(2, 4)
		for b in blobs:
			var mi := MeshInstance3D.new()
			var sm := SphereMesh.new()
			var r := rng.randf_range(0.5, 1.1)
			sm.radius = r
			sm.height = r * 1.5
			sm.radial_segments = 8
			sm.rings = 5
			mi.mesh = sm
			mi.material_override = bush_mats[rng.randi() % bush_mats.size()]
			mi.position = Vector3(rng.randf_range(-0.7, 0.7), r * 0.55, rng.randf_range(-0.7, 0.7))
			mi.scale = Vector3(1.0, 0.8, 1.0)
			bush.add_child(mi)
		add_child(bush)
		placed += 1

	# Rocks
	placed = 0
	tries = 0
	while placed < 45 and tries < 2500:
		tries += 1
		var pos := Vector3(rng.randf_range(-430.0, 470.0), 0.0, rng.randf_range(-530.0, 210.0))
		if _too_close_to_track(pos, 15.0):
			continue
		var mi := MeshInstance3D.new()
		var sm := SphereMesh.new()
		sm.radius = 1.0
		sm.height = 2.0
		sm.radial_segments = 7
		sm.rings = 4
		mi.mesh = sm
		mi.material_override = rock_mat
		mi.position = pos + Vector3(0, rng.randf_range(0.1, 0.45), 0)
		mi.scale = Vector3(rng.randf_range(1.0, 2.6), rng.randf_range(0.5, 1.2), rng.randf_range(1.0, 2.6))
		mi.rotation = Vector3(rng.randf_range(-0.2, 0.2), rng.randf() * TAU, rng.randf_range(-0.2, 0.2))
		add_child(mi)
		placed += 1


func _too_close_to_track(pos: Vector3, radius: float) -> bool:
	var r2 := radius * radius
	for p in track:
		if p.distance_squared_to(pos) < r2:
			return true
	return false


func _make_tree(rng: RandomNumberGenerator, trunk_mat: Material, trunk_mat_light: Material,
		leaf_mats: Array[StandardMaterial3D]) -> Node3D:
	if rng.randf() < 0.62:
		return _make_pine(rng, trunk_mat, leaf_mats)
	return _make_oak(rng, trunk_mat_light, leaf_mats)


func _make_pine(rng: RandomNumberGenerator, trunk_mat: Material,
		leaf_mats: Array[StandardMaterial3D]) -> Node3D:
	var tree := Node3D.new()
	var h := rng.randf_range(3.0, 4.6)

	var trunk := MeshInstance3D.new()
	var tm := CylinderMesh.new()
	tm.top_radius = 0.14
	tm.bottom_radius = 0.34
	tm.height = h
	tm.radial_segments = 8
	trunk.mesh = tm
	trunk.material_override = trunk_mat
	trunk.position = Vector3(0, h * 0.5, 0)
	tree.add_child(trunk)

	var tiers := rng.randi_range(4, 6)
	var y := h * 0.72
	var radius := rng.randf_range(2.1, 3.0)
	var tier_h := rng.randf_range(2.6, 3.4)
	for t in tiers:
		var leaves := MeshInstance3D.new()
		var lm := CylinderMesh.new()
		lm.top_radius = 0.0
		lm.bottom_radius = radius
		lm.height = tier_h
		lm.radial_segments = 9
		leaves.mesh = lm
		leaves.material_override = leaf_mats[rng.randi() % leaf_mats.size()]
		leaves.position = Vector3(rng.randf_range(-0.12, 0.12), y + tier_h * 0.5, rng.randf_range(-0.12, 0.12))
		leaves.rotation.y = rng.randf() * TAU
		tree.add_child(leaves)
		y += tier_h * 0.55
		radius *= 0.73
		tier_h *= 0.86
	return tree


func _make_oak(rng: RandomNumberGenerator, trunk_mat: Material,
		leaf_mats: Array[StandardMaterial3D]) -> Node3D:
	var tree := Node3D.new()
	var h := rng.randf_range(3.4, 5.0)

	var trunk := MeshInstance3D.new()
	var tm := CylinderMesh.new()
	tm.top_radius = 0.2
	tm.bottom_radius = 0.42
	tm.height = h
	tm.radial_segments = 8
	trunk.mesh = tm
	trunk.material_override = trunk_mat
	trunk.position = Vector3(0, h * 0.5, 0)
	tree.add_child(trunk)

	var branches := rng.randi_range(2, 4)
	for b in branches:
		var blen := rng.randf_range(1.8, 3.2)
		var tilt := rng.randf_range(0.45, 0.85)
		var az := rng.randf() * TAU
		var bbasis := Basis(Vector3.UP, az) * Basis(Vector3.RIGHT, tilt)
		var dir := bbasis * Vector3.UP
		var br := MeshInstance3D.new()
		var bm := CylinderMesh.new()
		bm.top_radius = 0.06
		bm.bottom_radius = 0.17
		bm.height = blen
		bm.radial_segments = 6
		br.mesh = bm
		br.material_override = trunk_mat
		br.transform = Transform3D(bbasis, Vector3(0, h * 0.8, 0) + dir * (blen * 0.5))
		tree.add_child(br)

	var blobs := rng.randi_range(6, 9)
	var crown_y := h + rng.randf_range(0.6, 1.4)
	for b in blobs:
		var mi := MeshInstance3D.new()
		var sm := SphereMesh.new()
		var r := rng.randf_range(1.5, 2.5)
		sm.radius = r
		sm.height = r * 2.0
		sm.radial_segments = 9
		sm.rings = 6
		mi.mesh = sm
		mi.material_override = leaf_mats[rng.randi() % leaf_mats.size()]
		var spread := rng.randf_range(0.4, 2.4)
		var az := rng.randf() * TAU
		mi.position = Vector3(cos(az) * spread, crown_y + rng.randf_range(-0.8, 1.4), sin(az) * spread)
		mi.scale = Vector3(1.0, rng.randf_range(0.65, 0.9), 1.0)
		mi.rotation.y = rng.randf() * TAU
		tree.add_child(mi)
	return tree


# ---------------------------------------------------------------
# Cars
# ---------------------------------------------------------------
func _build_cars() -> void:
	var dir := (track[1] - track[0]).normalized()
	var start_basis := Basis.looking_at(dir, Vector3.UP)
	var side := start_basis.x

	for slot in RACER_COUNT:
		var row := int(slot / 2.0)
		var lane := 2.7 if slot % 2 == 0 else -2.7
		var xf := Transform3D(start_basis,
				track[0] - dir * (8.0 + row * 7.0) + side * lane + Vector3(0, 0.7, 0))

		var car := CarScript.new()
		car.name = "Car%d" % slot
		car.ai_mode = true
		car.sound_enabled = slot == P1_SLOT
		car.controls_locked = true
		car.ai_target = track[2]
		car.set_model(selected_model)
		car.body_tint = CAR_COLORS[p1_color_index]
		car.transform = xf
		add_child(car)

		var racer := {
			"car": car,
			"slot": slot,
			"color_index": -1,
			"name": "AI",
			"is_player": false,
			"player_index": 0,
			"skill": 1.0,
			"lane": 0.0,
			"phase": slot * 1.3,
			"start_xf": xf,
			"lap": 0,
			"lap_start": 0.0,
			"last_lap": -1.0,
			"best_lap": -1.0,
			"half": false,
			"finished": false,
			"finish_time": -1.0,
			"idx": 0,
			"last_idx": 0,
			"stall": 0.0,
			"wrong_time": 0.0,
			"wrong_active": false,
		}
		racers.append(racer)
		racer_by_body[car] = racer


# Every car in the field uses the global selected model; each racer keeps its
# own colour index so paint stays individual.
func _apply_racer_color(r: Dictionary) -> void:
	r["car"].set_body_tint(CAR_COLORS[int(r["color_index"])])


func _apply_racer_appearance(r: Dictionary) -> void:
	r["car"].set_model(selected_model)
	_apply_racer_color(r)


func _first_unused_color(used: Dictionary, order: Array = []) -> int:
	for c in order:
		var idx := int(c)
		if idx >= 0 and idx < CAR_COLORS.size() and not used.has(idx):
			return idx
	for i in CAR_COLORS.size():
		if not used.has(i):
			return i
	return 0


# Resolves all vehicle colours without duplicates: P1 and P2 keep their chosen
# colours, AI cars keep their existing distinct colour if it is still free,
# and any conflicting/reassigned vehicle takes the first unused colour.
# preferred_player is the player who just picked a colour (0 = none).
func _assign_field_colors(preferred_player: int = 0) -> void:
	# Keep the two players' stored choices distinct. If both request the same
	# colour, the player who just chose keeps it; otherwise P2 is reassigned.
	if p1_color_index == p2_color_index:
		var used := {}
		used[p1_color_index] = true
		for r in racers:
			var idx := int(r.get("color_index", -1))
			if idx >= 0 and idx < CAR_COLORS.size():
				used[idx] = true
		var replacement := _first_unused_color(used)
		if preferred_player == 2:
			p1_color_index = replacement
		else:
			p2_color_index = replacement

	var player_slots := {P1_SLOT: true}
	if two_player:
		player_slots[P2_SLOT] = true
	var used := {}
	for r in racers:
		var slot := int(r["slot"])
		if slot == P1_SLOT:
			r["color_index"] = p1_color_index
			used[p1_color_index] = true
		elif two_player and slot == P2_SLOT:
			r["color_index"] = p2_color_index
			used[p2_color_index] = true

	# Preserve valid AI assignments first, then relocate only conflicts using
	# colours no other vehicle is using.
	var need_ai: Array = []
	for r in racers:
		if player_slots.has(int(r["slot"])):
			continue
		var existing := int(r.get("color_index", -1))
		if existing >= 0 and existing < CAR_COLORS.size() and not used.has(existing):
			r["color_index"] = existing
			used[existing] = true
		else:
			need_ai.append(r)
	for r in need_ai:
		var replacement := _first_unused_color(used, AI_COLOR_ORDER)
		r["color_index"] = replacement
		used[replacement] = true


func _configure_field() -> void:
	player_racer = {}
	player2_racer = {}
	var ai_index := 0
	for r in racers:
		var slot: int = r["slot"]
		var car = r["car"]
		var is_p1 := slot == P1_SLOT
		var is_p2 := two_player and slot == P2_SLOT

		if is_p1 or is_p2:
			r["is_player"] = true
			r["player_index"] = 1 if is_p1 else 2
			r["name"] = "YOU" if is_p1 else "P2"
			r["skill"] = 1.0
			r["lane"] = 0.0
			car.ai_mode = false
			if two_player:
				car.action_prefix = "p1_" if is_p1 else "p2_"
			else:
				car.action_prefix = ""
			if is_p1:
				player_racer = r
			else:
				player2_racer = r
		else:
			r["is_player"] = false
			r["player_index"] = 0
			r["name"] = RACER_NAMES[ai_index]
			r["skill"] = 0.95 + ai_index * 0.016
			r["lane"] = [-2.2, 2.2, 0.0, -1.2, 1.2][ai_index % 5]
			car.ai_mode = true
			car.action_prefix = ""
			ai_index += 1
	var ai_slots := PackedStringArray()
	for r in racers:
		var slot := int(r["slot"])
		if slot != P1_SLOT and not (two_player and slot == P2_SLOT):
			ai_slots.append(str(slot))
	var lineup := ",".join(ai_slots)
	if lineup != _ai_color_lineup:
		_ai_color_lineup = lineup
		for r in racers:
			var slot := int(r["slot"])
			if slot != P1_SLOT and not (two_player and slot == P2_SLOT):
				r["color_index"] = -1
	_assign_field_colors()
	for r in racers:
		_apply_racer_appearance(r)
	_update_menu_text()
	_refresh_color_buttons()
	_refresh_vehicle_buttons()


# ---------------------------------------------------------------
# Cameras
# ---------------------------------------------------------------
func _build_camera() -> void:
	cam = Camera3D.new()
	cam.fov = 65.0
	cam.far = 1500.0
	add_child(cam)
	cam.make_current()
	cam.global_position = track[0] + Vector3(0, 6, 12)


func _make_split_camera(left: bool) -> Dictionary:
	var container := SubViewportContainer.new()
	container.stretch = true
	container.mouse_filter = Control.MOUSE_FILTER_IGNORE
	container.anchor_top = 0.0
	container.anchor_bottom = 1.0
	if left:
		container.anchor_left = 0.0
		container.anchor_right = 0.5
	else:
		container.anchor_left = 0.5
		container.anchor_right = 1.0
	split_root.add_child(container)

	var vp := SubViewport.new()
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	container.add_child(vp)
	vp.world_3d = get_world_3d()

	var camera := Camera3D.new()
	camera.fov = 72.0
	camera.far = 1500.0
	vp.add_child(camera)
	camera.current = true
	camera.global_position = track[0] + Vector3(0, 5, 10)
	return {"vp": vp, "cam": camera}


func _build_split_screen() -> void:
	split_layer = CanvasLayer.new()
	split_layer.layer = 1
	add_child(split_layer)

	split_root = Control.new()
	split_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	split_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	split_root.visible = false
	split_layer.add_child(split_root)

	var left := _make_split_camera(true)
	vp_p1 = left["vp"]
	cam_p1 = left["cam"]
	var right := _make_split_camera(false)
	vp_p2 = right["vp"]
	cam_p2 = right["cam"]

	var divider := ColorRect.new()
	divider.color = Color(0.02, 0.02, 0.02, 0.95)
	divider.mouse_filter = Control.MOUSE_FILTER_IGNORE
	divider.anchor_left = 0.5
	divider.anchor_right = 0.5
	divider.anchor_top = 0.0
	divider.anchor_bottom = 1.0
	divider.offset_left = -2.0
	divider.offset_right = 2.0
	divider.offset_top = 0.0
	divider.offset_bottom = 0.0
	split_root.add_child(divider)


func _set_split(enabled: bool) -> void:
	if split_root == null:
		return
	split_root.visible = enabled
	if cam != null:
		cam.current = not enabled
	if enabled:
		cam_p1.current = true
		cam_p2.current = true
	var mode := SubViewport.UPDATE_ALWAYS if enabled else SubViewport.UPDATE_DISABLED
	vp_p1.render_target_update_mode = mode
	vp_p2.render_target_update_mode = mode


func _snap_camera(camera: Camera3D, car) -> void:
	if car == null:
		return
	var fwd: Vector3 = -car.global_transform.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	camera.global_position = car.global_position - fwd * 7.0 + Vector3(0, 3.0, 0)
	camera.look_at(car.global_position + Vector3(0, 1.0, 0), Vector3.UP)


# ---------------------------------------------------------------
# Race logic
# ---------------------------------------------------------------
func _make_gate(idx: int, is_start: bool) -> void:
	var n := track.size()
	var dir := (track[(idx + 1) % n] - track[(idx - 1 + n) % n]).normalized()
	var area := Area3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(TRACK_WIDTH + 2.0, 6.0, 2.0)
	cs.shape = box
	area.add_child(cs)
	area.transform = Transform3D(Basis.looking_at(dir, Vector3.UP), track[idx] + Vector3(0, 3, 0))
	area.body_entered.connect(_on_gate.bind(is_start))
	add_child(area)


func _on_gate(body: Node3D, is_start: bool) -> void:
	if state != State.RACING or not race_started:
		return
	var racer = racer_by_body.get(body)
	if racer == null or racer["finished"]:
		return

	if not is_start:
		racer["half"] = true
		return

	# First crossing starts lap 1.
	if racer["lap"] == 0:
		racer["lap"] = 1
		racer["lap_start"] = race_time
		racer["half"] = false
		return

	# A lap only counts if the halfway gate was passed first (no reversing).
	if not racer["half"]:
		return

	if racer["lap"] >= race_laps:
		_finish_racer(racer)
		return

	racer["lap"] += 1
	racer["last_lap"] = race_time - racer["lap_start"]
	if racer["best_lap"] < 0.0 or racer["last_lap"] < racer["best_lap"]:
		racer["best_lap"] = racer["last_lap"]
	racer["lap_start"] = race_time
	racer["half"] = false


func _finish_racer(racer: Dictionary) -> void:
	racer["finished"] = true
	racer["finish_time"] = race_time
	var human := false
	if not player_racer.is_empty() and racer["car"] == player_racer["car"]:
		human = true
	if not player2_racer.is_empty() and racer["car"] == player2_racer["car"]:
		human = true
	if human:
		_end_race()


func _end_race() -> void:
	state = State.FINISHED
	var im := _input_manager()
	if im != null:
		im.set_race_active(false)
		im.stop_all_vibration()
	for r in racers:
		r["car"].controls_locked = true
	hud.visible = false
	hud2.visible = false
	countdown_label.visible = false
	_clear_wrong_way_ui()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	var winner: Dictionary = {}
	for r in [player_racer, player2_racer]:
		if not r.is_empty() and _position_of(r) == 1:
			winner = r
			break
	if not winner.is_empty():
		_show_victory(winner)
		_play_applause()
	else:
		_show_results()
	if im != null and not winner.is_empty() and bool(winner.get("is_player", false)):
		im.rumble(int(winner.get("player_index", 1)), 0.35, 0.25, 0.3)


func _race_score(r: Dictionary) -> float:
	if r["finished"]:
		return 1.0e6 - float(r["finish_time"])
	return float((int(r["lap"]) - 1) * track.size() + int(r["idx"]))


func _standings() -> Array:
	var arr: Array = racers.duplicate()
	arr.sort_custom(func(a, b): return _race_score(a) > _race_score(b))
	return arr


func _position_of(racer: Dictionary) -> int:
	var s := _standings()
	for i in s.size():
		if s[i]["car"] == racer["car"]:
			return i + 1
	return 1


func _nearest_track_index(pos: Vector3) -> int:
	var best := 0
	var best_d := INF
	for i in track.size():
		var d := pos.distance_squared_to(track[i])
		if d < best_d:
			best_d = d
			best = i
	return best


func _track_dir(idx: int) -> Vector3:
	var n := track.size()
	return (track[(idx + 1) % n] - track[(idx - 1 + n) % n]).normalized()


func _max_curvature_ahead(idx: int, samples: int) -> float:
	var n := track.size()
	var worst := 0.0
	for k in range(0, samples, 2):
		worst = maxf(worst, curvature[(idx + k) % n])
	return worst


func _ai_corner_speed(idx: int) -> float:
	var k := _max_curvature_ahead(idx, 28)
	var v2 := 38.0 / maxf(2.7 * k, 0.0001)
	var v := minf(sqrt(v2), 30.0)
	return v * 3.6 * 0.9


func _update_ai_cars(delta: float) -> void:
	var n := track.size()
	for r in racers:
		if r["is_player"]:
			continue
		var car = r["car"]
		var idx := _nearest_track_index(car.global_position)
		r["idx"] = idx
		var spd: float = car.speed_kmh
		var look := clampi(4 + int(spd / 14.0), 4, 12)
		var target := track[(idx + look) % n]
		var dir := _track_dir(idx)
		var side := Vector3(-dir.z, 0.0, dir.x)
		var wobble := sin(idx * 0.07 + r["phase"]) * 0.8
		var offset := clampf(float(r["lane"]) + wobble, -2.2, 2.2)
		var aim: Vector3 = target + side * offset

		var avoid := 0.0
		var speed_factor := 1.0
		for o in racers:
			if o == r:
				continue
			var other = o["car"]
			var to: Vector3 = other.global_position - car.global_position
			if to.length() > 12.0:
				continue
			var local: Vector3 = car.global_transform.basis.inverse() * to
			if local.z < -0.5 and absf(local.y) < 2.0:
				var direction := local.x if absf(local.x) > 0.1 else 1.0
				avoid = -signf(direction) * 3.0
				speed_factor = 0.72
		if avoid != 0.0:
			aim += car.global_transform.basis.x * avoid
		car.ai_target = aim
		car.ai_speed_limit = _ai_corner_speed(idx) * r["skill"] * speed_factor

		# Recovery: flipped, fell off, or stuck against a wall / another car.
		var up_dot: float = car.global_transform.basis.y.dot(Vector3.UP)
		var dist: float = car.global_position.distance_to(track[idx])
		if up_dot < 0.25 or dist > 26.0 or car.global_position.y < -3.0:
			_respawn_ai(car, idx)
			r["stall"] = 0.0
			r["last_idx"] = idx
			continue

		var moved := absi(idx - int(r["last_idx"]))
		if moved > int(n / 2.0):
			moved = n - moved
		if moved >= 3:
			r["last_idx"] = idx
			r["stall"] = 0.0
		else:
			if state == State.RACING and race_started:
				r["stall"] += delta
				if r["stall"] > 3.0:
					_respawn_ai(car, idx)
					r["stall"] = 0.0
					r["last_idx"] = idx
			else:
				r["stall"] = 0.0


func _respawn_ai(car, idx: int) -> void:
	var respawn_dir := _track_dir(idx)
	car.respawn(Transform3D(Basis.looking_at(respawn_dir, Vector3.UP),
			track[idx] + Vector3(0, 0.7, 0)))


# ---------------------------------------------------------------
# UI
# ---------------------------------------------------------------
func _build_ui() -> void:
	var layer := CanvasLayer.new()
	layer.name = "UI"
	layer.layer = 2
	add_child(layer)

	hud = Label.new()
	hud.position = Vector2(26, 18)
	hud.add_theme_font_size_override("font_size", 22)
	hud.add_theme_color_override("font_outline_color", Color.BLACK)
	hud.add_theme_constant_override("outline_size", 8)
	layer.add_child(hud)

	hud2 = Label.new()
	hud2.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	hud2.offset_left = -430.0
	hud2.offset_right = -26.0
	hud2.offset_top = 18.0
	hud2.offset_bottom = 220.0
	hud2.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hud2.add_theme_font_size_override("font_size", 22)
	hud2.add_theme_color_override("font_outline_color", Color.BLACK)
	hud2.add_theme_constant_override("outline_size", 8)
	hud2.visible = false
	layer.add_child(hud2)

	minimap = Control.new()
	minimap.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT)
	minimap.offset_left = -274.0
	minimap.offset_top = -246.0
	minimap.offset_right = -22.0
	minimap.offset_bottom = -22.0
	minimap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	minimap.draw.connect(_draw_minimap)
	layer.add_child(minimap)

	countdown_label = Label.new()
	countdown_label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	countdown_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	countdown_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	countdown_label.add_theme_font_size_override("font_size", 140)
	countdown_label.add_theme_color_override("font_color", Color(1.0, 0.83, 0.25))
	countdown_label.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	countdown_label.add_theme_constant_override("outline_size", 18)
	countdown_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	countdown_label.visible = false
	layer.add_child(countdown_label)

	wrong_way_p1 = _make_wrong_way_label()
	layer.add_child(wrong_way_p1)
	wrong_way_p2 = _make_wrong_way_label()
	wrong_way_p2.visible = false
	layer.add_child(wrong_way_p2)

	_build_menu(layer)
	_build_color_screen(layer)
	_build_vehicle_screen(layer)
	_build_settings_screen(layer)
	_build_results(layer)
	_build_victory(layer)
	_build_pause_menu(layer)


func _make_wrong_way_label() -> Label:
	var label := Label.new()
	label.text = "WRONG WAY!"
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", 54)
	label.add_theme_color_override("font_color", Color(1.0, 0.12, 0.08))
	label.add_theme_color_override("font_outline_color", Color(0.12, 0.0, 0.0))
	label.add_theme_constant_override("outline_size", 12)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.visible = false
	return label


func _layout_wrong_way_labels() -> void:
	if wrong_way_p1 == null:
		return
	_place_wrong_way_label(wrong_way_p1, 0.0, 0.5 if two_player else 1.0)
	if wrong_way_p2 != null:
		_place_wrong_way_label(wrong_way_p2, 0.5, 1.0)


func _place_wrong_way_label(label: Label, left: float, right: float) -> void:
	label.anchor_left = left
	label.anchor_right = right
	label.anchor_top = 0.0
	label.anchor_bottom = 0.0
	label.offset_left = 0.0
	label.offset_right = 0.0
	label.offset_top = 172.0
	label.offset_bottom = 258.0


func _make_button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(330, 62)
	b.add_theme_font_size_override("font_size", 28)
	b.add_theme_color_override("font_color", Color(0.05, 0.06, 0.07))
	b.add_theme_color_override("font_hover_color", Color(0.03, 0.03, 0.04))
	b.add_theme_color_override("font_pressed_color", Color(0.03, 0.03, 0.04))

	b.add_theme_stylebox_override("normal", _button_style(Color(0.95, 0.55, 0.12)))
	b.add_theme_stylebox_override("hover", _button_style(Color(1.0, 0.68, 0.25)))
	b.add_theme_stylebox_override("pressed", _button_style(Color(0.8, 0.42, 0.07)))
	b.add_theme_stylebox_override("focus", _button_style(Color(1.0, 0.72, 0.32)))
	b.pressed.connect(cb)
	return b


func _make_small_button(text: String, cb: Callable, size := Vector2(52, 44)) -> Button:
	var b := _make_button(text, cb)
	b.custom_minimum_size = size
	b.add_theme_font_size_override("font_size", 22)
	return b


func _button_style(c: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = c
	sb.corner_radius_top_left = 9
	sb.corner_radius_top_right = 9
	sb.corner_radius_bottom_left = 9
	sb.corner_radius_bottom_right = 9
	sb.content_margin_left = 18
	sb.content_margin_right = 18
	sb.content_margin_top = 10
	sb.content_margin_bottom = 10
	return sb


func _swatch_style(c: Color, selected: bool) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = c
	sb.corner_radius_top_left = 8
	sb.corner_radius_top_right = 8
	sb.corner_radius_bottom_left = 8
	sb.corner_radius_bottom_right = 8
	var bw := 4 if selected else 2
	sb.border_width_left = bw
	sb.border_width_right = bw
	sb.border_width_top = bw
	sb.border_width_bottom = bw
	sb.border_color = Color.WHITE if selected else Color(0.0, 0.0, 0.0, 0.55)
	return sb


func _make_row(label_text: String, control_node: Control) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 14)
	var l := Label.new()
	l.text = label_text
	l.custom_minimum_size = Vector2(126, 0)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	l.add_theme_font_size_override("font_size", 22)
	l.add_theme_color_override("font_color", Color(0.78, 0.85, 0.9))
	row.add_child(l)
	row.add_child(control_node)
	return row


func _build_menu(layer: CanvasLayer) -> void:
	menu_root = Control.new()
	menu_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.add_child(menu_root)

	var dim := ColorRect.new()
	dim.color = Color(0.02, 0.04, 0.06, 0.82)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	menu_root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	menu_root.add_child(center)

	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 12)
	center.add_child(box)

	var title := Label.new()
	title.text = "REALISTIC RACER"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 66)
	title.add_theme_color_override("font_color", Color(1.0, 0.62, 0.16))
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	title.add_theme_constant_override("outline_size", 12)
	box.add_child(title)

	menu_subtitle = Label.new()
	menu_subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	menu_subtitle.add_theme_font_size_override("font_size", 23)
	menu_subtitle.add_theme_color_override("font_color", Color(0.84, 0.9, 0.95))
	box.add_child(menu_subtitle)

	var gap := Control.new()
	gap.custom_minimum_size = Vector2(0, 8)
	box.add_child(gap)

	# Laps selector
	var laps_box := HBoxContainer.new()
	laps_box.add_theme_constant_override("separation", 10)
	var minus := _make_small_button("-", _cycle_laps.bind(-1))
	laps_box.add_child(minus)
	laps_label = Label.new()
	laps_label.custom_minimum_size = Vector2(46, 0)
	laps_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	laps_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	laps_label.add_theme_font_size_override("font_size", 27)
	laps_label.add_theme_color_override("font_color", Color(1.0, 0.83, 0.25))
	laps_box.add_child(laps_label)
	var plus := _make_small_button("+", _cycle_laps.bind(1))
	laps_box.add_child(plus)
	box.add_child(_make_row("LAPS", laps_box))

	# Player count
	players_btn = _make_small_button("1 PLAYER", _toggle_players, Vector2(190, 44))
	box.add_child(_make_row("PLAYERS", players_btn))

	# Vehicle model
	var vehicle_btn := _make_small_button("SELECT CAR", _show_vehicle_select, Vector2(190, 44))
	box.add_child(_make_row("VEHICLE", vehicle_btn))

	# Car color
	var color_btn := _make_small_button("CAR COLOR", _show_color_select, Vector2(190, 44))
	box.add_child(_make_row("CAR", color_btn))

	var settings_btn := _make_small_button("SETTINGS", _show_settings, Vector2(190, 44))
	box.add_child(_make_row("OPTIONS", settings_btn))

	var start_btn := _make_button("START RACE", _start_race)
	start_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.add_child(start_btn)

	controls_label = Label.new()
	controls_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	controls_label.add_theme_font_size_override("font_size", 16)
	controls_label.add_theme_color_override("font_color", Color(0.72, 0.79, 0.85))
	box.add_child(controls_label)


func _build_color_screen(layer: CanvasLayer) -> void:
	color_root = Control.new()
	color_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	color_root.visible = false
	layer.add_child(color_root)

	var dim := ColorRect.new()
	dim.color = Color(0.02, 0.04, 0.06, 0.9)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	color_root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	color_root.add_child(center)

	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 14)
	center.add_child(box)

	var title := Label.new()
	title.text = "SELECT CAR COLOR"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 48)
	title.add_theme_color_override("font_color", Color(1.0, 0.68, 0.2))
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	title.add_theme_constant_override("outline_size", 10)
	box.add_child(title)

	var p1_label := Label.new()
	p1_label.text = "PLAYER 1"
	p1_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	p1_label.add_theme_font_size_override("font_size", 22)
	p1_label.add_theme_color_override("font_color", Color(0.8, 0.87, 0.93))
	box.add_child(p1_label)

	var grid1 := GridContainer.new()
	grid1.columns = 10
	grid1.add_theme_constant_override("h_separation", 8)
	grid1.add_theme_constant_override("v_separation", 8)
	box.add_child(grid1)
	for i in CAR_COLORS.size():
		var b := _make_color_button(1, i)
		grid1.add_child(b)
		color_buttons_p1.append(b)

	p1_selected_label = Label.new()
	p1_selected_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	p1_selected_label.add_theme_font_size_override("font_size", 19)
	p1_selected_label.add_theme_color_override("font_color", Color(1.0, 0.83, 0.25))
	box.add_child(p1_selected_label)

	p2_color_section = VBoxContainer.new()
	p2_color_section.add_theme_constant_override("separation", 8)
	p2_color_section.visible = false
	box.add_child(p2_color_section)

	var p2_label := Label.new()
	p2_label.text = "PLAYER 2"
	p2_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	p2_label.add_theme_font_size_override("font_size", 22)
	p2_label.add_theme_color_override("font_color", Color(0.8, 0.87, 0.93))
	p2_color_section.add_child(p2_label)

	var grid2 := GridContainer.new()
	grid2.columns = 10
	grid2.add_theme_constant_override("h_separation", 8)
	grid2.add_theme_constant_override("v_separation", 8)
	p2_color_section.add_child(grid2)
	for i in CAR_COLORS.size():
		var b := _make_color_button(2, i)
		grid2.add_child(b)
		color_buttons_p2.append(b)

	p2_selected_label = Label.new()
	p2_selected_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	p2_selected_label.add_theme_font_size_override("font_size", 19)
	p2_selected_label.add_theme_color_override("font_color", Color(1.0, 0.83, 0.25))
	p2_color_section.add_child(p2_selected_label)

	var back := _make_button("BACK", _hide_color_select)
	back.custom_minimum_size = Vector2(240, 52)
	back.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.add_child(back)


func _make_color_button(player: int, index: int) -> Button:
	var b := Button.new()
	b.custom_minimum_size = Vector2(58, 58)
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_stylebox_override("normal", _swatch_style(CAR_COLORS[index], false))
	b.add_theme_stylebox_override("hover", _swatch_style(CAR_COLORS[index].lightened(0.18), false))
	b.add_theme_stylebox_override("pressed", _swatch_style(CAR_COLORS[index].darkened(0.2), false))
	b.add_theme_stylebox_override("focus", _swatch_style(CAR_COLORS[index], false))
	b.pressed.connect(_select_color.bind(player, index))
	return b


func _build_vehicle_screen(layer: CanvasLayer) -> void:
	vehicle_root = Control.new()
	vehicle_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vehicle_root.visible = false
	layer.add_child(vehicle_root)

	var dim := ColorRect.new()
	dim.color = Color(0.02, 0.04, 0.06, 0.9)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vehicle_root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vehicle_root.add_child(center)

	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 14)
	center.add_child(box)

	var title := Label.new()
	title.text = "SELECT VEHICLE"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 48)
	title.add_theme_color_override("font_color", Color(1.0, 0.68, 0.2))
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	title.add_theme_constant_override("outline_size", 10)
	box.add_child(title)

	var p1_label := Label.new()
	p1_label.text = "PLAYER 1"
	p1_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	p1_label.add_theme_font_size_override("font_size", 22)
	p1_label.add_theme_color_override("font_color", Color(0.8, 0.87, 0.93))
	box.add_child(p1_label)
	box.add_child(_make_vehicle_options(1))
	p1_vehicle_label = _make_vehicle_selected_label()
	box.add_child(p1_vehicle_label)

	p2_vehicle_section = VBoxContainer.new()
	p2_vehicle_section.add_theme_constant_override("separation", 8)
	p2_vehicle_section.visible = false
	box.add_child(p2_vehicle_section)

	var p2_label := Label.new()
	p2_label.text = "PLAYER 2"
	p2_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	p2_label.add_theme_font_size_override("font_size", 22)
	p2_label.add_theme_color_override("font_color", Color(0.8, 0.87, 0.93))
	p2_vehicle_section.add_child(p2_label)
	p2_vehicle_section.add_child(_make_vehicle_options(2))
	p2_vehicle_label = _make_vehicle_selected_label()
	p2_vehicle_section.add_child(p2_vehicle_label)

	var back := _make_button("BACK", _hide_vehicle_select)
	back.custom_minimum_size = Vector2(240, 52)
	back.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.add_child(back)


func _make_vehicle_options(player: int) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 12)
	for i in CAR_MODEL_NAMES.size():
		var b := _make_button(CAR_MODEL_NAMES[i], _select_vehicle.bind(player, i))
		b.custom_minimum_size = Vector2(270, 56)
		b.add_theme_font_size_override("font_size", 21)
		row.add_child(b)
		if player == 1:
			vehicle_buttons_p1.append(b)
		else:
			vehicle_buttons_p2.append(b)
	return row


func _make_vehicle_selected_label() -> Label:
	var label := Label.new()
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", 19)
	label.add_theme_color_override("font_color", Color(1.0, 0.83, 0.25))
	return label


func _build_results(layer: CanvasLayer) -> void:
	result_root = Control.new()
	result_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	result_root.visible = false
	layer.add_child(result_root)

	var dim := ColorRect.new()
	dim.color = Color(0.02, 0.04, 0.06, 0.86)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	result_root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	result_root.add_child(center)

	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 18)
	center.add_child(box)

	var title := Label.new()
	title.text = "RACE COMPLETE"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 58)
	title.add_theme_color_override("font_color", Color(1.0, 0.68, 0.2))
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	title.add_theme_constant_override("outline_size", 10)
	box.add_child(title)

	result_label = Label.new()
	result_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	result_label.add_theme_font_size_override("font_size", 25)
	result_label.add_theme_color_override("font_color", Color(0.9, 0.94, 0.98))
	result_label.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	result_label.add_theme_constant_override("outline_size", 6)
	box.add_child(result_label)

	box.add_child(_result_buttons())


func _build_victory(layer: CanvasLayer) -> void:
	victory_root = Control.new()
	victory_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	victory_root.visible = false
	layer.add_child(victory_root)

	var dim := ColorRect.new()
	dim.color = Color(0.1, 0.06, 0.01, 0.86)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	victory_root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	victory_root.add_child(center)

	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 18)
	center.add_child(box)

	victory_title = Label.new()
	victory_title.text = "★  VICTORY  ★"
	victory_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	victory_title.add_theme_font_size_override("font_size", 88)
	victory_title.add_theme_color_override("font_color", Color(1.0, 0.8, 0.18))
	victory_title.add_theme_color_override("font_outline_color", Color(0.15, 0.06, 0.0))
	victory_title.add_theme_constant_override("outline_size", 16)
	box.add_child(victory_title)

	victory_label = Label.new()
	victory_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	victory_label.add_theme_font_size_override("font_size", 27)
	victory_label.add_theme_color_override("font_color", Color(1.0, 0.94, 0.82))
	victory_label.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	victory_label.add_theme_constant_override("outline_size", 6)
	box.add_child(victory_label)

	box.add_child(_result_buttons())


func _build_pause_menu(layer: CanvasLayer) -> void:
	pause_root = Control.new()
	pause_root.name = "PauseMenu"
	pause_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	pause_root.visible = false
	pause_root.process_mode = Node.PROCESS_MODE_WHEN_PAUSED
	pause_root.z_index = 20
	layer.add_child(pause_root)

	var dim := ColorRect.new()
	dim.color = Color(0.01, 0.02, 0.04, 0.66)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	pause_root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	pause_root.add_child(center)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(560, 0)
	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = Color(0.06, 0.08, 0.11, 0.96)
	panel_style.border_color = Color(0.95, 0.62, 0.2, 0.85)
	panel_style.border_width_left = 2
	panel_style.border_width_right = 2
	panel_style.border_width_top = 2
	panel_style.border_width_bottom = 2
	panel_style.corner_radius_top_left = 12
	panel_style.corner_radius_top_right = 12
	panel_style.corner_radius_bottom_left = 12
	panel_style.corner_radius_bottom_right = 12
	panel_style.content_margin_left = 34
	panel_style.content_margin_right = 34
	panel_style.content_margin_top = 28
	panel_style.content_margin_bottom = 28
	panel.add_theme_stylebox_override("panel", panel_style)
	center.add_child(panel)

	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 14)
	panel.add_child(box)

	var title := Label.new()
	title.text = "PAUSED"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 64)
	title.add_theme_color_override("font_color", Color(1.0, 0.72, 0.2))
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	title.add_theme_constant_override("outline_size", 10)
	box.add_child(title)

	var subtitle := Label.new()
	subtitle.text = "Race on hold. Take a breath, then get back out there."
	subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	subtitle.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	subtitle.custom_minimum_size = Vector2(440, 0)
	subtitle.add_theme_font_size_override("font_size", 18)
	subtitle.add_theme_color_override("font_color", Color(0.78, 0.85, 0.92))
	box.add_child(subtitle)

	pause_resume_btn = _make_button("RESUME", _resume_race)
	pause_resume_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.add_child(pause_resume_btn)

	var restart := _make_button("RESTART RACE", _restart_race)
	restart.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.add_child(restart)

	var settings := _make_button("SETTINGS", _show_settings_from_pause)
	settings.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.add_child(settings)

	var menu_btn := _make_button("MAIN MENU", _show_menu)
	menu_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.add_child(menu_btn)

	var exit_btn := _make_button("EXIT GAME", _show_exit_confirm)
	exit_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.add_child(exit_btn)

	_build_exit_confirm(layer)


func _build_exit_confirm(layer: CanvasLayer) -> void:
	exit_confirm_root = Control.new()
	exit_confirm_root.name = "ExitConfirm"
	exit_confirm_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	exit_confirm_root.visible = false
	exit_confirm_root.process_mode = Node.PROCESS_MODE_WHEN_PAUSED
	exit_confirm_root.z_index = 40
	layer.add_child(exit_confirm_root)

	var dim := ColorRect.new()
	dim.color = Color(0.01, 0.02, 0.04, 0.72)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	exit_confirm_root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	exit_confirm_root.add_child(center)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(560, 0)
	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = Color(0.06, 0.08, 0.11, 0.97)
	panel_style.border_color = Color(0.95, 0.62, 0.2, 0.85)
	panel_style.border_width_left = 2
	panel_style.border_width_right = 2
	panel_style.border_width_top = 2
	panel_style.border_width_bottom = 2
	panel_style.corner_radius_top_left = 12
	panel_style.corner_radius_top_right = 12
	panel_style.corner_radius_bottom_left = 12
	panel_style.corner_radius_bottom_right = 12
	panel_style.content_margin_left = 34
	panel_style.content_margin_right = 34
	panel_style.content_margin_top = 28
	panel_style.content_margin_bottom = 28
	panel.add_theme_stylebox_override("panel", panel_style)
	center.add_child(panel)

	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 16)
	panel.add_child(box)

	var title := Label.new()
	title.text = "EXIT GAME?"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 56)
	title.add_theme_color_override("font_color", Color(1.0, 0.72, 0.2))
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	title.add_theme_constant_override("outline_size", 10)
	box.add_child(title)

	var msg := Label.new()
	msg.text = "Are you sure you want to close Realistic Racer?"
	msg.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	msg.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	msg.custom_minimum_size = Vector2(440, 0)
	msg.add_theme_font_size_override("font_size", 20)
	msg.add_theme_color_override("font_color", Color(0.86, 0.9, 0.94))
	box.add_child(msg)

	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 22)
	box.add_child(row)

	exit_no_btn = _make_button("NO", _cancel_exit_confirm)
	exit_no_btn.custom_minimum_size = Vector2(180, 58)
	row.add_child(exit_no_btn)

	var yes_btn := _make_button("YES", _confirm_exit_game)
	yes_btn.custom_minimum_size = Vector2(180, 58)
	row.add_child(yes_btn)


func _result_buttons() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 22)
	var again := _make_button("RACE AGAIN", _start_race)
	again.custom_minimum_size = Vector2(240, 58)
	row.add_child(again)
	var menu_button := _make_button("MAIN MENU", _show_menu)
	menu_button.custom_minimum_size = Vector2(240, 58)
	row.add_child(menu_button)
	return row


func _build_settings_screen(layer: CanvasLayer) -> void:
	settings_root = Control.new()
	settings_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	settings_root.visible = false
	# Must stay interactive when opened from the pause menu (SceneTree paused).
	settings_root.process_mode = Node.PROCESS_MODE_ALWAYS
	settings_root.z_index = 30
	layer.add_child(settings_root)

	var dim := ColorRect.new()
	dim.color = Color(0.02, 0.04, 0.06, 0.9)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	settings_root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	settings_root.add_child(center)

	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 14)
	center.add_child(box)

	var title := Label.new()
	title.text = "SETTINGS"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 52)
	title.add_theme_color_override("font_color", Color(1.0, 0.68, 0.2))
	title.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	title.add_theme_constant_override("outline_size", 10)
	box.add_child(title)

	var subtitle := Label.new()
	subtitle.text = "Changes are saved automatically"
	subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	subtitle.add_theme_font_size_override("font_size", 17)
	subtitle.add_theme_color_override("font_color", Color(0.75, 0.82, 0.88))
	box.add_child(subtitle)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(680, 0)
	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = Color(0.06, 0.08, 0.11, 0.92)
	panel_style.border_color = Color(0.35, 0.42, 0.5, 0.8)
	panel_style.border_width_left = 2
	panel_style.border_width_right = 2
	panel_style.border_width_top = 2
	panel_style.border_width_bottom = 2
	panel_style.corner_radius_top_left = 10
	panel_style.corner_radius_top_right = 10
	panel_style.corner_radius_bottom_left = 10
	panel_style.corner_radius_bottom_right = 10
	panel_style.content_margin_left = 24
	panel_style.content_margin_right = 24
	panel_style.content_margin_top = 18
	panel_style.content_margin_bottom = 18
	panel.add_theme_stylebox_override("panel", panel_style)
	box.add_child(panel)

	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 16)
	panel.add_child(rows)

	# Graphics preset
	var graphics_box := HBoxContainer.new()
	graphics_box.add_theme_constant_override("separation", 10)
	var prev_g := _make_small_button("<", _cycle_graphics_preset.bind(-1), Vector2(52, 44))
	graphics_box.add_child(prev_g)
	graphics_preset_value = Label.new()
	graphics_preset_value.custom_minimum_size = Vector2(140, 0)
	graphics_preset_value.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	graphics_preset_value.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	graphics_preset_value.add_theme_font_size_override("font_size", 27)
	graphics_preset_value.add_theme_color_override("font_color", Color(1.0, 0.83, 0.25))
	graphics_box.add_child(graphics_preset_value)
	var next_g := _make_small_button(">", _cycle_graphics_preset.bind(1), Vector2(52, 44))
	graphics_box.add_child(next_g)
	rows.add_child(_make_settings_row("GRAPHICS", graphics_box, "Low = better FPS on integrated GPUs"))

	# Audio sliders
	master_slider = HSlider.new()
	master_value_label = Label.new()
	rows.add_child(_make_audio_row("MASTER", master_slider, master_value_label, _on_master_volume_changed))

	engine_slider = HSlider.new()
	engine_value_label = Label.new()
	rows.add_child(_make_audio_row("ENGINE", engine_slider, engine_value_label, _on_engine_volume_changed))

	effects_slider = HSlider.new()
	effects_value_label = Label.new()
	rows.add_child(_make_audio_row("EFFECTS", effects_slider, effects_value_label, _on_effects_volume_changed))

	# Controller
	deadzone_slider = HSlider.new()
	deadzone_value_label = Label.new()
	rows.add_child(_make_slider_row("DEADZONE", deadzone_slider, deadzone_value_label, _on_deadzone_changed, 5.0, 40.0))
	vibration_check = CheckBox.new()
	vibration_check.text = "ENABLED"
	vibration_check.add_theme_font_size_override("font_size", 18)
	vibration_check.toggled.connect(_on_vibration_toggled)
	rows.add_child(_make_settings_row("VIBRATION", vibration_check, "Short feedback on reset and race finish"))

	var note := Label.new()
	note.text = "Master affects all sound. Engine and Effects control their own channels.\nController settings apply to connected gamepads."
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	note.add_theme_font_size_override("font_size", 15)
	note.add_theme_color_override("font_color", Color(0.68, 0.75, 0.82))
	box.add_child(note)

	var back := _make_button("BACK", _hide_settings)
	back.custom_minimum_size = Vector2(240, 52)
	back.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.add_child(back)

	_sync_settings_ui()


func _make_settings_row(label_text: String, control_node: Control, hint: String = "") -> VBoxContainer:
	var wrap := VBoxContainer.new()
	wrap.add_theme_constant_override("separation", 4)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 14)
	var l := Label.new()
	l.text = label_text
	l.custom_minimum_size = Vector2(130, 0)
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", 22)
	l.add_theme_color_override("font_color", Color(0.82, 0.88, 0.94))
	row.add_child(l)
	row.add_child(control_node)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wrap.add_child(row)
	if hint != "":
		var h := Label.new()
		h.text = hint
		h.add_theme_font_size_override("font_size", 14)
		h.add_theme_color_override("font_color", Color(0.62, 0.7, 0.77))
		h.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		wrap.add_child(h)
	return wrap


func _make_audio_row(label_text: String, slider: HSlider, value_label: Label, changed: Callable) -> VBoxContainer:
	var box := HBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 12)
	slider.min_value = 0.0
	slider.max_value = 100.0
	slider.step = 1.0
	slider.custom_minimum_size = Vector2(360, 30)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.value_changed.connect(changed)
	box.add_child(slider)
	value_label.custom_minimum_size = Vector2(62, 0)
	value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	value_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	value_label.add_theme_font_size_override("font_size", 20)
	value_label.add_theme_color_override("font_color", Color(1.0, 0.83, 0.25))
	box.add_child(value_label)
	return _make_settings_row(label_text, box)


func _make_slider_row(label_text: String, slider: HSlider, value_label: Label, changed: Callable, min_value: float, max_value: float) -> VBoxContainer:
	var box := HBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 12)
	slider.min_value = min_value
	slider.max_value = max_value
	slider.step = 1.0
	slider.custom_minimum_size = Vector2(360, 30)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.value_changed.connect(changed)
	box.add_child(slider)
	value_label.custom_minimum_size = Vector2(62, 0)
	value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	value_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	value_label.add_theme_font_size_override("font_size", 20)
	value_label.add_theme_color_override("font_color", Color(1.0, 0.83, 0.25))
	box.add_child(value_label)
	return _make_settings_row(label_text, box)


func _sync_settings_ui() -> void:
	var sm := _settings_manager()
	var im := _input_manager()
	if sm == null:
		if graphics_preset_value != null:
			graphics_preset_value.text = "Medium"
		_sync_volume_slider(master_slider, master_value_label, 0.8)
		_sync_volume_slider(engine_slider, engine_value_label, 0.8)
		_sync_volume_slider(effects_slider, effects_value_label, 0.8)
		_sync_controller_settings_ui(im, null)
		return
	if graphics_preset_value != null:
		var preset_name: String = str(sm.call("get_graphics_preset"))
		graphics_preset_value.text = str(sm.call("get_graphics_preset_label", preset_name))
	_sync_volume_slider(master_slider, master_value_label, float(sm.call("get_master_volume")))
	_sync_volume_slider(engine_slider, engine_value_label, float(sm.call("get_engine_volume")))
	_sync_volume_slider(effects_slider, effects_value_label, float(sm.call("get_effects_volume")))
	_sync_controller_settings_ui(im, sm)


func _sync_controller_settings_ui(im: Node, sm: Node) -> void:
	var deadzone := 0.2
	var vibration := false
	if im != null:
		deadzone = float(im.call("get_deadzone"))
		vibration = bool(im.call("is_vibration_enabled"))
	elif sm != null and sm.has_method("get_joypad_deadzone"):
		deadzone = float(sm.call("get_joypad_deadzone"))
		vibration = bool(sm.call("is_vibration_enabled"))
	_sync_deadzone_ui(deadzone)
	if vibration_check != null:
		vibration_check.set_pressed_no_signal(vibration)


func _sync_deadzone_ui(value: float) -> void:
	if deadzone_slider == null or deadzone_value_label == null:
		return
	var pct := int(round(clampf(value, 0.0, 1.0) * 100.0))
	deadzone_slider.set_value_no_signal(clampf(float(pct), deadzone_slider.min_value, deadzone_slider.max_value))
	deadzone_value_label.text = "%d%%" % pct


func _sync_volume_slider(slider: HSlider, value_label: Label, value: float) -> void:
	if slider == null or value_label == null:
		return
	var pct := int(round(clampf(value, 0.0, 1.0) * 100.0))
	slider.set_value_no_signal(pct)
	value_label.text = "%d%%" % pct


func _cycle_graphics_preset(dir: int) -> void:
	var sm := _settings_manager()
	if sm == null:
		return
	var presets: Array = sm.call("get_graphics_presets")
	var current: String = str(sm.call("get_graphics_preset"))
	var idx := presets.find(current)
	if idx < 0:
		idx = 1
	idx = (idx + dir + presets.size()) % presets.size()
	sm.call("set_graphics_preset", str(presets[idx]))
	_apply_graphics_settings()
	_sync_settings_ui()


func _on_master_volume_changed(value: float) -> void:
	var sm := _settings_manager()
	if sm == null:
		return
	sm.call("set_master_volume", value / 100.0)
	_sync_volume_slider(master_slider, master_value_label, float(sm.call("get_master_volume")))


func _on_engine_volume_changed(value: float) -> void:
	var sm := _settings_manager()
	if sm == null:
		return
	sm.call("set_engine_volume", value / 100.0)
	_sync_volume_slider(engine_slider, engine_value_label, float(sm.call("get_engine_volume")))


func _on_effects_volume_changed(value: float) -> void:
	var sm := _settings_manager()
	if sm == null:
		return
	sm.call("set_effects_volume", value / 100.0)
	_sync_volume_slider(effects_slider, effects_value_label, float(sm.call("get_effects_volume")))


func _on_deadzone_changed(value: float) -> void:
	var im := _input_manager()
	if im != null:
		im.call("set_deadzone", value / 100.0)
		_sync_deadzone_ui(float(im.call("get_deadzone")))
		return
	var sm := _settings_manager()
	if sm != null and sm.has_method("set_joypad_deadzone"):
		sm.call("set_joypad_deadzone", value / 100.0)
		_sync_deadzone_ui(value / 100.0)


func _on_vibration_toggled(pressed: bool) -> void:
	var im := _input_manager()
	if im != null:
		im.call("set_vibration_enabled", pressed)
		return
	var sm := _settings_manager()
	if sm != null and sm.has_method("set_vibration_enabled"):
		sm.call("set_vibration_enabled", pressed)


func _on_joypads_changed() -> void:
	if state == State.MENU and menu_subtitle != null:
		_update_menu_text()


func _settings_manager() -> Node:
	return get_node_or_null("/root/SettingsManager")


func _input_manager() -> Node:
	return get_node_or_null("/root/InputManager")


func _apply_graphics_settings() -> void:
	var sm := _settings_manager()
	if sm != null and sm.has_method("apply_graphics_to_node"):
		sm.call("apply_graphics_to_node", self)


# ---------------------------------------------------------------
# Menu actions
# ---------------------------------------------------------------
func _cycle_laps(dir: int) -> void:
	var idx := LAP_OPTIONS.find(selected_laps)
	if idx < 0:
		idx = 0
	idx = (idx + dir + LAP_OPTIONS.size()) % LAP_OPTIONS.size()
	selected_laps = int(LAP_OPTIONS[idx])
	_update_menu_text()


func _toggle_players() -> void:
	two_player = not two_player
	_configure_field()
	_update_menu_text()


func _show_color_select() -> void:
	menu_root.visible = false
	vehicle_root.visible = false
	color_root.visible = true
	_refresh_color_buttons()


func _hide_color_select() -> void:
	color_root.visible = false
	menu_root.visible = true


func _show_vehicle_select() -> void:
	menu_root.visible = false
	color_root.visible = false
	vehicle_root.visible = true
	_refresh_vehicle_buttons()


func _hide_vehicle_select() -> void:
	vehicle_root.visible = false
	menu_root.visible = true


func _show_settings() -> void:
	menu_root.visible = false
	settings_root.visible = true
	_sync_settings_ui()


func _show_settings_from_pause() -> void:
	if state != State.PAUSED:
		return
	pause_root.visible = false
	if exit_confirm_root != null:
		exit_confirm_root.visible = false
	settings_root.visible = true
	_sync_settings_ui()


func _hide_settings() -> void:
	settings_root.visible = false
	if get_tree().paused and state == State.PAUSED:
		# Settings opened from the pause menu: return to the pause overlay.
		pause_root.visible = true
		_focus_pause_button()
	else:
		menu_root.visible = true
	_sync_settings_ui()


# ---------------------------------------------------------------
# Pause / restart transitions
# ---------------------------------------------------------------
func _on_pause_pressed() -> void:
	# InputManager turns ESC and gamepad Start into this single request.
	match state:
		State.RACING:
			_pause_race()
		State.PAUSED:
			if exit_confirm_root != null and exit_confirm_root.visible:
				_cancel_exit_confirm()
			elif settings_root != null and settings_root.visible:
				_hide_settings()
			elif pause_root != null and pause_root.visible:
				_resume_race()
			else:
				_open_pause_overlay()
		State.FINISHED:
			# Results/victory keep the old ESC-to-menu behaviour, never pause.
			_show_menu()
		_:
			pass


func _pause_race() -> void:
	if state != State.RACING:
		return
	state = State.PAUSED
	# Freezes physics, timers, car scripts and effects in one step. Only nodes
	# with an explicit process_mode (pause/settings UI) keep running.
	get_tree().paused = true
	var im := _input_manager()
	if im != null:
		im.stop_all_vibration()
	if settings_root != null:
		settings_root.visible = false
	if exit_confirm_root != null:
		exit_confirm_root.visible = false
	pause_root.visible = true
	# The race hides the cursor; reveal it so the overlay is mouse-friendly.
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_focus_pause_button()


func _open_pause_overlay() -> void:
	if state != State.PAUSED:
		return
	pause_root.visible = true
	_focus_pause_button()


func _focus_pause_button() -> void:
	if pause_root != null and pause_root.visible and pause_resume_btn != null:
		pause_resume_btn.grab_focus()


func _show_exit_confirm() -> void:
	if state != State.PAUSED or not get_tree().paused or exit_confirm_root == null:
		return
	pause_root.visible = false
	settings_root.visible = false
	exit_confirm_root.visible = true
	# Focus NO by default so a stray Start/Enter keeps the player in the game.
	_focus_exit_confirm()


func _focus_exit_confirm() -> void:
	if exit_confirm_root != null and exit_confirm_root.visible and exit_no_btn != null:
		exit_no_btn.grab_focus()


func _cancel_exit_confirm() -> void:
	if exit_confirm_root == null or not exit_confirm_root.visible:
		return
	exit_confirm_root.visible = false
	if state == State.PAUSED:
		pause_root.visible = true
		_focus_pause_button()


func _confirm_exit_game() -> void:
	# Quitting tears the tree down, but stop feedback first so nothing lingers.
	var im := _input_manager()
	if im != null:
		im.stop_all_vibration()
	if applause_player != null:
		applause_player.stop()
	exit_confirm_root.visible = false
	get_tree().quit()


func _resume_race() -> void:
	if state != State.PAUSED:
		return
	pause_root.visible = false
	settings_root.visible = false
	if exit_confirm_root != null:
		exit_confirm_root.visible = false
	state = State.RACING
	# Unpausing continues the same race: no positions, timers or laps reset.
	get_tree().paused = false
	Input.mouse_mode = Input.MOUSE_MODE_HIDDEN


func _restart_race() -> void:
	pause_root.visible = false
	settings_root.visible = false
	if exit_confirm_root != null:
		exit_confirm_root.visible = false
	get_tree().paused = false
	_start_race()


func _select_color(player: int, index: int) -> void:
	var chosen := clampi(index, 0, CAR_COLORS.size() - 1)
	if player == 2:
		p2_color_index = chosen
		_assign_field_colors(2)
	else:
		p1_color_index = chosen
		_assign_field_colors(1)
	for r in racers:
		_apply_racer_color(r)
	_refresh_color_buttons()


func _refresh_color_buttons() -> void:
	if p1_selected_label == null:
		return
	for i in color_buttons_p1.size():
		var selected := i == p1_color_index
		color_buttons_p1[i].add_theme_stylebox_override("normal", _swatch_style(CAR_COLORS[i], selected))
		color_buttons_p1[i].add_theme_stylebox_override("focus", _swatch_style(CAR_COLORS[i], selected))
	p1_selected_label.text = "Selected: %s" % COLOR_NAMES[p1_color_index]
	for i in color_buttons_p2.size():
		var selected := i == p2_color_index
		color_buttons_p2[i].add_theme_stylebox_override("normal", _swatch_style(CAR_COLORS[i], selected))
		color_buttons_p2[i].add_theme_stylebox_override("focus", _swatch_style(CAR_COLORS[i], selected))
	p2_selected_label.text = "Selected: %s" % COLOR_NAMES[p2_color_index]
	if p2_color_section != null:
		p2_color_section.visible = two_player


func _select_vehicle(_player: int, index: int) -> void:
	selected_model = clampi(index, 0, CAR_MODEL_NAMES.size() - 1)
	for r in racers:
		_apply_racer_appearance(r)
	_refresh_vehicle_buttons()


func _refresh_vehicle_buttons() -> void:
	if p1_vehicle_label == null:
		return
	for i in vehicle_buttons_p1.size():
		vehicle_buttons_p1[i].text = ("* " if i == selected_model else "   ") + CAR_MODEL_NAMES[i]
	p1_vehicle_label.text = "Selected: %s" % CAR_MODEL_NAMES[selected_model]
	for i in vehicle_buttons_p2.size():
		vehicle_buttons_p2[i].text = ("* " if i == selected_model else "   ") + CAR_MODEL_NAMES[i]
	p2_vehicle_label.text = "Selected: %s" % CAR_MODEL_NAMES[selected_model]
	if p2_vehicle_section != null:
		p2_vehicle_section.visible = two_player


func _update_menu_text() -> void:
	if menu_subtitle == null:
		return
	menu_subtitle.text = "Procedural Circuit  •  %d Laps  •  %d Cars  •  %s" % [
		selected_laps, RACER_COUNT, "2 Players" if two_player else "1 Player"]
	laps_label.text = str(selected_laps)
	players_btn.text = "2 PLAYERS" if two_player else "1 PLAYER"
	var device_line := ""
	var im := _input_manager()
	if im != null:
		device_line = "\nINPUT  " + str(im.get_assignment_summary(two_player))
	if two_player:
		controls_label.text = "P1: WASD drive • SPACE handbrake • SHIFT nitro • R reset\n" \
				+ "P2: ARROWS drive • CTRL handbrake • ENTER nitro • DELETE reset\n" \
				+ "Gamepad: left stick steer • RT/LT throttle/brake • A/B/Y • Start\n" \
				+ "Nitro refills over time • First past the finish wins • ESC pause • Start pause" + device_line
	else:
		controls_label.text = "W/↑ throttle • S/↓ brake/reverse • A/D or ←/→ steer\n" \
				+ "SPACE handbrake • SHIFT nitro • R reset • ESC pause\n" \
				+ "Gamepad: left stick steer • RT/LT throttle/brake • A handbrake • B nitro • Start pause" + device_line
	if p2_color_section != null:
		p2_color_section.visible = two_player
	_sync_settings_ui()


# ---------------------------------------------------------------
# Screens
# ---------------------------------------------------------------
func _show_menu() -> void:
	get_tree().paused = false
	state = State.MENU
	var im := _input_manager()
	if im != null:
		im.set_race_active(false)
		im.stop_all_vibration()
	_configure_field()
	_reset_race()
	menu_root.visible = true
	color_root.visible = false
	if vehicle_root != null:
		vehicle_root.visible = false
	if settings_root != null:
		settings_root.visible = false
	if pause_root != null:
		pause_root.visible = false
	if exit_confirm_root != null:
		exit_confirm_root.visible = false
	result_root.visible = false
	victory_root.visible = false
	hud.visible = false
	hud2.visible = false
	countdown_label.visible = false
	_clear_wrong_way_ui()
	_set_split(false)
	_snap_camera(cam, player_racer["car"])
	if applause_player != null:
		applause_player.stop()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _start_race() -> void:
	get_tree().paused = false
	_configure_field()
	_reset_race()
	race_laps = selected_laps
	state = State.RACING
	var im := _input_manager()
	if im != null:
		im.set_race_active(true)
		im.stop_all_vibration()
	countdown = 3.0
	go_timer = 0.0
	menu_root.visible = false
	color_root.visible = false
	if vehicle_root != null:
		vehicle_root.visible = false
	if settings_root != null:
		settings_root.visible = false
	if pause_root != null:
		pause_root.visible = false
	if exit_confirm_root != null:
		exit_confirm_root.visible = false
	result_root.visible = false
	victory_root.visible = false
	hud.visible = true
	hud2.visible = two_player
	countdown_label.visible = true
	countdown_label.text = "3"
	_clear_wrong_way_ui()
	_layout_wrong_way_labels()
	_set_split(two_player)
	_snap_camera(cam, player_racer["car"])
	if two_player:
		_snap_camera(cam_p1, player_racer["car"])
		_snap_camera(cam_p2, player2_racer["car"])
	if applause_player != null:
		applause_player.stop()
	Input.mouse_mode = Input.MOUSE_MODE_HIDDEN


func _reset_race() -> void:
	race_time = 0.0
	race_started = false
	countdown = 3.0
	go_timer = 0.0
	race_laps = selected_laps
	for r in racers:
		var car = r["car"]
		car.respawn(r["start_xf"])
		car.ai_mode = not r["is_player"]
		car.controls_locked = true
		car.ai_target = track[2]
		car.ai_speed_limit = 60.0
		r["lap"] = 0
		r["lap_start"] = 0.0
		r["last_lap"] = -1.0
		r["best_lap"] = -1.0
		r["half"] = false
		r["finished"] = false
		r["finish_time"] = -1.0
		r["idx"] = _nearest_track_index(car.global_position)
		r["last_idx"] = r["idx"]
		r["stall"] = 0.0
		r["wrong_time"] = 0.0
		r["wrong_active"] = false
	_clear_wrong_way_ui()


func _show_results() -> void:
	var standings := _standings()
	var place := _position_of(player_racer)
	var lines := "You finished P%d of %d  •  %d laps\n\n" % [place, RACER_COUNT, race_laps]
	for i in standings.size():
		var r: Dictionary = standings[i]
		var car_name: String = r["name"]
		var marker := "  <<" if r["is_player"] else ""
		var total := _fmt(r["finish_time"]) if r["finished"] else "—"
		lines += "P%d   %s%s\n      total %s      best %s\n" % [
			i + 1, car_name.lpad(8), marker, total, _fmt(r["best_lap"])]
	result_label.text = lines
	result_root.visible = true
	victory_root.visible = false


func _show_victory(winner: Dictionary) -> void:
	var who: String = winner["name"]
	victory_label.text = "%s won the %d-lap race!\n\nTotal time   %s\nBest lap     %s\n\n%d rivals beaten." % [
		who, race_laps, _fmt(winner["finish_time"]), _fmt(winner["best_lap"]), RACER_COUNT - 1]
	victory_root.visible = true
	result_root.visible = false


# ---------------------------------------------------------------
# Minimap
# ---------------------------------------------------------------
func _draw_minimap() -> void:
	var w: float = minimap.size.x
	var h: float = minimap.size.y
	if w < 20.0:
		return

	minimap.draw_rect(Rect2(Vector2.ZERO, minimap.size), Color(0.01, 0.02, 0.03, 0.6))
	var pad := 16.0
	var span: Vector2 = map_max - map_min
	var s: float = minf((w - pad * 2.0) / maxf(span.x, 1.0), (h - pad * 2.0) / maxf(span.y, 1.0))
	var off := Vector2((w - span.x * s) * 0.5, (h - span.y * s) * 0.5)

	var pts := PackedVector2Array()
	for p in track:
		pts.append(off + Vector2(p.x - map_min.x, p.z - map_min.y) * s)
	pts.append(pts[0])
	minimap.draw_polyline(pts, Color(0.08, 0.09, 0.11), 10.0, true)
	minimap.draw_polyline(pts, Color(0.58, 0.61, 0.66), 2.5, true)

	# Start / finish tick
	var sp0: Vector2 = off + Vector2(track[0].x - map_min.x, track[0].z - map_min.y) * s
	var sp1: Vector2 = off + Vector2(track[1].x - map_min.x, track[1].z - map_min.y) * s
	var sd: Vector2 = (sp1 - sp0).normalized()
	var perp := Vector2(-sd.y, sd.x)
	minimap.draw_line(sp0 - perp * 6.0, sp0 + perp * 6.0, Color.WHITE, 3.0, true)

	# Cars
	for r in racers:
		var car = r["car"]
		var p: Vector2 = off + Vector2(car.global_position.x - map_min.x,
				car.global_position.z - map_min.y) * s
		if r["is_player"]:
			var col: Color = CAR_COLORS[int(r["color_index"])]
			minimap.draw_circle(p, 5.0, col)
			minimap.draw_circle(p, 7.5, Color.WHITE, false, 1.6, true)
			var tag := "P1" if int(r["player_index"]) == 1 else "P2"
			minimap.draw_string(ThemeDB.fallback_font, p + Vector2(8, -8), tag,
					HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color.WHITE)
		else:
			var col2: Color = car.body_tint
			minimap.draw_circle(p, 3.5, col2)


# ---------------------------------------------------------------
# HUD
# ---------------------------------------------------------------
func _fmt(t: float) -> String:
	if t < 0.0:
		return "--:--.--"
	return "%d:%05.2f" % [int(t / 60.0), fmod(t, 60.0)]


func _nitro_bar(v: float) -> String:
	var n := clampi(int(round(v * 10.0)), 0, 10)
	return "#".repeat(n) + "-".repeat(10 - n)


func _update_hud_label(label: Label, r: Dictionary) -> void:
	var cur := 0.0
	if race_started:
		cur = race_time - float(r["lap_start"]) if int(r["lap"]) > 0 else race_time
	var lap_no := clampi(int(r["lap"]), 1, race_laps)
	var car = r["car"]
	var gear_text := "R" if car.forward_speed < -0.5 else str(car.gear)
	label.text = "%s   P%d/%d\n%d km/h   Gear %s   %d rpm\nLap %d/%d    Time %s\nLast %s   Best %s\nNITRO [%s]" % [
		r["name"], _position_of(r), RACER_COUNT,
		int(car.speed_kmh), gear_text, int(car.rpm),
		lap_no, race_laps, _fmt(cur if race_started else -1.0),
		_fmt(r["last_lap"]), _fmt(r["best_lap"]), _nitro_bar(float(car.nitro_amount))]


func _process(delta: float) -> void:
	menu_clock += delta

	if state == State.RACING:
		_update_hud_label(hud, player_racer)
		if two_player:
			_update_hud_label(hud2, player2_racer)
		_update_wrong_way_hud()

		if not race_started:
			countdown_label.visible = true
			countdown_label.text = str(maxi(int(ceil(countdown)), 0))
		elif go_timer > 0.0:
			countdown_label.visible = true
			countdown_label.text = "GO!"
		else:
			countdown_label.visible = false

	minimap.queue_redraw()
	if victory_root.visible:
		victory_title.modulate = Color(1, 1, 1, 0.78 + 0.22 * sin(menu_clock * 5.0))


# ---------------------------------------------------------------
# Physics loop + cameras
# ---------------------------------------------------------------
func _physics_process(delta: float) -> void:
	_update_ai_cars(delta)

	if state == State.RACING:
		if not race_started:
			countdown -= delta
			if countdown <= 0.0:
				race_started = true
				go_timer = 1.2
				for r in racers:
					r["car"].controls_locked = false
		else:
			race_time += delta
			go_timer = maxf(go_timer - delta, 0.0)
			_update_race_progress()
			_handle_resets()
			_update_wrong_way(delta)

	_update_cameras(delta)


func _handle_resets() -> void:
	var im := _input_manager()
	if im != null:
		var p1_prefix := "p1_" if two_player else ""
		if im.is_reset_just_pressed(p1_prefix):
			_respawn_player(player_racer)
		if two_player and im.is_reset_just_pressed("p2_"):
			_respawn_player(player2_racer)
		return
	var reset_action := "p1_reset" if two_player else "reset"
	if Input.is_action_just_pressed(reset_action):
		_respawn_player(player_racer)
	if two_player and Input.is_action_just_pressed("p2_reset"):
		_respawn_player(player2_racer)


func _respawn_player(racer: Dictionary) -> void:
	if racer.is_empty():
		return
	var car = racer["car"]
	car.respawn(racer["start_xf"])
	racer["half"] = false
	if int(racer["lap"]) > 0:
		racer["lap_start"] = race_time
	var im := _input_manager()
	if im != null:
		im.rumble(int(racer.get("player_index", 1)), 0.25, 0.15, 0.12)


func _update_race_progress() -> void:
	for r in racers:
		var car = r["car"]
		r["idx"] = _nearest_track_index(car.global_position)


# ---------------------------------------------------------------
# Wrong-way detection (human cars only; AI logic untouched)
# ---------------------------------------------------------------
func _update_wrong_way(delta: float) -> void:
	if not race_started:
		return
	_update_wrong_way_for(player_racer, delta)
	if two_player:
		_update_wrong_way_for(player2_racer, delta)


func _update_wrong_way_for(racer: Dictionary, delta: float) -> void:
	if racer.is_empty():
		return
	var car = racer["car"]
	var vel: Vector3 = car.linear_velocity
	vel.y = 0.0
	var speed := vel.length()
	var idx: int = _nearest_track_index(car.global_position)
	var off_track: float = car.global_position.distance_to(track[idx])

	var wrong_now := false
	# TRACK_WIDTH is the full road width, so compare against the half-width plus
	# a small run-off allowance. Way off in the grass is never a "wrong way".
	if speed >= WRONG_WAY_MIN_SPEED and off_track <= TRACK_WIDTH * 0.5 * WRONG_WAY_TRACK_WIDTH:
		# Only sustained travel opposite the track direction counts. A sideways
		# slide, a spin or a brief reverse does not build up the timer.
		var dir := _track_dir(idx)
		dir.y = 0.0
		wrong_now = (vel / speed).dot(dir.normalized()) < WRONG_WAY_DOT

	var t := float(racer.get("wrong_time", 0.0))
	t = minf(t + delta, 3.0) if wrong_now else maxf(t - delta * 2.0, 0.0)
	racer["wrong_time"] = t

	var active := bool(racer.get("wrong_active", false))
	if not active and t >= WRONG_WAY_TRIGGER:
		active = true
	elif active and t < WRONG_WAY_TRIGGER * 0.55:
		# Small hysteresis stops the warning flickering on a wobble.
		active = false
	racer["wrong_active"] = active


func _update_wrong_way_hud() -> void:
	if wrong_way_p1 == null:
		return
	var p1_active := not player_racer.is_empty() and bool(player_racer.get("wrong_active", false))
	wrong_way_p1.visible = p1_active
	if p1_active:
		wrong_way_p1.modulate = Color(1, 1, 1, 0.62 + 0.38 * absf(sin(menu_clock * 7.0)))

	var p2_active := two_player and not player2_racer.is_empty() \
			and bool(player2_racer.get("wrong_active", false))
	if wrong_way_p2 != null:
		wrong_way_p2.visible = p2_active
		if p2_active:
			wrong_way_p2.modulate = Color(1, 1, 1, 0.62 + 0.38 * absf(sin(menu_clock * 7.0)))


func _clear_wrong_way_ui() -> void:
	if wrong_way_p1 != null:
		wrong_way_p1.visible = false
		wrong_way_p1.modulate = Color.WHITE
	if wrong_way_p2 != null:
		wrong_way_p2.visible = false
		wrong_way_p2.modulate = Color.WHITE


func _update_cameras(delta: float) -> void:
	if split_root.visible:
		if state == State.RACING and race_started:
			_update_chase_cam(cam_p1, player_racer["car"], delta)
			_update_chase_cam(cam_p2, player2_racer["car"], delta)
		else:
			_update_orbit_cam(cam_p1, player_racer["car"], delta, 0.0)
			_update_orbit_cam(cam_p2, player2_racer["car"], delta, PI)
		return

	if state == State.RACING and race_started:
		_update_chase_cam(cam, player_racer["car"], delta)
	else:
		_update_orbit_cam(cam, player_racer["car"], delta, 0.0)


func _update_chase_cam(camera: Camera3D, car, delta: float) -> void:
	var fwd: Vector3 = -car.global_transform.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var k := clampf(car.speed_kmh / 200.0, 0.0, 1.0)
	var target: Vector3 = car.global_position - fwd * (6.5 + k * 1.5) + Vector3(0, 2.4, 0)
	camera.global_position = camera.global_position.lerp(target, 1.0 - exp(-7.0 * delta))
	camera.look_at(car.global_position + Vector3(0, 1.2, 0) + fwd * 3.0, Vector3.UP)
	camera.fov = lerpf(camera.fov, 68.0 + k * 22.0, 1.0 - exp(-3.0 * delta))


func _update_orbit_cam(camera: Camera3D, car, delta: float, phase: float) -> void:
	var a := menu_clock * 0.28 + phase
	var target: Vector3 = car.global_position + Vector3(cos(a) * 9.0, 3.6, sin(a) * 9.0)
	camera.global_position = camera.global_position.lerp(target, 1.0 - exp(-3.0 * delta))
	camera.look_at(car.global_position + Vector3(0, 1.0, 0), Vector3.UP)
	camera.fov = lerpf(camera.fov, 62.0, 1.0 - exp(-3.0 * delta))


# ---------------------------------------------------------------
# Victory applause (procedurally generated crowd clapping)
# ---------------------------------------------------------------
func _build_applause() -> void:
	var rate := 22050
	var seconds := 4.0
	var frames := int(rate * seconds)
	var mix := PackedFloat32Array()
	mix.resize(frames)
	var rng := RandomNumberGenerator.new()
	rng.seed = 424242

	# Low-passed noise = distant crowd.
	var prev := 0.0
	for i in frames:
		var white := rng.randf_range(-1.0, 1.0)
		prev += (white - prev) * 0.12
		var env := clampf(float(i) / (rate * 0.25), 0.0, 1.0) \
				* clampf(float(frames - i) / (rate * 0.7), 0.0, 1.0)
		mix[i] = prev * 0.22 * env

	# Random claps on top.
	var t := 0.0
	while t < seconds - 0.1:
		t += rng.randf_range(0.02, 0.085)
		var start := int(t * rate)
		var amp := rng.randf_range(0.45, 1.0)
		var burst := int(rate * 0.055)
		for j in burst:
			var at := start + j
			if at >= frames:
				break
			var dt := float(j) / rate
			var e := exp(-dt * 60.0)
			mix[at] += rng.randf_range(-1.0, 1.0) * e * amp * 0.95

	var data := PackedByteArray()
	data.resize(frames * 2)
	for i in frames:
		var s := clampf(mix[i], -1.0, 1.0)
		data.encode_s16(i * 2, int(s * 32767.0))

	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = rate
	stream.stereo = false
	stream.data = data

	applause_player = AudioStreamPlayer.new()
	applause_player.stream = stream
	applause_player.volume_db = -3.0
	applause_player.bus = &"SFX"
	add_child(applause_player)


func _play_applause() -> void:
	if applause_player != null:
		applause_player.play()
