# player_controller.gd
extends CharacterBody3D

# --- Constants ---
const GRAVITY: float = 24.8 # m/s^2 (adjust to feel)
const MAX_FALL_SPEED: float = 75.0

# Movement Parameters (examples, tune these heavily)
const WALK_SPEED: float = 6.0
const RUN_SPEED: float = 12.0
const SLIDE_FRICTION: float = 0.92 # Closer to 1 means less friction
const ACCELERATION: float = 15.0
const DECELERATION: float = 20.0
const AIR_ACCELERATION: float = 8.0
const AIR_DECELERATION: float = 0.3 # Drag factor

const JUMP_VELOCITY: float = 8.0
const LONG_JUMP_FORWARD_VEL: float = 15.0
const LONG_JUMP_VERTICAL_VEL: float = 6.0
const LONG_JUMP_MIN_SPEED_FOR_BONUS: float = 8.0 # Min run speed to get better long jump

const CROUCH_SLIDE_SPEED_THRESHOLD: float = 4.0 # Speed needed to initiate a crouch slide effectively

# Input Constants (Bitmasks) - Mirroring SM64's concept
const INPUT_A_PRESSED: int = 1 << 0
const INPUT_A_DOWN: int = 1 << 1
const INPUT_B_PRESSED: int = 1 << 2
const INPUT_B_DOWN: int = 1 << 3
const INPUT_Z_PRESSED: int = 1 << 4 # Crouch / Ground Pound
const INPUT_Z_DOWN: int = 1 << 5
const INPUT_NONZERO_ANALOG: int = 1 << 6
const INPUT_OFF_FLOOR: int = 1 << 7 # Determined by is_on_floor()
const INPUT_ABOVE_SLIDE: int = 1 << 8 # If on a steep enough slope
const INPUT_FIRST_PERSON: int = 1 << 9 # Example for future use
const INPUT_INTERACT_OBJ_GRABBABLE: int = 1 << 10 # If interaction ray hits grabbable


# --- Enums for State Machine ---
enum ActionGroup { IDLE, STATIONARY, MOVING, AIRBORNE, OBJECT_INTERACTION, AUTOMATIC, CUTSCENE }
enum Action {
	# Idle/Stationary
	IDLE,
	CROUCHING, START_CROUCHING, STOP_CROUCHING,

	# Moving
	WALKING, RUNNING, # Combined for simplicity in MVP
	BRAKING,
	SLIDING_BEGIN, SLIDING, SLIDING_STOP, # Simplified slide/skid
	CROUCH_SLIDE,

	# Airborne
	JUMPING,
	DOUBLE_JUMPING, # Placeholder for future
	LONG_JUMPING,
	FREEFALL,
	GROUND_POUND_START, GROUND_POUND_AIR, GROUND_POUND_LAND, # Placeholders
	LANDING, LANDING_LONG_JUMP, LANDING_SLIDE,

	# Object Interaction
	PUNCHING, # Placeholder
	GRABBING,
	HOLDING_IDLE, HOLDING_WALKING,
	THROWING, # Placeholder

	# Knockback/Damage (Placeholders)
	KNOCKBACK_FORWARD, KNOCKBACK_BACKWARD,

	# Automatic/Cutscene (Placeholders)
	ENTERING_LEVEL_SPIN,
}

# --- Player State Variables ---
var current_action_group: ActionGroup = ActionGroup.STATIONARY
var current_action: Action = Action.IDLE
var previous_action: Action = Action.IDLE
var action_timer: float = 0.0 # Time spent in current action
var action_state: int = 0     # Sub-state within an action (e.g., punch combo stage)

var forward_vel: float = 0.0  # Magnitude of velocity along player's forward direction
var slide_direction: Vector3 = Vector3.ZERO # For sliding behavior

var peak_height: float = 0.0
var double_jump_timer: float = 0.0 # SM64 uses this for timing DJ/TJ eligibility

# Input state (updated each frame)
var input_flags: int = 0
var intended_mag_input: float = 0.0 # Raw stick magnitude
var intended_dir_input: Vector3 = Vector3.FORWARD # World space

# Collision state (updated after move_and_slide)
var just_landed: bool = false
var just_hit_wall: bool = false
var just_hit_ceiling: bool = false
var was_on_floor: bool = false # For detecting leaving ground

var floor_normal: Vector3 = Vector3.UP
var on_slope: bool = false
var slope_angle : float = 0
var wall_normal : Vector3 = Vector3.ZERO

# Object Interaction
var interact_target: Node3D = null
var held_object: Node3D = null
var can_grab_cooldown: float = 0.0 # Prevent instant re-grab

# Component References
@onready var animation_player: AnimationPlayer = $AnimationPlayer
@onready var held_object_position_node: Node3D = $HeldObjectPosition
@onready var interaction_ray: RayCast3D = $InteractionRay
# @onready var ground_ray: RayCast3D = $GroundRay # For more detailed ground checks if needed
@onready var mesh_node: Node3D = $VisualComponent

@onready var step_sfx: AudioStreamPlayer3D = $Sound/StepSound
@onready var jump_sfx: AudioStreamPlayer3D = $Sound/JumpSound
@onready var land_sfx: AudioStreamPlayer3D = $Sound/LandSound
@onready var grab_sfx: AudioStreamPlayer3D = $Sound/GrabSound
#@onready var throw_sfx: AudioStreamPlayer = $Sound/ThrowSound


# --- Initialization ---
func _ready():
	# Start in IDLE state
	_set_player_action(Action.IDLE)
	# Connect signals for interaction if using Area3D for player interaction
	# interaction_area.body_entered.connect(_on_interaction_area_body_entered)
	# interaction_area.body_exited.connect(_on_interaction_area_body_exited)

