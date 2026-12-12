extends VehicleBody3D
# Rear-wheel-drive sports car with a simple engine, automatic gearbox,
# speed-sensitive steering, drag, downforce and engine sound.

# ---------- Tuning (change these to change the feel) ----------
const WHEEL_R := 0.345
const REST_LENGTH := 0.25
const SAG := 0.045               # how much the springs compress when the car stands still
const MODEL_PATH := "res://car_model.glb"
const MODEL_SHIFT_Z := 2.3       # moves the model so the car origin sits between the axles
const MODEL_Y := 0.0             # model height offset (calibrated so wheels match the body)
const FINAL_DRIVE := 3.4
const IDLE_RPM := 1000.0
const REDLINE := 7000.0
const UPSHIFT_RPM := 6300.0
const DOWNSHIFT_RPM := 2400.0
const MAX_TORQUE := 400.0        # engine torque in Nm
const MAX_BRAKE := 48.0          # brake strength
const REVERSE_FORCE := 2500.0
const MAX_REVERSE_SPEED := 10.0  # m/s

# Steering: full lock at low speed, a small angle at high speed, smooth in between.
const STEER_LOW_ANGLE := 0.42    # rad
const STEER_HIGH_ANGLE := 0.035 # rad
const STEER_HIGH_SPEED := 38.0   # m/s where steering reaches its minimum
const STEER_RATE_LOW := 3.5      # how fast the wheel turns at low speed
const STEER_RATE_HIGH := 2.2     # ... and at high speed
# Reversing direction and returning to centre react faster than building lock,
# so countersteering does not feel delayed.
const STEER_COUNTER_RATE_LOW := 7.0   # reversing direction at low speed
const STEER_COUNTER_RATE_HIGH := 4.5  # ... and at high speed
const STEER_CENTER_RATE_LOW := 6.0    # releasing toward centre at low speed
const STEER_CENTER_RATE_HIGH := 4.0   # ... and at high speed

# Pedal smoothing: keyboard input is digital, so ramp it like a real pedal.
const THROTTLE_RISE := 5.0
const THROTTLE_FALL := 9.0
const BRAKE_RISE := 14.0
const BRAKE_FALL := 12.0

# Tyres and drifting.
const FRONT_GRIP := 1.8
const REAR_GRIP := 1.7
const HANDBRAKE_GRIP := 1.35    # rear grip while the handbrake is held
const DRIFT_RECOVERY := 5.0      # how fast rear grip returns after release
const STABILITY_ASSIST := 2000.0 # mild yaw damping once a drift gets too sideways

# Surfaces (detected from the collider under the car).
const GRASS_GRIP := 0.62
const GRASS_POWER := 0.55
const GRASS_DRAG := 160.0
const SURFACE_CHECK_INTERVAL := 0.1

# ---------- Nitro ----------
const NITRO_FORCE := 9000.0      # extra push in newtons
const NITRO_DRAIN := 0.34        # tank fraction used per second
const NITRO_REGEN := 0.11        # tank fraction refilled per second

var gear_ratios := [3.6, 2.3, 1.7, 1.35, 1.1]

var speed_kmh := 0.0
var forward_speed := 0.0
var rpm := IDLE_RPM
var gear := 1

# ---------- AI / race setup ----------
var ai_mode := false                # when true the car drives itself toward ai_target
var ai_target := Vector3.ZERO
var ai_speed_limit := 60.0          # km/h the AI tries to hold
var controls_locked := false        # countdown / menu
var sound_enabled := true           # only the player car makes engine noise
var body_tint := Color.WHITE        # tints the body paint so cars are distinguishable
var action_prefix := ""             # "" = single player, "p1_" / "p2_" = split screen
var nitro_amount := 1.0
var nitro_boosting := false

var _steer_input := 0.0
var _steer_reversing := false
var _shift_timer := 0.0
var _throttle := 0.0
var _throttle_smooth := 0.0
var _brake_smooth := 0.0
var _rear_grip := REAR_GRIP
var _front_wheels: Array[VehicleWheel3D] = []
var _rear_wheels: Array[VehicleWheel3D] = []
var _surface := "asphalt"
var _surface_timer := 0.0
var _surface_query: PhysicsRayQueryParameters3D
var _nitro_flames: Array[MeshInstance3D] = []
var _playback: AudioStreamGeneratorPlayback
var _phase := 0.0
var _lp := 0.0