# --- Main Physics Loop (like execute_player_action) ---
func _physics_process(delta: float):
	var action_changed_this_frame: bool = true # Assume it might change to start the loop
	var iteration_count: int = 0 # Prevent infinite loops if actions rapidly switch

	# 1. Reset per-frame states (less critical for MVP visuals, but good practice)
	# _reset_player_bodystate() # Placeholder for visual resets

	# 2. Update Inputs (controller and geometry)
	_update_player_inputs(delta)

	# 3. Handle Special Floors (e.g., death planes, warps - MVP skips)
	# _handle_special_floors()

	# 4. Process Interactions with other objects (MVP: basic grab check)
	_process_interactions(delta)

	# 5. Main Action Execution Loop (can iterate if actions change mid-frame)
	#    In Godot, direct re-entry into _physics_process isn't typical for this.
	#    Instead, an action change sets a flag, and the next physics frame processes the new action.
	#    To emulate SM64's immediate action change logic, we can use a loop here,
	#    but be VERY careful about infinite loops.
	#    For MVP, we'll simplify: an action is chosen, and its logic runs once per _physics_process.
	#    If _set_player_action is called, the next _physics_process will use the new action.
	#    The SM64 `while(inLoop)` is more about resolving a chain of state changes
	#    WITHOUT consuming more game frames.
	#
	#    For a closer architectural match for the `while(inLoop)`:
	var previous_action_for_loop_check = current_action
	while (action_changed_this_frame && iteration_count < 5): # Max 5 chained actions per frame
		action_changed_this_frame = false # Reset for this iteration
		iteration_count += 1

		# Determine action group based on current_action (could be a helper function)
		# This is simplified; SM64 masks actions. We'll manage groups in _set_player_action.
		current_action_group = _get_action_group(current_action)

		var new_action_chosen: bool = false
		match current_action_group:
			ActionGroup.STATIONARY:
				new_action_chosen = _execute_stationary_action(delta)
			ActionGroup.MOVING:
				new_action_chosen = _execute_moving_action(delta)
			ActionGroup.AIRBORNE:
				new_action_chosen = _execute_airborne_action(delta)
			ActionGroup.OBJECT_INTERACTION:
				new_action_chosen = _execute_object_interaction_action(delta)
			_:
				# print_debug("Unhandled action group: ", ActionGroup.keys()[current_action_group])
				_set_player_action(Action.IDLE) # Fallback
				new_action_chosen = true


		if new_action_chosen : # If _set_player_action was called inside execute functions
			if current_action != previous_action_for_loop_check:
				action_changed_this_frame = true # Trigger another loop iteration for the new action
				previous_action_for_loop_check = current_action
			else: # Action was "set" to the same action, break loop
				action_changed_this_frame = false

		else: # No new action chosen by the execute function itself
			action_changed_this_frame = false


	# 6. Apply Movement (move_and_slide)
	_apply_final_movement(delta)

	# 7. Post-Action Logic (update visuals, status)
	_update_visuals_and_status(delta)

	# Update timers
	action_timer += delta
	if can_grab_cooldown > 0.0:
		can_grab_cooldown -= delta


# --- Sub-Functions (Responsibilities mirror SM64 structure) ---

# 1. Reset Player Body State (Visuals - Placeholder for MVP)
# func _reset_player_bodystate():
	# Example: reset visual cues like blinking, hand pose
	# Not strictly necessary for MVP movement physics

# 2. Update Player Inputs (Controller and Geometry)
func _update_player_inputs(delta: float):
	input_flags = 0 # Reset flags each frame

	# --- Gather Controller Inputs ---
	if Input.is_action_just_pressed("jump"): input_flags |= INPUT_A_PRESSED
	if Input.is_action_pressed("jump"): input_flags |= INPUT_A_DOWN
	if Input.is_action_just_pressed("attack"): input_flags |= INPUT_B_PRESSED # B for grab/punch
	if Input.is_action_pressed("attack"): input_flags |= INPUT_B_DOWN
	if Input.is_action_just_pressed("crouch"): input_flags |= INPUT_Z_PRESSED # Z for crouch/GP
	if Input.is_action_pressed("crouch"): input_flags |= INPUT_Z_DOWN

	var input_axis = Input.get_vector("move_left", "move_right", "move_forward", "move_backward")
	intended_dir_input = (transform.basis * Vector3(input_axis.x, 0, input_axis.y)).normalized()
	intended_mag_input = input_axis.length()

	if intended_mag_input > 0.01:
		input_flags |= INPUT_NONZERO_ANALOG
	else: # Ensure intended_dir_input is player's forward if no stick input for calcs
		intended_dir_input = -transform.basis.z


	# --- Gather Geometry/Environmental Inputs ---
	was_on_floor = is_on_floor() # Store before move_and_slide for this frame's logic

	if not is_on_floor():
		input_flags |= INPUT_OFF_FLOOR

	# Check for grabbable objects via RayCast
	interact_target = null
	if interaction_ray.is_colliding():
		var collider = interaction_ray.get_collider()
		if collider and collider.has_method("is_grabbable"): # Grabbable objects should have this method
			if collider.is_grabbable():
				interact_target = collider
				input_flags |= INPUT_INTERACT_OBJ_GRABBABLE

	# Check for steep slopes (basic example)
	if is_on_floor():
		floor_normal = get_floor_normal()
		var floor_angle_rad = acos(floor_normal.dot(Vector3.UP))
		# Define what a "slidable" angle is (e.g., > 45 degrees)
		if floor_angle_rad > deg_to_rad(45.0): # Adjust angle as needed
			input_flags |= INPUT_ABOVE_SLIDE
			on_slope = true
			slope_angle = floor_angle_rad
		else:
			on_slope = false
			slope_angle = 0.0
	else:
		on_slope = false
		slope_angle = 0.0
		floor_normal = Vector3.UP # Default when in air


# 3. Handle Special Floors (MVP Skip)
# func _handle_special_floors(): pass

# 4. Process Interactions (MVP: Basic grab check)
func _process_interactions(delta: float):
	if (input_flags & INPUT_B_PRESSED) and (input_flags & INPUT_INTERACT_OBJ_GRABBABLE):
		if interact_target and not held_object and can_grab_cooldown <= 0.0:
			_set_player_action(Action.GRABBING, 0, interact_target)
			# Prevent _execute_object_interaction_action from re-triggering grab immediately
			input_flags &= ~INPUT_B_PRESSED
			input_flags &= ~INPUT_INTERACT_OBJ_GRABBABLE


# 5. Main Action Execution - Group Dispatchers
func _get_action_group(action: Action) -> ActionGroup:
	match action:
		Action.IDLE, Action.CROUCHING, Action.START_CROUCHING, Action.STOP_CROUCHING,\
		Action.LANDING, Action.LANDING_LONG_JUMP, Action.LANDING_SLIDE,\
		Action.GROUND_POUND_LAND:
			return ActionGroup.STATIONARY
		Action.WALKING, Action.RUNNING, Action.BRAKING, Action.SLIDING_BEGIN,\
		Action.SLIDING, Action.SLIDING_STOP, Action.CROUCH_SLIDE:
			return ActionGroup.MOVING
		Action.JUMPING, Action.DOUBLE_JUMPING, Action.LONG_JUMPING, Action.FREEFALL,\
		Action.GROUND_POUND_START, Action.GROUND_POUND_AIR:
			return ActionGroup.AIRBORNE
		Action.PUNCHING, Action.GRABBING, Action.HOLDING_IDLE, Action.HOLDING_WALKING, Action.THROWING:
			return ActionGroup.OBJECT_INTERACTION
		_:
			return ActionGroup.STATIONARY # Default
			
func _execute_stationary_action(delta: float) -> bool:
	# Common cancels for stationary states
	if _check_common_stationary_cancels(): return true # Action changed

	# Quicksand update (MVP skip)
	# if _update_quicksand(delta * 0.5): return true

	match current_action:
		Action.IDLE: return _act_idle(delta)
		Action.CROUCHING: return _act_crouching(delta)
		Action.START_CROUCHING: return _act_start_crouching(delta)
		Action.STOP_CROUCHING: return _act_stop_crouching(delta)
		Action.LANDING: return _act_landing(delta)
		Action.LANDING_LONG_JUMP: return _act_landing_long_jump(delta)
		Action.LANDING_SLIDE: return _act_landing_slide(delta)
		# Add other stationary actions here
		_:
			print_debug("Unhandled stationary action: ", Action.keys()[current_action])
			return _set_player_action(Action.IDLE)
	return false # No action change within this function

func _execute_moving_action(delta: float) -> bool:
	if _check_common_moving_cancels(): return true

	match current_action:
		Action.WALKING: return _act_walking_running(delta) # Combined for MVP
		Action.RUNNING: return _act_walking_running(delta) # Combined for MVP
		Action.SLIDING_BEGIN: return _act_sliding_begin(delta)
		Action.SLIDING: return _act_sliding(delta)
		Action.SLIDING_STOP: return _act_sliding_stop(delta)
		Action.CROUCH_SLIDE: return _act_crouch_slide(delta)
		# Add other moving actions here
		_:
			print_debug("Unhandled moving action: ", Action.keys()[current_action])
			return _set_player_action(Action.IDLE)
	return false

func _execute_airborne_action(delta: float) -> bool:
	if _check_common_airborne_cancels(delta): return true # Pass delta if needed

	# play_far_fall_sound() # Placeholder for SM64 feature

	match current_action:
		Action.JUMPING: return _act_jumping(delta)
		Action.LONG_JUMPING: return _act_long_jumping(delta)
		Action.FREEFALL: return _act_freefall(delta)
		# Add other airborne actions here
		_:
			print_debug("Unhandled airborne action: ", Action.keys()[current_action])
			return _set_player_action(Action.FREEFALL)
	return false

func _execute_object_interaction_action(delta: float) -> bool:
	if _check_common_object_interaction_cancels(): return true

	match current_action:
		Action.GRABBING: return _act_grabbing(delta)
		Action.HOLDING_IDLE: return _act_holding_idle(delta)
		Action.HOLDING_WALKING: return _act_holding_walking(delta) # Placeholder
		# Add other object interaction actions
		_:
			print_debug("Unhandled object interaction action: ", Action.keys()[current_action])
			return _set_player_action(Action.IDLE) # Fallback
	return false


# --- Common Cancel Checkers (Called by _execute_<GROUP>_action) ---
func _check_common_stationary_cancels() -> bool:
	# Water plunge (MVP Skip)
	# if position.y < water_level - 100: return _set_water_plunge_action()

	# Squished (MVP Skip)
	# if input_flags & INPUT_SQUISHED: return _drop_and_set_player_action(Action.SQUISHED)

	# Health check (MVP Skip)
	# if health < 0x100: return _drop_and_set_player_action(Action.STANDING_DEATH)

	# Basic transitions from stationary
	if (input_flags & INPUT_OFF_FLOOR) and not is_on_floor(): # Ensure genuinely off floor
		return _set_player_action(Action.FREEFALL)
	if (input_flags & INPUT_A_PRESSED):
		return _set_player_action(Action.JUMPING) # Simplified, SM64 has set_jumping_action
	if (input_flags & INPUT_NONZERO_ANALOG):
		return _set_player_action(Action.WALKING)
	if (input_flags & INPUT_B_PRESSED) and not held_object: # Punch if not holding
		return _set_player_action(Action.PUNCHING) # Placeholder
	if (input_flags & INPUT_Z_PRESSED) and not held_object: # Crouch if not holding
		return _set_player_action(Action.START_CROUCHING)
	if (input_flags & INPUT_ABOVE_SLIDE) and on_slope:
		return _set_player_action(Action.SLIDING_BEGIN)

	return false # No common cancel triggered