func _ready() -> void:
	mass = 1200.0
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0, 0.25, 0.1)
	_build_body()
	_build_wheels()
	_build_nitro_flames()
	if sound_enabled:
		_build_sound()
	# One short downward ray, refreshed a few times per second, finds the surface.
	_surface_query = PhysicsRayQueryParameters3D.create(Vector3.ZERO, Vector3.ZERO,
			0xFFFFFFFF, [get_rid()])
	_surface_query.collide_with_areas = false


func respawn(xf: Transform3D) -> void:
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	global_transform = xf
	gear = 1
	_steer_input = 0.0
	_steer_reversing = false
	_throttle_smooth = 0.0
	_brake_smooth = 0.0
	_rear_grip = REAR_GRIP
	_surface = "asphalt"
	_surface_timer = 0.0
	nitro_amount = 1.0
	nitro_boosting = false
	for f in _nitro_flames:
		f.visible = false


func _act(action: String) -> String:
	return action_prefix + action


func _read_drive_input() -> Dictionary:
	var im := get_node_or_null("/root/InputManager")
	if im != null and im.has_method("get_drive_input"):
		return im.call("get_drive_input", action_prefix)
	# Fallback for standalone use: read the actions directly.
	return {
		"throttle": Input.get_action_strength(_act("accelerate")),
		"brake": Input.get_action_strength(_act("brake")),
		"steer": Input.get_axis(_act("steer_right"), _act("steer_left")),
		"handbrake": Input.is_action_pressed(_act("handbrake")),
		"nitro": Input.is_action_pressed(_act("nitro")),
	}