func _check_common_moving_cancels() -> bool:
	# Similar to stationary, but might have different priorities or additional checks
	if (input_flags & INPUT_OFF_FLOOR) and not is_on_floor():
		return _set_player_action(Action.FREEFALL)

	# If no analog input and not sliding, start braking/stopping
	if not (input_flags & INPUT_NONZERO_ANALOG) and \
	   current_action != Action.SLIDING and \
	   current_action != Action.CROUCH_SLIDE:
		return _set_player_action(Action.BRAKING) # Placeholder for braking/decelerating

	return false

func _check_common_airborne_cancels(delta: float) -> bool:
	# Water plunge (MVP Skip)
	# Vertical wind (MVP Skip)
	# Squished (MVP Skip)

	# Apply gravity (Simplified from SM64's apply_gravity)
	if not is_on_floor():
		velocity.y -= GRAVITY * delta
		velocity.y = max(velocity.y, -MAX_FALL_SPEED)

	return false

func _check_common_object_interaction_cancels() -> bool:
	# Similar to stationary/moving, but consider held object status
	if held_object == null and current_action != Action.GRABBING and current_action != Action.PUNCHING:
		# If somehow in an object action without an object (and not in the process of grabbing/punching)
		return _set_player_action(Action.IDLE)

	if (input_flags & INPUT_OFF_FLOOR) and not is_on_floor() and held_object:
		return _set_player_action(Action.HOLDING_IDLE) # Simplified, would be HOLD_FREEFALL

	# Add more common cancels for object interaction states
	return false


# --- Specific Action (_act_...) Functions ---

# STATIONARY GROUP
func _act_idle(delta: float) -> bool:
	# Animation placeholder
	# animation_player.play("Idle")

	# Decelerate to a stop
	forward_vel = move_toward(forward_vel, 0.0, DECELERATION * delta)
	velocity.x = -transform.basis.z.x * forward_vel
	velocity.z = -transform.basis.z.z * forward_vel
	
	# Handle minor slope influence or environmental forces if any
	_perform_stationary_ground_step(delta)


	# Transition checks (most are in _check_common_stationary_cancels)
	if (input_flags & INPUT_Z_PRESSED):
		return _set_player_action(Action.START_CROUCHING)

	return false # Stay in IDLE unless a common cancel happens

func _act_start_crouching(delta: float) -> bool:
	# animation_player.play("StartCrouch") # Placeholder
	# if animation_player.is_playing() and animation_player.current_animation == "StartCrouch" and \
	#    animation_player.current_animation_position >= animation_player.current_animation_length * 0.9:
	#    return _set_player_action(Action.CROUCHING)
	# For MVP, transition immediately or after a short timer
	if action_timer > 0.1:
		return _set_player_action(Action.CROUCHING)
	
	_perform_stationary_ground_step(delta)
	return false

func _act_crouching(delta: float) -> bool:
	# animation_player.play("CrouchIdle") # Placeholder
	_perform_stationary_ground_step(delta)

	if not (input_flags & INPUT_Z_DOWN):
		return _set_player_action(Action.STOP_CROUCHING)
	if (input_flags & INPUT_NONZERO_ANALOG) and intended_mag_input > 0.1:
		return _set_player_action(Action.CROUCH_SLIDE) # Simplified, SM64 has START_CRAWLING
	if (input_flags & INPUT_A_PRESSED):
		# Implement backflip or crouch jump here later
		return _set_player_action(Action.JUMPING, 1) # action_arg 1 for backflip visual/logic
	if (input_flags & INPUT_B_PRESSED):
		# Implement crouch attack (e.g., sweep kick)
		pass

	return false

func _act_stop_crouching(delta: float) -> bool:
	# animation_player.play("StopCrouch") # Placeholder
	# if animation_player.is_playing() and animation_player.current_animation == "StopCrouch" and \
	#    animation_player.current_animation_position >= animation_player.current_animation_length * 0.9:
	#    return _set_player_action(Action.IDLE)
	if action_timer > 0.1:
		return _set_player_action(Action.IDLE)
	
	_perform_stationary_ground_step(delta)
	return false

func _act_landing(delta: float) -> bool:
	# animation_player.play("Land") # Placeholder
	# land_sfx.play()

	# SM64 has landing actions that last a few frames and allow chaining (DJ, TJ)
	# For MVP, a simple landing state that quickly transitions
	if action_timer > 0.2: # Short landing recovery
		if (input_flags & INPUT_Z_DOWN) and forward_vel > CROUCH_SLIDE_SPEED_THRESHOLD : # Check if Z is held on landing
			return _set_player_action(Action.CROUCH_SLIDE)
		return _set_player_action(Action.IDLE)

	# Apply landing friction/slope influence
	_perform_ground_step_physics(delta, SLIDE_FRICTION * 0.5) # More friction on landing
	return false

func _act_landing_long_jump(delta: float) -> bool:
	# animation_player.play("LandLongJump") # Placeholder
	# land_sfx.play()
	if action_timer > 0.3: # Slightly longer recovery for long jump
		if (input_flags & INPUT_Z_DOWN): # Can go into crouch slide
			return _set_player_action(Action.CROUCH_SLIDE)
		return _set_player_action(Action.IDLE) # Or crouch if Z held but no speed

	_perform_ground_step_physics(delta, SLIDE_FRICTION * 0.3) # Even more friction
	return false

func _act_landing_slide(delta: float) -> bool:
	#animation_player.play("LandSlide")
	if action_timer > 0.1: # Quick transition to sliding
		return _set_player_action(Action.SLIDING_BEGIN)
	_perform_ground_step_physics(delta, SLIDE_FRICTION * 0.8)
	return false

# MOVING GROUP
func _act_walking_running(delta: float) -> bool: # Combined for MVP
	# Determine target speed (walk or run)
	# For MVP, just use RUN_SPEED if significant input, or scale with intended_mag_input
	var target_speed = RUN_SPEED * intended_mag_input
	if target_speed < WALK_SPEED * 0.5: target_speed = 0 # Prevent crawling speed from stick

	# Accelerate/Decelerate
	if intended_mag_input > 0.1:
		forward_vel = move_toward(forward_vel, target_speed, ACCELERATION * delta)
		# Turn player mesh smoothly (optional, or snap)
		if intended_dir_input.length_squared() > 0.01:
			var target_angle = Vector3.FORWARD.signed_angle_to(intended_dir_input, Vector3.UP)
			#mesh_node.rotation.y = lerp_angle(mesh_node.rotation.y, target_angle, 0.2)
			look_at(global_position + intended_dir_input, Vector3.UP)

	else: # This case should be handled by common cancels to BRAKING or IDLE
		forward_vel = move_toward(forward_vel, 0.0, DECELERATION * delta)
		if abs(forward_vel) < 0.1:
			return _set_player_action(Action.IDLE)


	# Animation placeholder (switch based on speed)
	# if forward_vel > WALK_SPEED * 1.5: animation_player.play("Run")
	# else: animation_player.play("Walk")

	# Step sounds (placeholder)
	# if is_on_floor() and action_timer > 0.3 / (forward_vel / WALK_SPEED + 0.1):
	# 	step_sfx.play()
	# 	action_timer = 0.0 # Reset step sound timer

	# Apply physics for ground movement
	_perform_ground_step_physics(delta)

	# Transition checks
	if (input_flags & INPUT_A_PRESSED):
		return _set_player_action(Action.JUMPING)
	if (input_flags & INPUT_Z_PRESSED):
		# Check for long jump condition: running fast + Z + A
		# SM64 checks: Z down, then A pressed. Here, Z_PRESSED + A_PRESSED within a short window.
		# For MVP: if Z pressed while running, and A is also pressed (or recently)
		# For now, just crouch slide if fast enough
		if forward_vel > CROUCH_SLIDE_SPEED_THRESHOLD :
			return _set_player_action(Action.CROUCH_SLIDE)
		else:
			return _set_player_action(Action.START_CROUCHING)

	if (input_flags & INPUT_B_PRESSED) and not held_object:
		return _set_player_action(Action.PUNCHING) # Placeholder for attack combo
		
	if (input_flags & INPUT_ABOVE_SLIDE) and on_slope:
		return _set_player_action(Action.SLIDING_BEGIN)


	return false # Stay in WALKING/RUNNING

func _act_sliding_begin(delta: float) -> bool:
	# Initial setup for slide
	# animation_player.play("SlideBegin")
	slide_direction = -transform.basis.z # Start sliding in current facing direction
	if on_slope: # If on a slope, align slide with slope
		var right = floor_normal.cross(Vector3.DOWN)
		slide_direction = right.cross(floor_normal).normalized()

	# SM64: if facing downhill, butt slide, else stomach slide. MVP: generic slide.
	return _set_player_action(Action.SLIDING)

func _act_sliding(delta: float) -> bool:
	# animation_player.play("Sliding") # Placeholder
	
	# Apply slope gravity to forward_vel
	if on_slope:
		var slope_influence = floor_normal.dot(-transform.basis.z) # How much slope is in fwd dir
		forward_vel += GRAVITY * slope_angle * 0.2 * delta # Simplified slope acceleration
	
	# Apply friction
	forward_vel *= pow(SLIDE_FRICTION, delta * 60.0) # Make friction frame-rate independent

	# Update velocity vector based on slide_direction and forward_vel
	velocity = slide_direction * forward_vel
	velocity.y = 0 # Keep it on the ground for now, _perform_ground_step will handle y

	_perform_ground_step_physics(delta, 1.0, true) # No input steering during slide for MVP

	# Stop sliding if speed is low and not on a steep slope
	if abs(forward_vel) < 1.0 and not ((input_flags & INPUT_ABOVE_SLIDE) and on_slope):
		return _set_player_action(Action.SLIDING_STOP)
	
	if (input_flags & INPUT_A_PRESSED): # Jump out of slide
		return _set_player_action(Action.JUMPING)

	return false

func _act_sliding_stop(delta: float) -> bool:
	# animation_player.play("SlideStop")
	if action_timer > 0.3: # Animation duration
		return _set_player_action(Action.IDLE)
	
	forward_vel = move_toward(forward_vel, 0.0, DECELERATION * 2 * delta) # Faster stop
	velocity = slide_direction * forward_vel
	_perform_ground_step_physics(delta, 1.0, true)
	return false
	