# ---------------------------------------------------------------
# Physics
# ---------------------------------------------------------------
func _physics_process(delta: float) -> void:
	forward_speed = -global_transform.basis.z.dot(linear_velocity)
	speed_kmh = linear_velocity.length() * 3.6

	# Refresh the surface under the car a few times a second (one cheap ray).
	_surface_timer -= delta
	if _surface_timer <= 0.0:
		_surface_timer = SURFACE_CHECK_INTERVAL
		_sample_surface()

	var throttle := 0.0
	var brake_in := 0.0
	var hand := false
	var target := 0.0
	var drive := {}

	if controls_locked:
		# Menu / countdown: hold the car on the brakes.
		brake_in = 1.0
	elif ai_mode:
		# --- Simple AI driver: aim at ai_target, respect ai_speed_limit
		var local: Vector3 = global_transform.basis.inverse() * (ai_target - global_position)
		var ang := atan2(local.x, -local.z)
		target = -clampf(ang * 1.9, -1.0, 1.0)
		var spd := speed_kmh
		if spd > ai_speed_limit + 2.0:
			brake_in = clampf((spd - ai_speed_limit) / 10.0, 0.0, 1.0)
		elif spd < ai_speed_limit - 3.0:
			throttle = clampf(0.45 + (ai_speed_limit - spd) / 25.0, 0.0, 1.0)
		# Slow down for very sharp corrections so the car does not plough into a wall.
		if absf(ang) > 0.8:
			throttle *= 0.25
			brake_in = maxf(brake_in, 0.5)
	else:
		# InputManager merges the assigned keyboard actions and gamepad axes.
		drive = _read_drive_input()
		throttle = float(drive["throttle"])
		brake_in = float(drive["brake"])
		hand = bool(drive["handbrake"])
		target = float(drive["steer"])
	# Ramp the pedals for keyboard players so throttle/brake do not snap on.
	if ai_mode or controls_locked:
		_throttle_smooth = throttle
		_brake_smooth = brake_in
	else:
		var t_rate := THROTTLE_RISE if throttle > _throttle_smooth else THROTTLE_FALL
		var b_rate := BRAKE_RISE if brake_in > _brake_smooth else BRAKE_FALL
		_throttle_smooth = move_toward(_throttle_smooth, throttle, t_rate * delta)
		_brake_smooth = move_toward(_brake_smooth, brake_in, b_rate * delta)
		throttle = _throttle_smooth
		brake_in = _brake_smooth
	_throttle = throttle

	# --- Steering: full lock at low speed, a small angle at high speed
	var steer_speed := clampf(absf(forward_speed) / STEER_HIGH_SPEED, 0.0, 1.0)
	steer_speed = steer_speed * steer_speed * (3.0 - 2.0 * steer_speed)
	var max_angle := lerpf(STEER_LOW_ANGLE, STEER_HIGH_ANGLE, steer_speed)
	var steer_rate := lerpf(STEER_RATE_LOW, STEER_RATE_HIGH, steer_speed)
	# Player steering reacts faster when reversing or unwinding toward centre.
	# AI keeps the original base rate so its driving is unchanged.
	if not ai_mode:
		if absf(target) < 0.001:
			_steer_reversing = false
			steer_rate = lerpf(STEER_CENTER_RATE_LOW, STEER_CENTER_RATE_HIGH, steer_speed)
		elif absf(_steer_input) > 0.001:
			if signf(target) != signf(_steer_input):
				_steer_reversing = true
			if not _steer_reversing and signf(target) == signf(_steer_input) \
					and absf(target) < absf(_steer_input):
				steer_rate = lerpf(STEER_CENTER_RATE_LOW, STEER_CENTER_RATE_HIGH, steer_speed)
			elif _steer_reversing:
				steer_rate = lerpf(STEER_COUNTER_RATE_LOW, STEER_COUNTER_RATE_HIGH, steer_speed)
				if absf(_steer_input) >= absf(target) - 0.001:
					_steer_reversing = false
	_steer_input = move_toward(_steer_input, target, steer_rate * delta)
	steering = _steer_input * max_angle

	# --- Engine rpm and automatic gearbox
	var ratio: float = gear_ratios[gear - 1]
	var drive_rpm: float = absf(forward_speed) / WHEEL_R * ratio * FINAL_DRIVE * 60.0 / TAU
	var target_rpm := clampf(maxf(drive_rpm, IDLE_RPM + throttle * 1800.0), IDLE_RPM, REDLINE + 200.0)
	rpm = lerpf(rpm, target_rpm, 1.0 - exp(-12.0 * delta))

	_shift_timer = maxf(_shift_timer - delta, 0.0)
	if _shift_timer == 0.0 and forward_speed > -0.5:
		if drive_rpm > UPSHIFT_RPM and gear < gear_ratios.size():
			gear += 1
			_shift_timer = 0.25
		elif drive_rpm < DOWNSHIFT_RPM and gear > 1:
			gear -= 1
			_shift_timer = 0.15

	# --- Throttle, brake, reverse
	var engine := 0.0
	var brk := 0.0
	var power_scale := GRASS_POWER if _surface == "grass" else 1.0
	if throttle > 0.0:
		if forward_speed < -1.0:
			brk = MAX_BRAKE * 0.6
		elif _shift_timer <= 0.0:
			var torque := _engine_torque(maxf(drive_rpm, 2200.0))
			# 2 driven wheels, each gets half of the wheel force
			engine = torque * ratio * FINAL_DRIVE * 0.9 / WHEEL_R / 2.0 * throttle * power_scale
	if brake_in > 0.0:
		if forward_speed > 1.0:
			engine = 0.0
			# Ease the last few km/h so the car does not stop with a jerk.
			var brake_scale := clampf(forward_speed / 6.0, 0.45, 1.0)
			brk = MAX_BRAKE * brake_in * brake_scale
		elif throttle == 0.0 and forward_speed > -MAX_REVERSE_SPEED:
			engine = -REVERSE_FORCE * brake_in * power_scale

	# --- Tyres: surface grip, handbrake drift and smooth recovery
	var grip_scale := GRASS_GRIP if _surface == "grass" else 1.0
	if hand:
		engine = 0.0
		brk = maxf(brk, MAX_BRAKE * 0.3)
		_rear_grip = HANDBRAKE_GRIP
	else:
		_rear_grip = move_toward(_rear_grip, REAR_GRIP * grip_scale,
				DRIFT_RECOVERY * (1.0 + absf(_steer_input)) * delta)
	for w in _front_wheels:
		w.wheel_friction_slip = FRONT_GRIP * grip_scale
	for w in _rear_wheels:
		w.wheel_friction_slip = _rear_grip

	# Once the handbrake is released and the car is very sideways, add a small
	# amount of yaw damping so the slide can be caught instead of spinning out.
	if not hand and absf(forward_speed) > 8.0:
		var local_v: Vector3 = global_transform.basis.inverse() * linear_velocity
		var slip := atan2(absf(local_v.x), maxf(-local_v.z, 0.5))
		if slip > 0.2:
			var assist := clampf((slip - 0.2) * 3.0, 0.0, 1.0)
			apply_torque(-global_transform.basis.y * angular_velocity.y * STABILITY_ASSIST * assist)

	# Godot pushes the car toward local +Z for positive engine_force,
	# but this car's nose points to -Z, so the sign is flipped here.
	engine_force = -engine
	brake = brk

	# --- Nitro boost
	var nitro_pressed := false
	if not ai_mode and not controls_locked:
		nitro_pressed = bool(drive.get("nitro", false))
	nitro_boosting = nitro_pressed and nitro_amount > 0.01 and forward_speed > 1.0
	if nitro_boosting:
		apply_central_force(-global_transform.basis.z * NITRO_FORCE)
		nitro_amount = maxf(nitro_amount - NITRO_DRAIN * delta, 0.0)
	else:
		nitro_amount = minf(nitro_amount + NITRO_REGEN * delta, 1.0)
	for f in _nitro_flames:
		f.visible = nitro_boosting

	# --- Air drag, rolling resistance and downforce
	var v := linear_velocity
	var speed := v.length()
	apply_central_force(-v * speed * 0.42 - v * 15.0)
	if _surface == "grass":
		# Grass scrubs speed and makes the car feel heavy under the wheels.
		apply_central_force(-v * GRASS_DRAG)
	apply_central_force(-global_transform.basis.y * speed * speed * 0.5)


func _sample_surface() -> void:
	if _surface_query == null:
		return
	var from := global_position + Vector3(0.0, 0.1, 0.0)
	_surface_query.from = from
	_surface_query.to = from - Vector3(0.0, 2.2, 0.0)
	_surface_query.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(_surface_query)
	if hit.is_empty():
		return  # airborne: keep the last known surface
	var collider = hit.get("collider")
	if collider != null and collider.has_meta("surface"):
		_surface = str(collider.get_meta("surface"))
	else:
		_surface = "asphalt"


func _engine_torque(r: float) -> float:
	if r >= REDLINE:
		return 0.0
	var x := clampf(r / REDLINE, 0.0, 1.0)
	return MAX_TORQUE * (0.55 + 1.6 * x - 1.5 * x * x) / 0.977


# ---------------------------------------------------------------
# Engine sound (simple generated sound, pitch follows rpm)
# ---------------------------------------------------------------
func _build_sound() -> void:
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = 22050.0
	gen.buffer_length = 0.1
	var player := AudioStreamPlayer.new()
	player.stream = gen
	player.volume_db = -10.0
	player.bus = &"Engine"
	add_child(player)
	player.play()
	_playback = player.get_stream_playback() as AudioStreamGeneratorPlayback


func _process(_delta: float) -> void:
	if _playback == null:
		return
	var freq := rpm / 60.0 * 4.0
	var vol := 0.25 + 0.35 * _throttle
	var frames := _playback.get_frames_available()
	for i in frames:
		_phase = fmod(_phase + freq / 22050.0, 1.0)
		var s := (_phase * 2.0 - 1.0) * 0.6 + sin(_phase * TAU * 2.0) * 0.3
		_lp += (s - _lp) * 0.25
		_playback.push_frame(Vector2(_lp, _lp) * vol)


# ---------------------------------------------------------------
# Building the car from the 3D model
# ---------------------------------------------------------------
var _model: Node3D
var _orig_mats := {}


func _add_collider(size: Vector3, pos: Vector3) -> void:
	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = size
	cs.shape = bs
	cs.position = pos
	add_child(cs)


# Converts a point from the model's own space to this car's space
func _m(p: Vector3) -> Vector3:
	return Vector3(p.x, p.y + MODEL_Y, p.z + MODEL_SHIFT_Z)