func _act_crouch_slide(delta: float) -> bool:
	# animation_player.play("CrouchSlide") # Placeholder
	
	# Maintain some speed, apply friction. Can be steered slightly.
	var target_speed = forward_vel * pow(SLIDE_FRICTION * 0.98, delta * 60.0) # More friction
	forward_vel = move_toward(forward_vel, target_speed, ACCELERATION * 0.5 * delta)

	if (input_flags & INPUT_NONZERO_ANALOG):
		# Allow some steering during crouch slide
		var target_angle = Vector3.FORWARD.signed_angle_to(intended_dir_input, Vector3.UP)
		look_at(global_position + intended_dir_input, Vector3.UP) # Steer

	# Apply physics for ground movement
	_perform_ground_step_physics(delta)

	if abs(forward_vel) < 1.0 or not (input_flags & INPUT_Z_DOWN) :
		return _set_player_action(Action.STOP_CROUCHING)
	
	if (input_flags & INPUT_A_PRESSED): # Long jump if conditions met
		if forward_vel > LONG_JUMP_MIN_SPEED_FOR_BONUS * 0.5 : # Lower threshold for long jump from crouch slide
			return _set_player_action(Action.LONG_JUMPING)
		# else regular jump or backflip if stationary crouch

	if (input_flags & INPUT_B_PRESSED):
		# slide kick
		pass
	
	return false


# AIRBORNE GROUP
func _act_jumping(delta: float) -> bool:
	# animation_player.play("Jump") # Placeholder

	if action_timer == 0.0: # First frame of jump
		#jump_sfx.play()
		velocity.y = JUMP_VELOCITY
		# SM64: forward_vel *= 0.8
		# For MVP, keep some forward momentum based on previous speed
		forward_vel *= 0.8
		velocity.x = -transform.basis.z.x * forward_vel
		velocity.z = -transform.basis.z.z * forward_vel
		peak_height = global_position.y
		just_landed = false # Ensure we are considered airborne

	# Air control (simplified)
	if (input_flags & INPUT_NONZERO_ANALOG):
		var horizontal_vel = Vector3(velocity.x, 0, velocity.z)
		var target_horizontal_vel = intended_dir_input * (abs(forward_vel) + AIR_ACCELERATION * delta)
		horizontal_vel = horizontal_vel.lerp(target_horizontal_vel, AIR_ACCELERATION * 0.1 * delta)
		velocity.x = horizontal_vel.x
		velocity.z = horizontal_vel.z
		if intended_dir_input.length_squared() > 0: # Allow air turning
			look_at(global_position + intended_dir_input, Vector3.UP)


	# In SM64, common_air_action_step handles landing, bonking, ledge grab.
	# Here, _apply_final_movement calls move_and_slide. We check results after.
	if just_landed: # This flag would be set by _apply_final_movement
		return _set_player_action(Action.LANDING)
	if just_hit_wall:
		# Handle wall bonk or wall kick potential
		# For MVP, just simple bonk (reduce fwd_vel)
		forward_vel *= -0.5
		velocity.x = -transform.basis.z.x * forward_vel
		velocity.z = -transform.basis.z.z * forward_vel
		# Could set a short "bonk" state
		
	if velocity.y < 0 and action_timer > 0.1: # After reaching peak, allow freefall transition visual
		# Could transition to a "falling" animation within jump state or to FREEFALL action
		# animation_player.play("Fall")
		pass


	return false # Stay JUMPING

func _act_long_jumping(delta: float) -> bool:
	# animation_player.play("LongJump") # Placeholder

	if action_timer == 0.0:
		#jump_sfx.play() # Could be a different sound
		velocity.y = LONG_JUMP_VERTICAL_VEL
		# SM64 logic for long jump speed based on current forward_vel
		if forward_vel > LONG_JUMP_MIN_SPEED_FOR_BONUS:
			forward_vel = LONG_JUMP_FORWARD_VEL * 1.2 # Bonus speed
		else:
			forward_vel = LONG_JUMP_FORWARD_VEL
		
		velocity.x = -transform.basis.z.x * forward_vel
		velocity.z = -transform.basis.z.z * forward_vel
		peak_height = global_position.y
		just_landed = false

	# Reduced air control during long jump
	if (input_flags & INPUT_NONZERO_ANALOG):
		var horizontal_vel = Vector3(velocity.x, 0, velocity.z)
		var target_horizontal_vel = intended_dir_input * abs(forward_vel) # Maintain fwd speed mostly
		horizontal_vel = horizontal_vel.lerp(target_horizontal_vel, AIR_ACCELERATION * 0.02 * delta) # Less steer
		velocity.x = horizontal_vel.x
		velocity.z = horizontal_vel.z
		# Less air turning
		if intended_dir_input.length_squared() > 0:
			var target_basis = Basis.looking_at(intended_dir_input, Vector3.UP)
			transform.basis = transform.basis.slerp(target_basis, 0.05)


	if just_landed:
		return _set_player_action(Action.LANDING_LONG_JUMP) # Specific landing for long jump
	if just_hit_wall:
		forward_vel *= -0.5
		velocity.x = -transform.basis.z.x * forward_vel
		velocity.z = -transform.basis.z.z * forward_vel
		# Could also transition to a bonk state or freefall
		return _set_player_action(Action.FREEFALL)


	return false

func _act_freefall(delta: float) -> bool:
	# animation_player.play("Fall") # Placeholder

	# Air control (same as jump for MVP)
	if (input_flags & INPUT_NONZERO_ANALOG):
		var horizontal_vel = Vector3(velocity.x, 0, velocity.z)
		var target_horizontal_vel = intended_dir_input * (abs(forward_vel) + AIR_ACCELERATION * delta)
		horizontal_vel = horizontal_vel.lerp(target_horizontal_vel, AIR_ACCELERATION * 0.1 * delta)
		velocity.x = horizontal_vel.x
		velocity.z = horizontal_vel.z
		if intended_dir_input.length_squared() > 0:
			look_at(global_position + intended_dir_input, Vector3.UP)

	# Check for landing/bonking
	if just_landed:
		# SM64: check_fall_damage_or_get_stuck
		# MVP: simple landing
		if (input_flags & INPUT_ABOVE_SLIDE) and on_slope :
			return _set_player_action(Action.LANDING_SLIDE)
		return _set_player_action(Action.LANDING)
	if just_hit_wall:
		forward_vel *= -0.5
		velocity.x = -transform.basis.z.x * forward_vel
		velocity.z = -transform.basis.z.z * forward_vel


	return false

# OBJECT INTERACTION GROUP
func _act_grabbing(delta: float) -> bool:
	# animation_player.play("GrabAttempt") # Placeholder
	# grab_sfx.play()

	# SM64: animation plays, then object is grabbed.
	# For MVP, grab happens then short animation/timer.
	if action_timer == 0.0 and interact_target:
		_grab_object(interact_target)

	if action_timer > 0.3: # Grab animation duration
		if held_object:
			return _set_player_action(Action.HOLDING_IDLE)
		else: # Grab failed or object disappeared
			return _set_player_action(Action.IDLE)

	_perform_stationary_ground_step(delta) # Player is stationary during grab anim
	return false

func _act_holding_idle(delta: float) -> bool:
	# animation_player.play("HoldIdle") # Placeholder
	_perform_stationary_ground_step(delta)
	
	if not held_object: return _set_player_action(Action.IDLE) # Should not happen

	if (input_flags & INPUT_NONZERO_ANALOG):
		return _set_player_action(Action.HOLDING_WALKING)
	if (input_flags & INPUT_B_PRESSED): # Throw
		# _throw_object()
		# return _set_player_action(Action.THROWING) # Placeholder
		_drop_object() # MVP: just drop
		return _set_player_action(Action.IDLE)

	if (input_flags & INPUT_A_PRESSED): # Hold Jump
		# return _set_player_action(Action.HOLD_JUMP) # Placeholder
		pass
	
	return false

func _act_holding_walking(delta: float) -> bool: # Placeholder, largely like walking but with "HoldWalk" anim
	# animation_player.play("HoldWalk")
	if not held_object: return _set_player_action(Action.WALKING)
	
	# Similar to _act_walking_running but probably slower speed
	var target_speed = WALK_SPEED * 0.7 * intended_mag_input # Slower when holding
	if intended_mag_input > 0.1:
		forward_vel = move_toward(forward_vel, target_speed, ACCELERATION * 0.7 * delta)
		if intended_dir_input.length_squared() > 0.01:
			look_at(global_position + intended_dir_input, Vector3.UP)
	else:
		return _set_player_action(Action.HOLDING_IDLE)

	_perform_ground_step_physics(delta)
	
	if (input_flags & INPUT_B_PRESSED): # Throw
		_drop_object() # MVP: just drop
		return _set_player_action(Action.WALKING) # Transition to normal walking after drop

	return false


# --- Physics Step Emulation (Simplified for Godot) ---
# These functions set up velocity based on action logic and input.
# `_apply_final_movement` then calls `move_and_slide`.

func _perform_stationary_ground_step(delta: float):
	# For stationary actions, velocity is primarily for dealing with slopes or external forces.
	# MVP: very simple, just ensure player stays on ground.
	# More advanced: check for moving sand, wind from SM64.
	velocity.x = move_toward(velocity.x, 0.0, DECELERATION * delta)
	velocity.z = move_toward(velocity.z, 0.0, DECELERATION * delta)
	# Apply a bit of downward force to stick to slopes if not using snap options
	if is_on_floor():
		velocity.y = -0.1 # Small downward force to help stick to ground
	else:
		velocity.y -= GRAVITY * delta # Fall if somehow airborne


func _perform_ground_step_physics(delta: float, friction_multiplier: float = 1.0, fixed_direction: bool = false):
	# Takes current forward_vel and player's facing direction to set velocity.x/z
	# Applies friction, slope effects.
	# `friction_multiplier` can be used for different surfaces or actions (e.g. landing)
	# `fixed_direction` is true if player should not steer (e.g. during a fixed slide)

	var base_friction = SLIDE_FRICTION * friction_multiplier

	if is_on_floor():
		velocity.y = -0.1 # Stick to ground

		# Apply friction unless being actively pushed by input
		if abs(intended_mag_input) < 0.1 and not fixed_direction :
			forward_vel *= pow(base_friction, delta * 60.0)
			if abs(forward_vel) < 0.1: forward_vel = 0.0

		# Calculate horizontal velocity based on forward_vel and current facing
		# If fixed_direction, use slide_direction, otherwise player's forward.
		var current_fwd_dir = slide_direction if fixed_direction else -transform.basis.z
		velocity.x = current_fwd_dir.x * forward_vel
		velocity.z = current_fwd_dir.z * forward_vel

		# Simplified slope effect: if on slope, add some downward velocity along slope
		if on_slope:
			var slope_down_vector = floor_normal.slide(Vector3.DOWN).normalized()
			var G_force_on_slope = slope_down_vector * GRAVITY * sin(slope_angle) * 0.1 * delta # Tune multiplier
			velocity += G_force_on_slope

	else: # Became airborne
		# Keep horizontal momentum, gravity is applied in _check_common_airborne_cancels
		# Or could be handled by transitioning to an airborne state.
		# This function assumes it's called when player IS on ground.
		# If this is reached and not on floor, likely a state transition is missed.
		pass