func _build_body() -> void:
	var scene := load(MODEL_PATH) as PackedScene
	_model = scene.instantiate() as Node3D
	_model.position = Vector3(0, MODEL_Y, MODEL_SHIFT_Z)
	add_child(_model)
	_apply_tint()

	# Simple box colliders around the body and the cabin
	_add_collider(Vector3(1.8, 0.48, 4.7), _m(Vector3(0, 0.46, -1.94)))
	_add_collider(Vector3(1.4, 0.34, 1.85), _m(Vector3(0, 0.87, -1.475)))


# Multiplies the body paint with body_tint. Glass and other transparent
# materials are left alone so the windows still look like windows.
func set_body_tint(c: Color) -> void:
	body_tint = c
	if _model != null:
		_apply_tint()


func _apply_tint() -> void:
	for mi in _model.find_children("*", "MeshInstance3D", true, false):
		var mesh: Mesh = (mi as MeshInstance3D).mesh
		if mesh == null:
			continue
		var count := mesh.get_surface_count()
		if not _orig_mats.has(mi):
			var originals := []
			for s in count:
				originals.append((mi as MeshInstance3D).get_active_material(s))
			_orig_mats[mi] = originals
		var originals: Array = _orig_mats[mi]
		for s in count:
			if s >= originals.size():
				continue
			var orig = originals[s]
			if body_tint == Color.WHITE:
				(mi as MeshInstance3D).set_surface_override_material(s, null)
			elif orig is StandardMaterial3D:
				var sm := orig as StandardMaterial3D
				if sm.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
					(mi as MeshInstance3D).set_surface_override_material(s, null)
					continue
				var copy := sm.duplicate() as StandardMaterial3D
				copy.albedo_color = sm.albedo_color * body_tint
				(mi as MeshInstance3D).set_surface_override_material(s, copy)


# Two emissive cones behind the car, only shown while nitro is active.
func _build_nitro_flames() -> void:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(1.0, 0.55, 0.15)
	mat.emission_enabled = true
	mat.emission = Color(1.0, 0.45, 0.08)
	mat.emission_energy_multiplier = 7.0
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	for x in [-0.42, 0.42]:
		var flame := MeshInstance3D.new()
		var cm := CylinderMesh.new()
		cm.top_radius = 0.0
		cm.bottom_radius = 0.16
		cm.height = 0.7
		cm.radial_segments = 8
		flame.mesh = cm
		flame.material_override = mat
		flame.position = Vector3(x, 0.5, 2.6)
		flame.rotation_degrees = Vector3(90, 0, 0)
		flame.scale = Vector3(1.0, 1.4, 1.0)
		flame.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		flame.visible = false
		add_child(flame)
		_nitro_flames.append(flame)


func _build_wheels() -> void:
	# The model has four groups called "Empty..." - one per wheel.
	var groups := _model.find_children("Empty*", "Node3D", true, false)
	for g in groups:
		var rel: Transform3D = _model.global_transform.affine_inverse() * (g as Node3D).global_transform
		var front := rel.origin.z < -MODEL_SHIFT_Z
		var w := VehicleWheel3D.new()
		# connection point = wheel centre + rest length (minus the sag at rest)
		w.position = _m(rel.origin) + Vector3(0, REST_LENGTH - SAG, 0)
		w.wheel_radius = WHEEL_R
		w.wheel_rest_length = REST_LENGTH
		w.suspension_travel = 0.22
		w.suspension_stiffness = 55.0
		w.suspension_max_force = 14000.0
		w.damping_compression = 0.6
		w.damping_relaxation = 0.8
		w.wheel_friction_slip = FRONT_GRIP if front else REAR_GRIP
		w.wheel_roll_influence = 0.25
		w.use_as_steering = front
		w.use_as_traction = not front
		add_child(w)
		if not front:
			_rear_wheels.append(w)
		else:
			_front_wheels.append(w)

		# Move the wheel model under the physics wheel so it steers and spins
		g.get_parent().remove_child(g)
		w.add_child(g)
		g.transform = Transform3D(rel.basis, Vector3.ZERO)