# --- Actual Movement & Collision (via CharacterBody3D) ---
func _apply_final_movement(delta: float):
	var prev_is_on_floor = is_on_floor()

	# Apply velocity
	set_velocity(velocity)
	move_and_slide()
	velocity = get_real_velocity() # Get actual velocity after collision

	# Update collision flags AFTER movement
	just_landed = not prev_is_on_floor and is_on_floor()
	just_hit_wall = false
	just_hit_ceiling = false #is_on_ceiling() # only if needed

	if get_slide_collision_count() > 0:
		for i in get_slide_collision_count():
			var collision = get_slide_collision(i)
			if collision:
				var angle = acos(collision.get_normal().dot(Vector3.UP))
				if angle > deg_to_rad(80.0): # Mostly vertical collision = wall
					just_hit_wall = true
					wall_normal = collision.get_normal()
					# Could add more logic for ceiling detection based on normal angle
					# if collision.get_normal().dot(Vector3.DOWN) > 0.8:
					# 	just_hit_ceiling = true

	if is_on_floor():
		var floor_normal = get_floor_normal()
		# If we just landed, reset vertical velocity if not bouncing.
		if just_landed:
			velocity.y = 0 # Stop downward momentum on landing (can be adjusted for bounce)
			# Reset forward_vel if landing from a high fall and not sliding
			if previous_action == Action.FREEFALL and action_timer > 0.5 : # was in freefall for a bit
				if not ((input_flags & INPUT_ABOVE_SLIDE) and on_slope):
					forward_vel *= 0.5 # Reduce speed on normal landing
			# land_sfx.play() # Play sound here after confirming landing

	# If holding an object, ensure it follows
	if held_object and held_object_position_node:
		held_object.global_transform = held_object_position_node.global_transform


# 7. Post-Action Logic (Update Visuals, Status)
func _update_visuals_and_status(delta: float):
	# --- Animation Control ---
	# This is where you'd map current_action and action_state to specific animations
	# For MVP, it's mostly placeholder comments in _act_ functions.
	# Example:
	# match current_action:
	# 	Action.IDLE: animation_player.play("Idle")
	# 	Action.WALKING: animation_player.play("Walk") # Could blend with "Run" based on forward_vel
	# 	Action.JUMPING: animation_player.play("Jump_Rise") # then "Jump_Fall"
	# 	# ... etc.

	# --- Sound Control ---
	# Similar to animation, trigger sounds based on state changes or events.
	# Examples are in _act_ functions.

	# --- Health, Cap, etc. (MVP Skip) ---
	# update_player_health(delta)
	# update_player_cap_model()
	pass


# --- Helper: State Transition ---
func _set_player_action(new_action: Action, new_action_state: int = 0, new_interact_target = null) -> bool:
	# This function is crucial. It's like SM64's set_mario_action.
	# It returns true to indicate to the main loop that the action has changed.

	# Perform any setup for the NEW action based on ActionGroup
	var new_action_group = _get_action_group(new_action)
	# Example: SM64's set_mario_action_airborne, _moving, etc.
	match new_action_group:
		ActionGroup.AIRBORNE:
			match new_action:
				Action.JUMPING:
					if new_action_state == 1: # Backflip / Sideflip variant logic
						# Set specific Y velocity and reverse/sideways forward_vel
						pass # Placeholder for more complex jumps
					else: # Normal jump
						# velocity.y = JUMP_VELOCITY # Set in _act_jumping now
						pass
				Action.LONG_JUMPING:
					# Set Y and Forward velocity for long jump
					# forward_vel = current_action == Action.CROUCH_SLIDE ? forward_vel : RUN_SPEED # base
					pass # Done in _act_long_jumping now
				_:
					pass # Other airborne inits
		ActionGroup.MOVING:
			match new_action:
				Action.SLIDING_BEGIN:
					# Set initial sliding params if needed, done in _act_sliding_begin
					pass
				_:
					pass # Other moving inits
		_:
			pass # Other group inits

	previous_action = current_action
	current_action = new_action
	current_action_group = new_action_group # Update group based on new action
	action_timer = 0.0
	action_state = new_action_state

	if new_interact_target: # For actions like GRABBING
		interact_target = new_interact_target

	# Reset sound flags (SM64 concept, less direct in Godot but can be useful)
	# flags &= ~PLAYER_ACTION_SOUND_PLAYED

	# print_debug("Action changed: ", Action.keys()[previous_action], " -> ", Action.keys()[current_action])
	return true # Signal that action has changed

# --- Helper: Object Interaction ---
func _grab_object(obj_to_grab: Node3D):
	if obj_to_grab and obj_to_grab.has_method("get_grabbed"):
		obj_to_grab.get_grabbed(held_object_position_node) # Tell object it's grabbed
		held_object = obj_to_grab
		can_grab_cooldown = 0.5 # Prevent immediate re-grab after dropping
		# grab_sfx.play()
		# print_debug("Grabbed object: ", held_object.name)

func _drop_object():
	if held_object and held_object.has_method("get_dropped"):
		held_object.get_dropped(velocity) # Tell object it's dropped, pass player vel for throw
		held_object = null
		can_grab_cooldown = 0.5
		# print_debug("Dropped object")

# Example method for a grabbable object (put this in the grabbable object's script)
# extends RigidBody3D or Area3D or StaticBody3D
# func is_grabbable() -> bool: return true
# func get_grabbed(attach_to_node: Node3D):
# 	# Disable my physics, collision, or script processing
# 	# Reparent or set transform to follow attach_to_node
# 	get_parent().remove_child(self)
# 	attach_to_node.add_child(self)
# 	global_transform = attach_to_node.global_transform
# 	if self is RigidBody3D: freeze = true
# func get_dropped(throw_velocity: Vector3):
# 	var new_parent = get_parent().get_parent() # Assume player is child of scene root
# 	get_parent().remove_child(self)
# 	new_parent.add_child(self)
# 	if self is RigidBody3D:
# 		freeze = false
# 		linear_velocity = throw_velocity * 0.5 # Apply some force
