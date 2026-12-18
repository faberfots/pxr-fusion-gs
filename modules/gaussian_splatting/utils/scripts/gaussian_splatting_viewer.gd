class_name GaussianSplattingViewer
extends Node3D
## Scene/command owner. Jobs own CPU decoding; rasterizer owns all RD operations.
signal all_splats_loading_started
signal all_splats_loading_completed(total_splat_count: int)
signal loading_started(file_path: String)
signal loading_completed(file_path: String, splat_count: int)
signal splat_loading_progress(progress: float, splats_loaded: int, total_splats: int)
signal error_occurred(error_message: String, error_code: int)
signal render_state_changed(is_rendering: bool)
signal camera_movement_changed(is_moving: bool)
signal splat_clicked(world_position: Vector3)
signal stats_updated(stats: Dictionary)
signal load_zone_visibility_changed(is_visible: bool)
signal scene_mode_changed(mode: SceneMode, mode_name: String)
signal model_registry_changed
signal selection_changed(model_id: String)
var selected_model_id := ""
var selected_model_ids: Array[String] = []
signal multi_selection_changed(model_ids: Array[String])
var _selection_additive := false
var _transform_undo: Array[Dictionary] = []
var _transform_redo: Array[Dictionary] = []
signal configuration_applied(settings: GaussianSplattingConfig)
signal batch_finished(successes: int, failures: int)
const ViewerState = GSStateMachine.State
enum LoadMode { REPLACE, APPEND, SMART }
enum SceneMode { UNKNOWN, OBJECT_MODE, ENVIRONMENT_MODE }
@export var config: GaussianSplattingConfig:
	set(value):
		config = value
		if _ready_complete and not _applying_config:
			call_deferred("_apply_config")
@export var lighting:GSLightingSettings=GSLightingSettings.new()
@export var shadow_light:DirectionalLight3D
var atmosphere:=GSSkySession.new()
var _shadow_signature:=0
var _shadow_error:=false
@export var load_splats_on_ready := true
@export var auto_start_rendering := true
@export var show_loading_ui := false
@export var enable_debug_stats := false
@export var environment_size_threshold := GSConstants.ENVIRONMENT_SIZE_THRESHOLD_M
@export_group("Smart Camera")
@export_range(0.0, 1.0, 0.05) var smart_camera_clearance_factor := 0.5
@export_group("Integrations")
@export var event_bus: GSEventBus
@export var preloader: GSPreloader
@export var memory_monitor: GSMemoryMonitor
@export var camera_controller: CameraController
@export_dir var spatial_shader_directory := "res://modules/gaussian_splatting/shaders/spatial"
@export_dir var compute_shader_directory := "res://modules/gaussian_splatting/shaders/compute"
var rendered_mesh: MeshInstance3D
var rendered_material: ShaderMaterial
var loading_bar: LoadingBar
var stats_timer: Timer
var rasterizer: GaussianSplattingRasterizer
var render_texture: Texture2DRD
var current_scene_mode := SceneMode.UNKNOWN
var _state_machine := GSStateMachine.new()
var current_state: GSStateMachine.State:
	get: return _state_machine.current_state
	set(value): _state_machine.transition_to(value)
var show_load_zone := false:
	set(value):
		if show_load_zone != value:
			show_load_zone = value
			load_zone_visibility_changed.emit(value)
var managed_splats: Dictionary:
	get:
		var result := {}
		for record in _records.values():
			var node = record.node.get_ref()
			if is_instance_valid(node):
				result[node] = record.resource
		return result
var _node_to_instance_id: Dictionary:
	get:
		var result := {}
		for record in _records.values():
			var node = record.node.get_ref()
			if is_instance_valid(node) and int(record.instance_id) > 0:
				result[node] = record.instance_id
		return result
var total_splats_to_load: int:
	get:
		var count := 0
		for record in _records.values():
			if record.status == "loaded":
				count += int(record.count)
		return count
var splat_progress_counter: Array[int] = [0]
var last_error := ""
var frame_count := 0
var time_accumulator := 0.0
var _records: Dictionary = {}
var _mesh_models:Dictionary={}
var _mesh_job:GSSceneImportJob
var _model_navigation:GSModelNavigation
var mesh_edit_collisions_enabled:=true
var mesh_edit_shape_quality:GSMeshMotionJob.Quality=GSMeshMotionJob.Quality.FAST
var _mesh_edit_guard:GSMeshEditGuard
var _pending_asset_edit:Dictionary={}
var _completed_asset_edit:Dictionary={}
enum EditResult { REFUSED, PENDING, APPLIED, CONSTRAINED }
var model_navigation_active:bool:
	get:return _model_navigation!=null and _model_navigation.state!=GSModelNavigation.State.IDLE
func get_model_navigation_state()->Dictionary:
	return _model_navigation.snapshot() if _model_navigation else {"active":false,"preparing":false,"walking":false,"model_id":"","speed":3.0,"status":"Choose a GLB model to walk through an environment"}
func start_model_navigation()->Error:
	if camera_controller.has_movement_blocker("model_transform") or not _pending_asset_edit.is_empty():return ERR_BUSY
	if placement_active or composition_busy or is_loading() or _atlas_migration:return ERR_BUSY
	var model:=get_selected_asset() as GSSceneMesh
	if not model or resolve_import_kind(model)==GaussianSplat.ImportKind.ENVIRONMENT:
		composition_progress.emit("Choose an unlocked GLB model, rather than the environment, to drive.");return ERR_UNAVAILABLE
	if not _model_navigation:_model_navigation=GSModelNavigation.new(self)
	var result:=_model_navigation.start(model)
	if result!=OK:composition_progress.emit("This model cannot be driven. It must be visible, unlocked and rigid.")
	return result
func stop_model_navigation()->void:
	if _model_navigation:_model_navigation.stop()
func set_model_navigation_speed(value:float)->void:
	if _model_navigation:_model_navigation.speed=clampf(value,0.1,50.0)
var _asset_picks:Dictionary={}

var _asset_revision:=0
var managed_assets:Array[Node3D]:
	get:
		var nodes:Array[Node3D]=[]
		for node in managed_splats:nodes.append(node)
		for ref in _mesh_models.values():
			var node:Node3D=ref.get_ref()
			if is_instance_valid(node):nodes.append(node)
		return nodes
var _pending: Array[int] = []
var _free_instance_ids: Array[int] = []
var _active_job: GSLoadJob
var _active_node_id := 0
var _generation := 0
var _ready_complete := false
var _clearing := false
var _applying_config := false
var _queued_configuration: GaussianSplattingConfig
var _atlas_migration: GSAtlasMigration
var _deferred_registration: Array[WeakRef] = []
var _clear_after_migration := false
signal configuration_migration_changed(active: bool)
signal performance_notice(message:String)
const RenderPolicy=preload("res://modules/gaussian_splatting/utils/scripts/gs_render_policy.gd")
var performance:=RenderPolicy.new()
signal configuration_migration_progress(fraction:float)

var _applied_config: GaussianSplattingConfig
var _compositor: GSCompositorEffect
var _compositor_camera: Camera3D
var _request_serial := 0
var _batch_total := 0
var _batch_loaded := 0
var _batch_successes := 0
var _batch_failures := 0
var _initial_framing := true
var _last_activity := 0.0
var _idle_elapsed := 0.0
var _last_basis := Basis.IDENTITY
var _force_redraw := true
var _color_comparison := false
var _selection_pick_request := -1
var _left_press := Vector2.INF
var _hybrid_nodes: Array[GSAlphaMesh3D] = []
var _hybrid_signature := 0
var _hybrid_error := ""
signal model_clicked(model_id:String,world_position:Vector3)
signal model_probe_completed(request_id:int,model_id:String,world_position:Vector3)
var _model_probe_request:=-1

func request_model_probe(screen_position:Vector2)->int:
	# A read-only pick uses the existing GPU path without invoking camera focus.
	if is_loading() or composition_busy or placement_active or _atlas_migration or not rasterizer:return -1
	cancel_model_probe(_model_probe_request)
	_selection_pick_request=-1
	_request_serial+=1;_model_probe_request=_request_serial
	_queue_asset_pick(screen_position,_request_serial)
	_force_redraw=true;_last_activity=0.0
	return _request_serial
func cancel_model_probe(request_id:int)->void:
	if request_id<0 or request_id!=_model_probe_request:return
	if rasterizer:rasterizer.cancel_pick()
	_model_probe_request=-1
	_asset_picks.erase(request_id)
signal composition_operation_changed(active:bool)
signal composition_progress(message:String)
var _composition:GSComposition
var _composition_restoring:=false
var _composition_protecting:=false
var _closing:=false
var composition_busy:bool:
	get:return _composition!=null
signal composition_profile_ready(profile:Dictionary)
var last_composition_profile:Dictionary={}
signal load_profile_ready(path:String,profile:Dictionary)
var _load_profiles:Array[Dictionary]=[]
func get_load_profiles()->Array[Dictionary]:return _load_profiles.duplicate(true)

func _profile_preview_frame(id:int,epoch:int)->void:
	if epoch!=_generation or not _records.has(id):return
	var record:Dictionary=_records[id]
	record.profile["first_preview_us"]=Time.get_ticks_usec()-int(record.profile.started_us)
func get_loading_state()->Dictionary:
	var uploaded:=0;var complete:=0;var total:=0;var preview:=false
	for record in _records.values():
		if record.status=="failed":continue
		total+=int(record.count);uploaded+=int(record.uploaded)
		if record.status=="loaded":complete+=int(record.count)
		else:preview=preview or record.get("preview",false)
	return {"active":is_loading(),"resident_splats":uploaded,"complete_splats":complete,"total_splats":total,"preview":preview}
func _profile_first_frame(id:int,epoch:int)->void:
	if epoch!=_generation or not _records.has(id):return
	var record:Dictionary=_records[id]
	var model:GaussianSplat=record.node.get_ref()
	if not is_instance_valid(model) or not model.is_visible_in_tree():return
	record.profile["first_frame_us"]=Time.get_ticks_usec()-int(record.profile.started_us)
	load_profile_ready.emit(record.path,record.profile.duplicate(true))

signal placement_changed(active:bool)
var _placement:GSPlacementSession
var _replacement:GSComposition.SceneBackup
var _placement_pick_id:=-1
var _placement_left_press:=Vector2.INF
var placement_active:bool:
	get:return _placement!=null

signal import_requested(replace_scene:bool)
func request_import(replace_scene:bool=false)->void:
	import_requested.emit(replace_scene)
	show_load_zone=true
func begin_model_placement(path:String,screen_position:Vector2=Vector2.INF,kind:int=GaussianSplat.ImportKind.AUTO,replace_scene:bool=false)->Error:
	stop_model_navigation()
	if kind not in GaussianSplat.ImportKind.values():return ERR_INVALID_PARAMETER
	if placement_active or composition_busy or is_loading() or _atlas_migration or _applying_config:
		_report_error("Finish or cancel the current operation before placing another model.",ERR_BUSY);return ERR_BUSY
	if GSSceneImportJob.supports(path):return _begin_mesh_placement(path,screen_position,kind,replace_scene)
	var session:=GSPlacementSession.new(self)
	session.previous_initial_framing=_initial_framing;session.was_rendering=is_rendering()
	var model:=_load_new_splat_from_path(path,LoadMode.REPLACE if replace_scene else LoadMode.APPEND)
	if not model:_initial_framing=session.previous_initial_framing;return FAILED
	_initial_framing=false
	model.import_kind=kind as GaussianSplat.ImportKind
	if config.loading_progressive_preview and kind==GaussianSplat.ImportKind.ENVIRONMENT:model.show()
	else:model.hide()
	session.model=model
	var viewport_rect:=get_viewport().get_visible_rect()
	session.set_cursor(screen_position if screen_position.is_finite() and viewport_rect.has_point(screen_position) else viewport_rect.get_center())
	_placement=session;_selection_pick_request=-1;rasterizer.cancel_pick()
	placement_changed.emit(true);_force_redraw=true
	return OK
func get_placement_state()->Dictionary:
	return _placement.snapshot() if placement_active else {}
func resolve_import_kind(model:Node3D)->GaussianSplat.ImportKind:
	if model.import_kind!=GaussianSplat.ImportKind.AUTO:return model.import_kind
	return GaussianSplat.ImportKind.ENVIRONMENT if _auto_scene_mode(get_asset_world_bounds(model))==SceneMode.ENVIRONMENT_MODE else GaussianSplat.ImportKind.OBJECT
func set_placement_kind(value:int)->void:
	if placement_active and is_instance_valid(_placement.model) and value in GaussianSplat.ImportKind.values():
		_placement.model.import_kind=value as GaussianSplat.ImportKind
		_placement.invalidate_pick()
func finish_environment_import()->void:
	if not placement_active or not _placement.ready:return
	var model:=_placement.model
	model.global_transform=_placement.initial_node
	_commit_replacement()
	if model is GSSceneMesh:model.preview(false);_initialize_mesh_lighting()
	model.show();_placement=null;_placement_left_press=Vector2.INF;_placement_pick_id=-1
	rasterizer.cancel_pick();select_model_id(model.model_id)
	enter_environment(model)
	placement_changed.emit(false);model_registry_changed.emit();_force_redraw=true
	_apply_queued_configuration.call_deferred()
func enter_environment(model:Node3D)->bool:
	if placement_active or composition_busy or not is_instance_valid(model) or not model.is_loaded or not model.is_visible_in_tree():return false
	if resolve_import_kind(model)!=GaussianSplat.ImportKind.ENVIRONMENT:return false
	if model is GSSceneMesh:
		set_scene_mode(SceneMode.ENVIRONMENT_MODE,false)
		return _frame_asset_bounds([model.model_id])
	var record:Dictionary=_records.get(model.get_instance_id(),{})
	if record.is_empty():return false
	var free_camera:=camera_controller.get_node_or_null("FreeLookCamera") as CameraInterface
	if free_camera:camera_controller.set_camera(free_camera)
	set_scene_mode(SceneMode.ENVIRONMENT_MODE,false)
	_position_environment_camera([record],get_model_world_bounds(model))
	if event_bus:event_bus.emit_event(GSEventBus.EVENT_CAMERA_POSITIONED,{"position":get_camera().global_position,"mode":current_scene_mode,"model_id":model.model_id})
	return true
func home_view()->void:
	if placement_active or composition_busy:return
	var selected:=get_selected_asset()
	if selected and enter_environment(selected):return
	for node in managed_assets:
		if node is GSSceneMesh and enter_environment(node):return
	# The last visible environment is the current walkthrough, even with an object selected.
	var records:=_records.values()
	records.reverse()
	for record in records:
		var model:GaussianSplat=record.node.get_ref()
		if record.status=="loaded" and is_instance_valid(model) and enter_environment(model):return
	camera_controller.go_home()
func set_placement_anchor(value:int)->void:
	if placement_active:_placement.set_anchor(value)
func request_model_placement()->void:
	if placement_active:_placement.request_confirmation()
func request_placement_pick(point:Vector2)->int:
	_request_serial+=1;_placement_pick_id=_request_serial
	_dispatch_placement_pick.call_deferred(point,_placement_pick_id)
	return _placement_pick_id
func _dispatch_placement_pick(point:Vector2,request_id:int)->void:
	if not placement_active or request_id!=_placement_pick_id or not rasterizer:return
	var scale:=Vector2(get_viewport().size)/get_viewport().get_visible_rect().size
	rasterizer.request_pick(point*scale,request_id)
	_force_redraw=true;_last_activity=0.0
func confirm_model_placement(use_original:bool=false)->bool:
	if not placement_active or not _placement.ready or not is_instance_valid(_placement.model):return false
	if not use_original and not _placement.target.is_finite():return false
	var model:=_placement.model
	if model.transform_locked:return false
	if not use_original and model is GSSceneMesh and mesh_edit_collisions_enabled:
		if not Engine.is_in_physics_frame():
			_placement.request_confirmation()
			return false
		if model.has_deformation or model.motion_error!=OK:
			_placement.refuse("Solid placement needs a rigid mesh. Choose Original to keep its authored pose.")
			return false
		if not prepare_asset_edits([model.model_id]):
			_placement.feedback="Preparing solid shapes · Esc cancels"
			return false
		camera_controller.set_model_camera_collision(true)
		var blocked:=_mesh_edit_guard.placement_blocked(model)
		camera_controller.set_model_camera_collision(false)
		if blocked:
			_placement.refuse("Blocked by solid geometry · choose another spot")
			return false
	var frame_original:=use_original and (_placement.previous_initial_framing or _replacement!=null)
	if use_original:model.global_transform=_placement.initial_node
	_commit_replacement()
	if model is GSSceneMesh:model.preview(false);_initialize_mesh_lighting()
	model.show();_placement=null;_placement_left_press=Vector2.INF
	rasterizer.cancel_pick();select_model_id(model.model_id)
	if frame_original:
		set_scene_mode(SceneMode.OBJECT_MODE,false)
		if model is GSSceneMesh:_frame_asset_bounds([model.model_id])
		else:recenter_camera(false)
	elif current_scene_mode==SceneMode.UNKNOWN:set_scene_mode(SceneMode.OBJECT_MODE,false)
	placement_changed.emit(false);model_registry_changed.emit();_force_redraw=true
	_apply_queued_configuration.call_deferred()
	return true
func cancel_model_placement()->void:
	if not placement_active:return
	var session:=_placement;_placement=null;_placement_left_press=Vector2.INF
	_initial_framing=session.previous_initial_framing
	if rasterizer:rasterizer.cancel_pick()
	if _replacement:
		if _clearing:_discard_replacement()
		else:_rollback_replacement()
		placement_changed.emit(false)
		return
	var was_clearing:=_clearing;_clearing=true
	if is_instance_valid(session.model):
		if session.model is GSSceneMesh:
			if _mesh_job:_mesh_job.cancel()
			unregister_mesh(session.model)
		else:unregister_splat(session.model)
		session.model.queue_free()
	_clearing=was_clearing
	if not _clearing and not _active_job and current_state==ViewerState.LOADING:_start_next_job()
	placement_changed.emit(false);_force_redraw=true
	_apply_queued_configuration.call_deferred()

func _physics_process(_delta:float)->void:
	if not _pending_asset_edit.is_empty():
		var request:=_pending_asset_edit;_pending_asset_edit={}
		var outcome:=request_asset_edits(request.poses,request.node_space)
		if outcome!=EditResult.PENDING:
			request.result=outcome
			_completed_asset_edit=request
	if _model_navigation:_model_navigation.step(_delta)
	if placement_active and not _closing and not _composition_protecting:_placement.physics_update()
	for id in _asset_picks.keys():
		var pick:Dictionary=_asset_picks[id]
		if pick.mesh_done:continue
		var camera:=get_camera()
		if not camera:
			pick.mesh_done=true
			_finish_asset_pick(id)
			continue
		var origin:Vector3=pick.origin
		var direction:Vector3=pick.ray
		var query:=PhysicsRayQueryParameters3D.create(origin,origin+direction*camera.far,GSSceneMesh.PICK_LAYER)
		var hit:=get_world_3d().direct_space_state.intersect_ray(query)
		pick.mesh_done=true;pick.mesh="";pick.mesh_position=Vector3.INF
		if not hit.is_empty():
			var ref:WeakRef=hit.collider.get_meta("scene_asset",null)
			var mesh:GSSceneMesh=ref.get_ref() if ref else null
			if is_instance_valid(mesh) and _mesh_models.has(mesh.get_instance_id()) and mesh.is_visible_in_tree() and mesh.is_loaded:pick.mesh=mesh.model_id;pick.mesh_position=hit.position
		_finish_asset_pick(id)

func save_composition(path:String,include_assets:bool=false)->Error:
	return await _run_composition(path,false,false,include_assets)
func open_composition(path:String,links:Dictionary={})->Error:
	return await _run_composition(path,true,false,false,links)
func add_composition(path:String,links:Dictionary={})->Error:
	return await _run_composition(path,true,true,false,links)
func import_path(path:String)->Error:
	if path.get_extension().to_lower()=="pxrscene":return await open_composition(path)
	if GSSceneImportJob.supports(path):return OK if await load_mesh_from_path(path) else FAILED
	return OK if load_new_splat_from_path(path) else FAILED
func _run_composition(path:String,opening:bool,adding:bool=false,include_assets:bool=false,links:Dictionary={})->Error:
	stop_model_navigation()
	if composition_busy or placement_active or is_loading() or _atlas_migration or _applying_config:
		_report_error("Finish the current load or settings operation first.",ERR_BUSY);return ERR_BUSY
	if _applied_config and config.gpu_signature()!=_applied_config.gpu_signature():
		_report_error("Wait for the pending quality settings to finish.",ERR_BUSY);return ERR_BUSY
	if not rasterizer or not rasterizer.gpu_init_complete:
		_report_error("Renderer is not ready.",ERR_UNAVAILABLE);return ERR_UNAVAILABLE
	var operation_started:=Time.get_ticks_usec()
	cancel_asset_edits()
	var operation:=GSComposition.new()
	operation.approved_links=links.duplicate(true)
	_composition=operation
	set_camera_blocker("composition",true);composition_operation_changed.emit(true)
	# The operation runs independently, so freeing the viewer cannot orphan its IO.
	operation.begin.call_deferred(self,path,opening,adding,include_assets)
	var result:Dictionary=await operation.completed
	if _closing or not is_inside_tree():return ERR_SKIP
	last_composition_profile=operation.profile.duplicate(true);last_composition_profile["total_us"]=Time.get_ticks_usec()-operation_started
	composition_profile_ready.emit(last_composition_profile.duplicate(true))
	_composition=null;set_camera_blocker("composition",false)
	composition_operation_changed.emit(false)
	_apply_queued_configuration.call_deferred()
	if result.has("error"):
		_report_error(result.error,result.get("code",ERR_FILE_CORRUPT));return result.get("code",ERR_FILE_CORRUPT)
	composition_progress.emit(("Scene added: " if adding else ("Scene opened: " if opening else "Scene saved: "))+path.get_file())
	return OK

func _input(_event:InputEvent)->void:
	if _model_navigation and _model_navigation.handle(_event):get_viewport().set_input_as_handled();return
	if composition_busy:get_viewport().set_input_as_handled()

func _notification(what:int)->void:
	if what==NOTIFICATION_WM_WINDOW_FOCUS_OUT and _model_navigation:_model_navigation.release_input()

func _enter_tree() -> void:
	_closing=false
	add_to_group("gaussian_splat_viewers")

func _ready() -> void:
	atmosphere.bind(GSSkySettings.node(self))
	composition_operation_changed.connect(atmosphere.on_composition)
	_state_machine.state_changed.connect(_on_state_changed)
	model_registry_changed.connect(func():
		_force_redraw = true
		_asset_revision+=1
		_invalidate_screen_queries()
	)
	if not config:
		config = GaussianSplattingConfig.create_default()
	if not config.validate():
		_report_error("Invalid configuration: " + "; ".join(config.validation_errors()), ERR_INVALID_PARAMETER, true)
		return
	_initialize_components()
	if not camera_controller or not get_camera():
		_report_error("No usable viewer camera", ERR_UNAVAILABLE, true)
		return
	_ready_complete = true
	_connect_config()
	_apply_config()
	if not rasterizer or not rasterizer.gpu_init_complete:
		return
	if load_splats_on_ready:
		_discover_owned_splats(self)
	if _pending.is_empty() and not _active_job:
		current_state = ViewerState.READY
		if auto_start_rendering:
			start_rendering()

func _initialize_components() -> void:
	var device:=RenderingServer.get_rendering_device()
	if device:
		var viewport:=get_viewport()
		var scene_msaa:=GaussianSplattingRasterizer.scene_msaa_mode(viewport.msaa_3d,device.get_device_name())
		if scene_msaa!=viewport.msaa_3d:
			viewport.msaa_3d=scene_msaa as Viewport.MSAA
			print("[GSViewer] Using native 4x scene MSAA for llvmpipe depth integration.")
	render_texture = Texture2DRD.new()
	rendered_mesh = get_node_or_null("RenderedSplats")
	if not rendered_mesh:
		rendered_mesh = MeshInstance3D.new()
		rendered_mesh.name = "RenderedSplats"
		add_child(rendered_mesh)
	var quad := QuadMesh.new()
	quad.flip_faces = true
	quad.size = Vector2(2, 2)
	rendered_mesh.mesh = quad
	rendered_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	rendered_mesh.extra_cull_margin = 16384.0
	rendered_material = ShaderMaterial.new()
	rendered_material.shader = load(spatial_shader_directory.path_join("main.gdshader"))
	rendered_mesh.set_surface_override_material(0, rendered_material)
	rendered_material.set_shader_parameter("render_texture", render_texture)
	if not camera_controller:
		_create_default_camera_system()
	camera_controller.camera_switched.connect(_on_camera_switched)
	camera_controller.mesh_floor_provider=weakref(self)
	camera_controller.camera_movement_changed.connect(func(moving): camera_movement_changed.emit(moving))
	var viewport := get_viewport()
	if not viewport.size_changed.is_connected(_on_viewport_resized):
		viewport.size_changed.connect(_on_viewport_resized)
	if show_loading_ui:
		loading_bar = LoadingBar.new()
		loading_bar.color = Color(1, 1, 1, 0)
		loading_bar.size = Vector2(viewport.size.x, 5)
		var layer := CanvasLayer.new()
		layer.name = "LoadingUI"
		layer.add_child(loading_bar)
		add_child(layer)
	stats_timer = get_node_or_null("StatsTimer")
	if not stats_timer:
		stats_timer = Timer.new()
		stats_timer.name = "StatsTimer"
		add_child(stats_timer)
	stats_timer.timeout.connect(func():
		if enable_debug_stats:
			stats_updated.emit(get_stats())
	)
	stats_timer.start(config.debug_update_interval)
	if event_bus:
		loading_started.connect(func(path): event_bus.emit_event(GSEventBus.EVENT_LOADING_STARTED, {"file_path": path}))
		loading_completed.connect(func(path, count): event_bus.emit_event(GSEventBus.EVENT_LOADING_COMPLETED, {"file_path": path, "splat_count": count}))
		splat_loading_progress.connect(func(progress, count, total): event_bus.emit_loading_progress(progress, count, total))
		error_occurred.connect(func(message, code): event_bus.emit_error(message, code))
		render_state_changed.connect(func(rendering): event_bus.emit_event(GSEventBus.EVENT_RENDER_STATE_CHANGED, {"is_rendering": rendering}))
		scene_mode_changed.connect(func(mode, label): event_bus.emit_event(GSEventBus.EVENT_SCENE_MODE_CHANGED, {"mode": mode, "mode_name": label}))

func _connect_config() -> void:
	if config and not config.config_changed.is_connected(_queue_config_application):
		config.config_changed.connect(_queue_config_application)

func _queue_config_application() -> void:
	call_deferred("_apply_config")

func _apply_config() -> void:
	if not _ready_complete: return
	if _replacement or (placement_active and not _only_color_changed()):
		_queued_configuration=config.duplicate(true)
		return
	if composition_busy:
		_queued_configuration=config.duplicate(true)
		return
	if _applying_config:
		_queued_configuration = config.duplicate(true)
		return
	_applying_config = true
	if not config.validate():
		_report_error("Configuration rejected: " + "; ".join(config.validation_errors()), ERR_INVALID_PARAMETER)
		if _applied_config:
			config = _applied_config.duplicate(true)
		_applying_config = false
		_connect_config()
		return
	if _only_color_changed():
		_update_color_uniforms()
		_applied_config=config.duplicate(true)
		_applying_config=false
		_connect_config()
		configuration_applied.emit(config)
		_apply_queued_configuration.call_deferred()
		return
	var gpu_changed := _applied_config == null or config.gpu_signature() != _applied_config.gpu_signature()
	if gpu_changed and not _records.is_empty():
		if is_loading():
			_queued_configuration = config.duplicate(true)
			config = _applied_config.duplicate(true)
			_applying_config = false
			_connect_config()
			configuration_applied.emit(config)
			return
		var requested := config.duplicate(true)
		var migrated: Error = await _migrate_atlas(requested)
		if migrated != OK:
			_report_error("GPU configuration preserved: " + error_string(migrated), migrated)
			config = _applied_config.duplicate(true)
			_applying_config = false
			_connect_config()
			configuration_applied.emit(config)
			_apply_queued_configuration.call_deferred()
			return
		config = requested
		gpu_changed = false

	if gpu_changed:
		if rasterizer:
			_detach_compositor()
			rasterizer.cleanup()
		rasterizer = GaussianSplattingRasterizer.new(get_viewport().size, render_texture, get_camera(), config)
		rasterizer.compute_shader_path = compute_shader_directory
		var result := rasterizer.init_gpu()
		if result != OK and _applied_config:
			_report_error("GPU configuration was rejected; restoring previous settings: " + error_string(result), result)
			rasterizer.cleanup()
			config = _applied_config.duplicate(true)
			rasterizer = GaussianSplattingRasterizer.new(get_viewport().size, render_texture, get_camera(), config)
			rasterizer.compute_shader_path = compute_shader_directory
			result = rasterizer.init_gpu()
		if result != OK:
			_report_error("Cannot initialize the GS renderer: " + error_string(result), result, true)
			_applying_config = false
			return
		_connect_renderer_signals()
		_free_instance_ids.clear()
		for i in range(config.memory_max_instances, 0, -1):
			_free_instance_ids.append(i)
		_attach_compositor(get_camera())
	else:
		rasterizer.model_scale[0] = config.default_model_scale
		rasterizer.should_enable_heatmap[0] = config.enable_heatmap_by_default
		if not _applied_config or not is_equal_approx(config.default_render_scale,_applied_config.default_render_scale):
			var resize_result:=_set_render_scale(config.default_render_scale)
			if resize_result!=OK:
				if _applied_config:config.default_render_scale=_applied_config.default_render_scale
				_report_error("Render scale exceeds available GPU texture headroom",resize_result)
			else:performance.reset()
	_update_color_uniforms()
	var camera_fov:=config.camera_default_fov
	if _applied_config and get_camera() and is_equal_approx(config.camera_default_fov,_applied_config.camera_default_fov):camera_fov=get_camera().fov
	camera_controller.apply_settings({"mouse_sensitivity": config.camera_mouse_sensitivity, "run_speed_multiplier": config.camera_run_speed_multiplier, "acceleration": config.camera_acceleration, "deceleration": config.camera_deceleration, "vel_multiplier": config.camera_velocity_multiplier, "fov": camera_fov})
	stats_timer.wait_time = config.debug_update_interval
	if memory_monitor:
		memory_monitor.vram_budget_mb = config.memory_max_vram_budget_mb
		memory_monitor.usage_provider = Callable(rasterizer, "get_stats")
	_applied_config = config.duplicate(true)
	_applying_config = false
	_connect_config()
	configuration_applied.emit(config)
	_apply_queued_configuration.call_deferred()
	_force_redraw = true
	_last_activity = 0.0
	if current_state == ViewerState.UNINITIALIZED or current_state == ViewerState.ERROR:
		current_state = ViewerState.READY

func _discover_owned_splats(parent: Node) -> void:
	for child in parent.get_children():
		if child is GaussianSplattingViewer and child != self:
			continue
		if child is GaussianSplat:
			register_splat(child)
		_discover_owned_splats(child)

func register_splat(node: GaussianSplat) -> void:
	if not is_instance_valid(node) or node.is_queued_for_deletion():return
	if _replacement and (not _replacement.parked or node!=_replacement.pending):return
	if _atlas_migration:
		if is_instance_valid(node): _deferred_registration.append(weakref(node))
		return
	if _clearing or not _ready_complete or not is_instance_valid(node) or not node.is_inside_tree():
		return
	var id := node.get_instance_id()
	if _records.has(id):
		if _records[id].path != node.file_path or _records[id].revision != node.revision:
			unregister_splat(node)
		else:
			return
	if not rasterizer or not rasterizer.gpu_init_complete:
		_report_error("Renderer is unavailable", ERR_UNAVAILABLE)
		return
	var admitted:=Time.get_ticks_usec()
	var metadata := PlyConverter.inspect(node.file_path, config.max_vertices)
	if metadata.has("error"):
		_report_error(metadata.error, metadata.get("code", ERR_FILE_CORRUPT))
		return
	var count: int = metadata.vertex_count
	var reserved := 0
	for record in _records.values():
		if record.status != "failed": reserved += int(record.count)
	if reserved + count > rasterizer.atlas_capacity_splats or _records.size() >= config.memory_max_instances:
		_report_error("Model exceeds the complete GPU budget or instance capacity. Existing content was preserved.", ERR_OUT_OF_MEMORY)
		return
	node.assign_viewer(self)
	for record in _records.values():
		var other = record.node.get_ref()
		if is_instance_valid(other) and other.model_id == node.model_id:
			node.model_id = Crypto.new().generate_random_bytes(16).hex_encode()
	var resource := GaussianSplatResource.new()
	resource.splat_count = count
	resource.source_file = node.file_path
	_records[id] = {"node": weakref(node), "path": node.file_path, "revision": node.revision, "count": count, "status": "queued", "instance_id": 0, "offset": -1, "uploaded": 0,"profile":{"started_us":admitted,"admission_us":Time.get_ticks_usec()-admitted,"upload_enqueue_us":0,"pump_calls":0,"peak_pump_us":0}, "resource": resource, "samples": PackedVector3Array(), "sum": Vector3.ZERO, "transform": Transform3D.IDENTITY, "visible": false}
	_pending.append(id)
	if _active_job:
		_batch_total += count
	model_registry_changed.emit()
	if not _active_job:
		_begin_batch()
		_start_next_job()

func load_new_splat_from_path(path: String, mode: LoadMode = LoadMode.SMART, transform: Transform3D = Transform3D.IDENTITY) -> GaussianSplat:
	if composition_busy or placement_active or _replacement:
		_report_error("Finish the current scene operation first.",ERR_BUSY);return null
	return _load_new_splat_from_path(path,mode,transform)

func _stage_replacement(backup:GSComposition.SceneBackup)->void:
	_composition_protecting=true
	composition_progress.emit("Protecting the current scene before import…")
	var result:=await backup.disk.checkpoint(rasterizer,backup.records,get_tree())
	if not is_instance_valid(self) or _closing or backup!=_replacement:return
	_composition_protecting=false
	if result==OK and is_instance_valid(backup.pending):
		backup.park(self)
		_initial_framing=not placement_active
		register_splat(backup.pending)
		if _replacement!=backup or _records.has(backup.pending.get_instance_id()):return
	else:_report_error("Could not protect this scene. The existing models were preserved.",result)
	if placement_active:cancel_model_placement()
	else:_rollback_replacement()

func _commit_replacement()->void:
	if not _replacement:return
	if placement_active:
		var history:=get_node_or_null("/root/HistoryManager")
		if history:history.add_file(_placement.model.file_path)
	_replacement.commit(self)
	_replacement=null
	current_scene_mode=SceneMode.UNKNOWN
	_shadow_signature=0
	_hybrid_signature=0
	_force_redraw=true
	if event_bus:event_bus.emit_event(GSEventBus.EVENT_SCENE_CLEARED,{})

func _discard_replacement()->void:
	if not _replacement:return
	var backup:=_replacement
	_replacement=null
	_composition_protecting=false
	if backup.parked:backup.commit(self)
	else:
		if backup.disk:backup.disk.dispose()
		if is_instance_valid(backup.pending):backup.pending.queue_free()

func _rollback_replacement()->void:
	var backup:=_replacement
	if not backup.parked:_discard_replacement()
	else:
		var recovery:=await backup.rollback(self)
		if not is_instance_valid(self) or _closing or _replacement!=backup:return
		_replacement=null
		if recovery.has("error"):_report_error(recovery.error,recovery.code,true)
	_apply_queued_configuration.call_deferred()

func _load_new_splat_from_path(path: String, mode: LoadMode = LoadMode.SMART, transform: Transform3D = Transform3D.IDENTITY) -> GaussianSplat:
	if _atlas_migration:
		_report_error("Atlas configuration is being applied; retry loading when it completes.", ERR_BUSY)
		return null
	if not _ready_complete or not rasterizer or not rasterizer.gpu_init_complete:
		_report_error("Renderer is not ready", ERR_UNAVAILABLE)
		return null
	var metadata := PlyConverter.inspect(path, config.max_vertices)
	if metadata.has("error"):
		_report_error(metadata.error, metadata.get("code", ERR_FILE_CORRUPT))
		return null
	if int(metadata.vertex_count) > rasterizer.atlas_capacity_splats:
		_report_error("Atlas capacity exceeded: this model has %s splats; the current atlas holds %s. Choose a larger atlas budget or unload another model." % [metadata.vertex_count, rasterizer.atlas_capacity_splats], ERR_OUT_OF_MEMORY)
		return null
	var count := int(metadata.vertex_count)
	var replacing:=mode==LoadMode.REPLACE
	if replacing and (is_loading() or _applying_config or _replacement):
		_report_error("Finish the current operation before replacing the scene.",ERR_BUSY)
		return null
	var reserved := 0
	for record in _records.values():
		if record.status != "failed": reserved += int(record.count)
	if not replacing and (reserved + count > rasterizer.atlas_capacity_splats or _records.size() >= config.memory_max_instances):
		_report_error("Cannot append within the GPU budget. Clear the scene or explicitly choose Replace.", ERR_OUT_OF_MEMORY)
		return null
	var node := GaussianSplat.new()
	node.name = path.get_file().get_basename().validate_node_name()
	node.file_path = path
	node.transform = transform
	node.assign_viewer(self)
	if replacing:
		stop_model_navigation()
		var needs_disk:=_free_instance_ids.is_empty() or not rasterizer.allocator.check_memory_guard(count*GSConstants.SPLAT_STRUCT_BYTES)
		_replacement=GSComposition.SceneBackup.new(self,GSComposition.CompositionCheckpoint.new() if needs_disk else null)
		_replacement.pending=node
		if needs_disk:
			add_child(node)
			_stage_replacement(_replacement)
			return node
		_replacement.park(self)
		_initial_framing=true
	add_child(node)
	register_splat(node)
	if _records.has(node.get_instance_id()):return node
	node.queue_free()
	if replacing and _replacement:_rollback_replacement()
	return null

func load_file(path: String) -> Error:
	return OK if load_new_splat_from_path(path, LoadMode.REPLACE) else FAILED

func _begin_batch() -> void:
	_batch_loaded = 0
	_batch_total = 0
	_batch_successes = 0
	_batch_failures = 0
	for id in _pending:
		if _records.has(id):
			_batch_total += int(_records[id].count)
	current_state = ViewerState.LOADING
	all_splats_loading_started.emit()

func _start_next_job() -> void:
	if _atlas_migration or _active_job or _closing:return
	while not _pending.is_empty():
		var id: int = _pending.pop_front()
		if not _records.has(id):
			continue
		var record: Dictionary = _records[id]
		var node = record.node.get_ref()
		if not is_instance_valid(node):
			_records.erase(id)
			continue
		var offset := rasterizer.allocator.allocate(int(record.count) * GSConstants.SPLAT_STRUCT_BYTES)
		# Only a fragmented append benefits from repacking. A scene transaction
		# may have parked blocks outside _records and must retain their offsets.
		if offset<0 and not _free_instance_ids.is_empty() and not _replacement and not composition_busy and not record.get("repack_attempted",false) and rasterizer.allocator.get_stats().free_splats>=int(record.count):
			record["repack_attempted"]=true
			_pending.push_front(id)
			_repack_for_append(id)
			return
		if offset < 0 or _free_instance_ids.is_empty():
			if offset >= 0:
				rasterizer.allocator.free_block(offset)
			_fail_record(id, "No contiguous atlas block or free instance identity", ERR_OUT_OF_MEMORY)
			continue
		record.offset = offset
		record.instance_id = _free_instance_ids.pop_back()
		record.status = "loading"
		if config.loading_progressive_preview:rasterizer.clear_splat_data(offset,int(record.count)*240)
		rasterizer.update_instance_transform(record.instance_id, node.global_transform, false)
		_active_job = GSLoadJob.new()
		_request_serial += 1
		_active_job.request_id = _request_serial
		_active_job.generation = _generation
		_active_job.path = record.path
		_active_job.instance_id = record.instance_id
		_active_job.expected_count = record.count
		_active_job.max_vertices = config.max_vertices
		_active_job.chunk_size = config.loading_batch_size
		_active_job.gpu_block_splats=config.loading_gpu_block_splats
		_active_job.gpu_enabled=config.loading_gpu_conversion_enabled
		if _active_job.gpu_enabled:_active_job.gpu_scratch_bytes=rasterizer.reserve_import_scratch()
		_active_job.cpu_workers=config.loading_cpu_workers
		_active_job.staging_budget_mb=config.loading_staging_budget_mb
		_active_job.cache_enabled=config.loading_cache_enabled
		_active_job.cache_directory=config.loading_cache_directory
		_active_job.cache_budget_mb=config.loading_cache_budget_mb
		_active_node_id = id
		var result := _active_job.start()
		if result != OK:
			_active_job = null
			rasterizer.release_import_scratch()
			_fail_record(id, "Cannot start decoding worker", result)
			continue
		loading_started.emit(record.path)
		return
	_finish_batch()

func _repack_for_append(id:int)->void:
	var started:=Time.get_ticks_usec()
	var generation:=_generation
	var result:=await _migrate_atlas(_applied_config.duplicate(true))
	if generation!=_generation or _closing or current_state!=ViewerState.LOADING:return
	if _records.has(id):
		_records[id].profile["repack_us"]=Time.get_ticks_usec()-started
		if result!=OK:
			_pending.erase(id)
			_fail_record(id,"Could not consolidate the existing atlas",result)
	_start_next_job.call_deferred()

func _pump_job() -> void:
	if not _active_job:
		return
	var id := _active_node_id
	if not _records.has(id) or not is_instance_valid(_records[id].node.get_ref()):
		_cancel_job()
		_start_next_job()
		return
	var record: Dictionary = _records[id]
	var pumping:=Time.get_ticks_usec()
	record.profile.pump_calls+=1
	var submitted:=0
	var interactive:=_count_loaded_models()>0
	var budget_ms:=config.loading_schedule_budget_ms if interactive else maxf(config.loading_schedule_budget_ms,8.0)
	var deadline:=pumping+int(budget_ms*1000.0)
	var stride:=GSConstants.SPLAT_STRUCT_BYTES
	while Time.get_ticks_usec()<deadline:
		var remaining:=mini(config.loading_upload_budget_mb*1048576-submitted,config.loading_staging_budget_mb*1048576-rasterizer.queued_upload_bytes())
		if remaining<stride:break
		var chunk:Dictionary=record.get("pending_upload",{})
		if chunk.is_empty():chunk=_active_job.take_chunk()
		if chunk.is_empty():
			break
		if chunk.get("reset",false):
			_batch_loaded-=int(record.uploaded);record.uploaded=0;record["preview"]=false
			rasterizer.update_instance_transform(record.instance_id,record.node.get_ref().global_transform,false)
			rasterizer.clear_splat_data(int(record.offset),int(record.count)*GSConstants.SPLAT_STRUCT_BYTES)
			continue
		var cursor:=int(chunk.get("cursor",0))
		var amount:=mini(mini(32768,int(chunk.count)-cursor),remaining/stride)
		var bytes:PackedByteArray=chunk.data.slice(cursor*stride,(cursor+amount)*stride)
		var uploading:=Time.get_ticks_usec()
		var result := rasterizer.upload_splat_data(bytes,int(record.offset)+(int(chunk.start)+cursor)*stride)
		record.profile.upload_enqueue_us+=Time.get_ticks_usec()-uploading
		if result != OK:
			_cancel_job()
			_fail_record(id, "GPU upload admission failed", result)
			_start_next_job()
			return
		submitted+=bytes.size()
		record.profile["peak_pump_bytes"]=maxi(submitted,int(record.profile.get("peak_pump_bytes",0)))
		chunk["cursor"]=cursor+amount
		record["pending_upload"]=chunk if cursor+amount<int(chunk.count) else {}
		record.profile["upload_submissions"]=int(record.profile.get("upload_submissions",0))+1
		record.uploaded+=amount
		_batch_loaded+=amount
		var node:GaussianSplat=record.node.get_ref()
		# Cached chunks can be staged while source SHA is in flight. They must
		# remain invisible until the complete source has been verified.
		if config.loading_progressive_preview and not chunk.get("cached",false) and not composition_busy and is_instance_valid(node) and node.is_visible_in_tree():
			record["preview"]=true;_force_redraw=true
			rasterizer.update_instance_transform(record.instance_id,node.global_transform,true)
			if not record.profile.has("preview_scheduled"):
				record.profile["preview_scheduled"]=true
				RenderingServer.frame_post_draw.connect(_profile_preview_frame.bind(id,_generation),CONNECT_ONE_SHOT)
		splat_progress_counter[0] = _batch_loaded
	record.profile.peak_pump_us=maxi(record.profile.peak_pump_us,Time.get_ticks_usec()-pumping)
	var snapshot := _active_job.result()
	var denominator := maxi(_batch_total, _batch_loaded)
	splat_loading_progress.emit(float(_batch_loaded) / maxi(1, denominator), _batch_loaded, denominator)
	if loading_bar:
		loading_bar.update_progress(float(_batch_loaded) / maxi(1, denominator))
	var upload_error:=rasterizer.take_upload_error()
	if upload_error!=OK:
		_cancel_job();_fail_record(id,"GPU upload failed",upload_error);_start_next_job();return
	if not snapshot.done or not snapshot.empty or not record.get("pending_upload",{}).is_empty():
		return
	_active_job.join()
	rasterizer.release_import_scratch();_shadow_signature=0;_hybrid_signature=0
	_active_job = null
	_active_node_id = 0
	if not snapshot.error.is_empty() or snapshot.cancelled or int(record.uploaded) != int(record.count):
		_fail_record(id, snapshot.error if not snapshot.error.is_empty() else "Load cancelled or incomplete", ERR_FILE_CORRUPT)
	else:
		var flushing:=Time.get_ticks_usec()
		rasterizer._sync(func(): return OK)
		var final_upload_error:=rasterizer.take_upload_error()
		if final_upload_error!=OK:
			_fail_record(id,"GPU upload failed",final_upload_error);_start_next_job();return
		record.profile["render_thread_flush_us"]=Time.get_ticks_usec()-flushing
		record.profile.merge(snapshot.profile)
		record.profile["complete_us"]=Time.get_ticks_usec()-int(record.profile.started_us)
		record.profile["path"]=record.path;record.profile["splats"]=int(record.count)
		_load_profiles.append(record.profile)
		if _load_profiles.size()>16:_load_profiles.pop_front()
		load_profile_ready.emit(record.path,record.profile.duplicate(true))
		RenderingServer.frame_post_draw.connect(_profile_first_frame.bind(id,_generation),CONNECT_ONE_SHOT)
		record["prepared_reference"]=snapshot.prepared_reference
		record["runtime_spans"]=snapshot.runtime_spans
		if not snapshot.prepared_reference.is_empty():record["cache_lease"]=GSPreparedCache.hold(snapshot.prepared_reference)
		record.resource.aabb = snapshot.aabb
		record.resource.position_sum = snapshot.sum
		record.samples = snapshot.samples
		record["source_fingerprint"]=snapshot.source_fingerprint
		record.sum = snapshot.sum
		record.status = "loaded"
		var node = record.node.get_ref()
		node.splat_count = record.count
		node.buffer_offset = record.offset
		node.is_loaded = true
		record.transform = node.global_transform
		record.visible = node.is_visible_in_tree()
		rasterizer.update_instance_transform(record.instance_id, record.transform, record.visible)
		_batch_successes += 1
		if _replacement and not placement_active:_commit_replacement()
		node.loaded.emit()
		loading_completed.emit(record.path, record.count)
		var history := get_node_or_null("/root/HistoryManager")
		if history and not _replacement:
			history.add_file(record.path)
		model_registry_changed.emit()
	_start_next_job()

func _fail_record(id: int, message: String, code: int) -> void:
	_batch_failures += 1
	if _records.has(id):
		var record: Dictionary = _records[id]
		_release_record(record)
		record.status = "failed"
	_report_error(message, code)
	model_registry_changed.emit()

func _finish_batch() -> void:
	current_state = ViewerState.READY
	batch_finished.emit(_batch_successes, _batch_failures)
	if _replacement and _batch_failures>0:
		if loading_bar:loading_bar.set_visibility(false)
		if placement_active:cancel_model_placement()
		else:_rollback_replacement()
		return
	if _batch_failures == 0:
		all_splats_loading_completed.emit(total_splats_to_load)
	if loading_bar:
		loading_bar.set_visibility(false)
	if _initial_framing and total_splats_to_load > 0:
		recenter_camera()
		_initial_framing = false
	if auto_start_rendering:
		start_rendering()
	_last_activity = 0.0
	_apply_queued_configuration.call_deferred()

func _cancel_job() -> void:
	if _active_job:
		_active_job.cancel()
		_active_job.join()
	if rasterizer:rasterizer.release_import_scratch()
	_active_job = null
	_active_node_id = 0

func _release_record(record: Dictionary) -> void:
	if _atlas_migration: return # Old ownership is released atomically with the old atlas.
	if rasterizer and rasterizer.gpu_init_complete:
		if int(record.instance_id) > 0:
			rasterizer.update_instance_transform(record.instance_id, Transform3D.IDENTITY, false)
		if int(record.offset) >= 0:
			rasterizer.clear_splat_data(record.offset, int(record.count) * GSConstants.SPLAT_STRUCT_BYTES)
			rasterizer.allocator.free_block(record.offset, int(record.count) * GSConstants.SPLAT_STRUCT_BYTES)
	if int(record.instance_id) > 0 and not record.instance_id in _free_instance_ids:
		_free_instance_ids.append(record.instance_id)
	record.instance_id = 0
	record.offset = -1
	var node = record.node.get_ref()
	if is_instance_valid(node):
		node.is_loaded = false
		node.splat_count = 0
		node.buffer_offset = 0

func unregister_splat(node: GaussianSplat) -> void:
	var id := node.get_instance_id()
	if not _records.has(id):
		return
	if _active_node_id == id:
		_cancel_job()
	var record: Dictionary = _records[id]
	if is_instance_valid(record.node.get_ref()) and selected_model_ids.has(record.node.get_ref().model_id):
		var remaining:=selected_model_ids.duplicate()
		remaining.erase(record.node.get_ref().model_id)
		select_model_ids(remaining)
	_records.erase(id)
	_transform_undo.assign(_transform_undo.filter(func(edit):return not edit.before.has(node.model_id)))
	_transform_redo.assign(_transform_redo.filter(func(edit):return not edit.before.has(node.model_id)))
	_pending.erase(id)
	_release_record(record)
	model_registry_changed.emit()
	_last_activity = 0.0
	if not _clearing and not _active_job and current_state == ViewerState.LOADING:
		call_deferred("_start_next_job")

func _clear_scene_and_reset_atlas() -> void:
	if _composition_restoring:return
	cancel_asset_edits()
	stop_model_navigation()
	if placement_active:
		_clearing=true;cancel_model_placement();_clearing=false
	_discard_replacement()
	if composition_busy:
		_report_error("A scene save/open operation is in progress.",ERR_BUSY);return
	if _atlas_migration:
		_clear_after_migration = true
		return
	_clearing = true
	if _mesh_job:_mesh_job.cancel()
	for asset in _mesh_models.values():
		var mesh:Node=asset.get_ref()
		if is_instance_valid(mesh):mesh.queue_free()
	_mesh_models.clear();_asset_picks.clear()
	_apply_shadow_receivers({})
	_generation += 1
	_cancel_job()
	_pending.clear()
	var nodes: Array[Node] = []
	for record in _records.values():
		var node = record.node.get_ref()
		if is_instance_valid(node):
			nodes.append(node)
	_records.clear()
	select_model_id("")
	_transform_undo.clear();_transform_redo.clear()
	for node in nodes:
		node.is_loaded = false
		node.queue_free()
	if rasterizer:
		rasterizer.clear_gpu_memory()
	_free_instance_ids.clear()
	for i in range(config.memory_max_instances, 0, -1):
		_free_instance_ids.append(i)
	_initial_framing = true
	current_scene_mode = SceneMode.UNKNOWN
	splat_progress_counter[0] = 0
	current_state = ViewerState.READY
	_clearing = false
	model_registry_changed.emit()
	if event_bus:
		event_bus.emit_event(GSEventBus.EVENT_SCENE_CLEARED, {})
	if auto_start_rendering:
		start_rendering()

func _on_splat_node_changed(node: GaussianSplat) -> void:
	register_splat(node)

func _ensure_scene_splats_loaded() -> void:
	_discover_owned_splats(self)

func _process(delta: float) -> void:
	if _model_navigation:_model_navigation.pump()
	_pump_mesh_import()
	if not _ready_complete or _atlas_migration or _composition_restoring or not rasterizer or not rasterizer.gpu_init_complete:
		return
	_pump_job()
	if _composition_restoring:return
	if placement_active and not _composition_protecting:_placement.update()
	_prepare_transparency()
	_prepare_shadows()
	var changed := rasterizer.update_camera_matrices()
	var basis_changed := rasterizer.basis_override != _last_basis
	_last_basis = rasterizer.basis_override
	for id in _records.keys():
		var record: Dictionary = _records[id]
		var node = record.node.get_ref()
		if not is_instance_valid(node):
			if placement_active:_placement.invalidate_pick()
			_release_record(record)
			_records.erase(id)
			continue
		if record.status != "loaded":
			continue
		var effective: bool = node.is_visible_in_tree()
		if basis_changed or not record.transform.is_equal_approx(node.global_transform) or effective != record.visible:
			if placement_active and (basis_changed or node!=_placement.model):_placement.invalidate_pick()
			_asset_revision+=1
			record.transform = node.global_transform
			record.visible = effective
			rasterizer.update_instance_transform(record.instance_id, record.transform, effective)
			changed = true
			_force_redraw = true
	_last_activity = 0.0 if changed else _last_activity + delta
	_idle_elapsed += delta
	var due := _last_activity < config.pause_delay_seconds or _idle_elapsed >= 1.0 / config.paused_fps_limit
	var progressive:=false
	if config.loading_progressive_preview and is_loading() and not composition_busy:
		for record in _records.values():progressive=progressive or record.get("preview",false)
	var placement_loading:=placement_active and is_loading() and _placement.was_rendering and _placement.needs_gs_pick()
	rasterizer.rendering_enabled = not _composition_protecting and (((current_state == ViewerState.RENDERING or placement_loading or progressive) and due) or _force_redraw)
	if due:
		_idle_elapsed = 0.0
	rasterizer.selected_instance_id = _selected_instance_id()
	rasterizer.update_camera_matrices()
	_force_redraw = false
	if not _compositor:
		rasterizer.rasterize()
	frame_count += 1
	time_accumulator += delta

func _on_state_changed(previous: GSStateMachine.State, next: GSStateMachine.State) -> void:
	if (previous == ViewerState.RENDERING) != (next == ViewerState.RENDERING):
		render_state_changed.emit(next == ViewerState.RENDERING)

func start_rendering() -> void:
	if current_state == ViewerState.READY:
		current_state = ViewerState.RENDERING

func stop_rendering() -> void:
	if current_state == ViewerState.RENDERING:
		current_state = ViewerState.READY
	if rasterizer:
		rasterizer.rendering_enabled = false

func toggle_rendering() -> void:
	if is_rendering():
		stop_rendering()
	else:
		start_rendering()

func is_rendering() -> bool:
	return current_state == ViewerState.RENDERING

func is_loading() -> bool:
	return current_state == ViewerState.LOADING or _mesh_job!=null or _composition_protecting or _composition_restoring

func _invalidate_screen_queries()->void:
	_selection_pick_request=-1
	_asset_picks.clear()
	if _model_probe_request>=0:
		var pending:=_model_probe_request
		_model_probe_request=-1
		model_probe_completed.emit(pending,"",Vector3.INF)
	if rasterizer:rasterizer.cancel_pick()
	if placement_active:_placement.invalidate_pick()

func _set_render_scale(value:float)->Error:
	if not rasterizer or not rasterizer.gpu_init_complete:return ERR_UNAVAILABLE
	var previous:float=rasterizer.render_scale[0]
	rasterizer.render_scale[0]=value
	var result:=rasterizer.resize(get_viewport().size)
	if result!=OK:
		rasterizer.render_scale[0]=previous
		return result
	_invalidate_screen_queries()
	_update_hybrid_presentation()
	_force_redraw=true
	return OK

func set_performance_profile(index:int)->Error:
	if index<0 or index>=RenderPolicy.OPTIONS.size():return ERR_INVALID_PARAMETER
	if _atlas_migration or _applying_config or composition_busy or _closing:return ERR_BUSY
	if index==RenderPolicy.Profile.FIDELITY:
		var result:=_set_render_scale(config.default_render_scale)
		if result!=OK:return result
	performance.profile=index as RenderPolicy.Profile
	performance.reset()
	_force_redraw=true
	return OK

func _adapt_to_capacity(overflow:bool,pressure:float,source_id:int)->void:
	if not rasterizer or source_id!=rasterizer.get_instance_id() or _closing or _atlas_migration or _applying_config or _composition_protecting:return
	var current:float=rasterizer.render_scale[0]
	var blocked:=performance.limited
	var goal:=performance.sample(overflow,pressure,current,config.default_render_scale)
	if is_equal_approx(current,goal):
		if blocked!=performance.limited:performance_notice.emit(performance.describe(current,config.default_render_scale))
		return
	if _set_render_scale(goal)!=OK:
		performance.limited=true
		if not blocked:performance_notice.emit("GPU memory is tight · current resolution retained")
		return
	if overflow:performance.retries+=1
	performance_notice.emit(performance.describe(goal,config.default_render_scale))

func _on_viewport_resized() -> void:
	_invalidate_screen_queries()
	if rasterizer:
		var result := rasterizer.resize(get_viewport().size)
		if result == OK:
			_update_hybrid_presentation()
		if result != OK:
			_report_error("Viewport resize exceeds the total GPU budget; previous render size preserved", result)

func _attach_compositor(camera: Camera3D) -> void:
	if not is_instance_valid(camera):
		return
	_compositor = GSCompositorEffect.new()
	_compositor.rasterizer_ref = weakref(rasterizer)
	var compositor: Compositor = camera.compositor.duplicate() if camera.compositor else Compositor.new()
	var effects: Array[CompositorEffect] = compositor.compositor_effects.duplicate()
	effects.append(_compositor)
	compositor.compositor_effects = effects
	camera.compositor = compositor
	_compositor_camera = camera

func _detach_compositor() -> void:
	if is_instance_valid(_compositor_camera) and _compositor_camera.compositor:
		var effects: Array[CompositorEffect] = _compositor_camera.compositor.compositor_effects.duplicate()
		effects.erase(_compositor)
		_compositor_camera.compositor.compositor_effects = effects
	_compositor = null
	_compositor_camera = null

func _on_camera_switched(_previous: CameraInterface, next: CameraInterface) -> void:
	_detach_compositor()
	if rasterizer:
		rasterizer.camera = next
		_attach_compositor(next)

func set_camera(camera: CameraInterface) -> void:
	if camera_controller:
		camera_controller.set_camera(camera)

func get_camera() -> CameraInterface:
	return camera_controller.get_camera() if camera_controller else null

func set_camera_movement_enabled(enabled: bool) -> void:
	if camera_controller:
		camera_controller.set_movement_blocker("viewer_legacy", not enabled)

func set_camera_blocker(owner_id: StringName, blocked: bool) -> void:
	if camera_controller:
		camera_controller.set_movement_blocker(owner_id, blocked)

func reset_camera() -> void:
	recenter_camera()

func _world_transform(node: GaussianSplat) -> Transform3D:
	var transform: Transform3D = node.global_transform * Transform3D(config.source_basis(), Vector3.ZERO)
	if rasterizer:
		transform = Transform3D(rasterizer.basis_override.inverse(), Vector3.ZERO) * transform
		transform.origin *= float(rasterizer.model_scale[0])
		transform.basis = transform.basis.scaled(Vector3.ONE * float(rasterizer.model_scale[0]))
	return transform

func get_scene_bounds() -> AABB:
	var result := AABB()
	var first := true
	for record in _records.values():
		var node = record.node.get_ref()
		if record.status != "loaded" or not is_instance_valid(node) or not node.is_visible_in_tree():
			continue
		var bounds: AABB = _world_transform(node) * record.resource.aabb
		result = bounds if first else result.merge(bounds)
		first = false
	return result

func _auto_scene_mode(bounds:AABB)->SceneMode:
	return SceneMode.ENVIRONMENT_MODE if maxf(bounds.get_longest_axis_size(),0.1)>=environment_size_threshold else SceneMode.OBJECT_MODE

func recenter_camera(auto_mode: bool = true) -> void:
	var camera := get_camera()
	if not camera or total_splats_to_load == 0:
		return
	var bounds := get_scene_bounds()
	var size := maxf(bounds.get_longest_axis_size(), 0.1)
	if auto_mode: current_scene_mode = _auto_scene_mode(bounds)
	scene_mode_changed.emit(current_scene_mode, SceneMode.keys()[current_scene_mode])
	var center := bounds.get_center()
	if current_scene_mode == SceneMode.ENVIRONMENT_MODE:
		_position_environment_camera(_records.values(),bounds)
	else:
		var distance := maxf(1.0, size * 0.75 / tan(deg_to_rad(camera.fov * 0.5)))
		camera_controller.position_camera_at(center + Vector3(0.75, 0.5, 1).normalized() * distance, center)
	if event_bus:
		event_bus.emit_event(GSEventBus.EVENT_CAMERA_POSITIONED, {"position": camera.global_position, "mode": current_scene_mode})

func _position_environment_camera(records:Array,bounds:AABB)->void:
	var population:=0
	for record in records:
		var node=record.node.get_ref()
		if record.status=="loaded" and is_instance_valid(node) and node.is_visible_in_tree():population+=int(record.count)
	var ys: Array = []
	var sum := Vector3.ZERO
	var total_weight := 0.0
	for record in records:
		var node = record.node.get_ref()
		if record.status != "loaded" or not is_instance_valid(node) or not node.is_visible_in_tree() or record.samples.is_empty(): continue
		var transform := _world_transform(node)
		var take := mini(record.samples.size(), maxi(1, int(40000.0 * record.count / maxf(population,1.0))))
		var weight := float(record.count) / take
		for i in range(take):
			var point: Vector3 = transform * record.samples[int(i * float(record.samples.size()) / take)]
			ys.append([point.y, weight])
			sum += point * weight
			total_weight += weight
	ys.sort_custom(func(a, b): return a[0] < b[0])
	var floor := bounds.position.y
	var cumulative := 0.0
	for sample in ys:
		cumulative += sample[1]
		if cumulative >= total_weight * 0.1:
			floor = sample[0]
			break
	var nexus := sum / total_weight if total_weight > 0 else bounds.get_center()
	var position := Vector3(nexus.x, floor + GSConstants.STANDARD_EYE_HEIGHT_M, nexus.z)
	camera_controller.position_camera_at(position, position + Vector3.FORWARD)
	_force_redraw=true

func set_scene_mode(mode: SceneMode, reposition_camera: bool = true) -> void:
	current_scene_mode = mode
	scene_mode_changed.emit(mode, SceneMode.keys()[mode])
	if reposition_camera:
		recenter_camera(false)

func _unhandled_input(event: InputEvent) -> void:
	if placement_active:
		if event is InputEventMouseMotion:_placement.set_cursor(event.position)
		elif event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT:
			_placement.set_cursor(event.position)
			if event.pressed:_placement_left_press=event.position
			elif _placement_left_press.is_finite() and _placement_left_press.distance_to(event.position)<5:request_model_placement()
			if not event.pressed:_placement_left_press=Vector2.INF
			get_viewport().set_input_as_handled()
		elif event is InputEventKey and event.pressed and not event.echo:
			if event.keycode==KEY_ESCAPE:cancel_model_placement();get_viewport().set_input_as_handled()
			elif event.keycode in [KEY_ENTER,KEY_KP_ENTER]:request_model_placement();get_viewport().set_input_as_handled()
		return
	# Drag/Drive/placement and native popup cancellation consume Escape first.
	# Idle deselection stays with the existing selection owner and never edits poses.
	if event is InputEventKey and event.pressed and not event.echo and event.keycode==KEY_ESCAPE:
		var focus:=get_viewport().gui_get_focus_owner()
		if focus is LineEdit or focus is TextEdit or composition_busy or _atlas_migration or Input.mouse_mode==Input.MOUSE_MODE_CAPTURED:return
		if camera_controller and camera_controller.is_movement_blocked_by_others("godot_ui"):return
		if not selected_model_ids.is_empty() or _selection_pick_request>=0:
			_selection_pick_request=-1;_left_press=Vector2.INF
			select_model_ids([])
			get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("toggle_load_zone"):
		show_load_zone = not show_load_zone
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_left_press=event.position
			_selection_additive=event.ctrl_pressed or event.meta_pressed
			return
		var input_scale:Vector2=Vector2(get_viewport().size)/get_viewport().get_visible_rect().size
		var clicked:bool=_left_press.is_finite() and ((_left_press-event.position)*input_scale).length()<5
		_left_press=Vector2.INF
		if clicked and not is_loading() and not _atlas_migration and rasterizer and camera_controller and not camera_controller.is_movement_blocked():
			cancel_model_probe(_model_probe_request)
			_request_serial += 1
			_selection_pick_request=_request_serial
			_queue_asset_pick(event.position*input_scale,_request_serial)
			_last_activity = 0.0

func _on_model_pick_completed(request_id:int,instance_id:int,position:Vector3)->void:
	if _asset_picks.has(request_id):
		var pick:Dictionary=_asset_picks[request_id];pick.gpu_done=true;pick.instance=instance_id;pick.gs_position=position
		_finish_asset_pick(request_id);return
	# Only a pending request can change focus or selection. The lower-level
	# pick_completed signal stays available to independent renderer clients.
	if request_id==_placement_pick_id:
		_placement_pick_id=-1
		if placement_active:_placement.accept_pick(request_id,instance_id,position)

func preload_file(path: String) -> void:
	if preloader:
		preloader.preload_file(path)

func get_model_snapshot() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for record in _records.values():
		var node = record.node.get_ref()
		if not is_instance_valid(node):
			continue
		var transform: Transform3D = node.global_transform
		result.append({"model_id": node.model_id, "transform": _world_transform(node), "name": str(node.name), "file": record.path.get_file(), "file_path": record.path, "status": record.status, "visible": node.is_visible_in_tree(), "position": [transform.origin.x, transform.origin.y, transform.origin.z], "rotation_degrees": [node.global_rotation_degrees.x, node.global_rotation_degrees.y, node.global_rotation_degrees.z], "scale": [transform.basis.get_scale().x, transform.basis.get_scale().y, transform.basis.get_scale().z], "splat_count": record.count, "instance_id": record.instance_id, "buffer_offset_bytes": record.offset, "bounds": record.resource.aabb})
	return result

func get_stats() -> Dictionary:
	var result := {"viewer_state": ViewerState.keys()[current_state], "is_loading": is_loading(), "is_rendering": is_rendering(), "loaded_file": "%d models" % _count_loaded_models(), "fps": Engine.get_frames_per_second(), "frame_count": frame_count, "total_splats": total_splats_to_load, "splats_loaded": total_splats_to_load, "scene_mode": SceneMode.keys()[current_scene_mode]}
	var residency:=get_loading_state()
	result["splats_loaded"]=residency.complete_splats;result["resident_splats"]=residency.resident_splats
	if rasterizer:
		result.merge(rasterizer.get_stats(), true)
	if camera_controller:
		result["camera"] = camera_controller.get_camera_state()
	return result

func _count_loaded_models() -> int:
	var count := 0
	for record in _records.values():
		if record.status == "loaded":
			count += 1
	return count

func reset_stats() -> void:
	frame_count = 0
	time_accumulator = 0.0

func _report_error(message: String, code: int, fatal: bool = false) -> void:
	last_error = message
	if fatal:
		current_state = ViewerState.ERROR
	push_warning("[GSViewer] " + message)
	error_occurred.emit(message, code)

func _handle_error(message: String, code: int) -> void:
	_report_error(message, code)

func _create_default_camera_system() -> void:
	camera_controller = CameraController.new()
	camera_controller.name = "AutoCameraController"
	var camera := FreeLookCamera.new()
	camera.name = "FreeLookCamera"
	var target := Node3D.new()
	target.name = "Target"
	target.top_level = true
	camera.add_child(target)
	var cursor := MeshInstance3D.new()
	cursor.name = "Cursor"
	cursor.top_level = true
	var mesh := CapsuleMesh.new()
	mesh.radius = 0.025
	mesh.height = 0.05
	cursor.mesh = mesh
	var material := StandardMaterial3D.new()
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color(1, 0.8, 0.2, 0)
	cursor.set_surface_override_material(0, material)
	cursor.set_script(load("res://modules/gaussian_splatting/cameras/cursor.gd"))
	camera.add_child(cursor)
	var timer := Timer.new()
	timer.name = "OrbitSwapTimer"
	timer.one_shot = true
	timer.wait_time = 0.135
	camera.add_child(timer)
	camera_controller.add_child(camera)
	add_child(camera_controller)
	camera_controller.set_camera(camera)

func _exit_tree() -> void:
	_closing=true
	if _mesh_edit_guard:_mesh_edit_guard.clear();_mesh_edit_guard=null
	if _model_navigation:_model_navigation.stop(false);_model_navigation=null
	if _mesh_job:
		var job:=_mesh_job;_mesh_job=null;job.drain()
		# Complete nested awaiters while their Node owner is still valid. Waiting on
		# process_frame after owner destruction would orphan placement/composition state.
		job.completed.emit({"error":"Mesh import cancelled.","code":ERR_SKIP})
	_asset_picks.clear()
	_placement=null
	if _replacement and _replacement.disk:_replacement.disk.dispose()
	_replacement=null
	if _composition:_composition.cancel()
	_apply_shadow_receivers({})
	for node in _hybrid_nodes:
		if is_instance_valid(node):node.set_integrated(false)
	if _atlas_migration: _atlas_migration.cancelled = true
	_ready_complete = false
	_clearing = true
	_cancel_job()
	_detach_compositor()
	if rasterizer:
		rasterizer.cleanup()
	rasterizer = null
	remove_from_group("gaussian_splat_viewers")


func get_selected_model() -> GaussianSplat:
	for record in _records.values():
		var node = record.node.get_ref()
		if is_instance_valid(node) and node.model_id == selected_model_id and record.status == "loaded": return node
	return null

func select_model_id(model_id: String) -> bool:
	return select_model_ids([] if model_id.is_empty() else [model_id])

func select_model_ids(model_ids: Array) -> bool:
	var next: Array[String] = []
	for value in model_ids:
		var model_id := str(value)
		if next.has(model_id): continue
		var valid := get_asset_by_id(model_id)!=null
		for record in _records.values():
			var node = record.node.get_ref()
			if is_instance_valid(node) and node.model_id == model_id and record.status == "loaded": valid = true
		if not valid: return false
		next.append(model_id)
	if next == selected_model_ids: return true
	cancel_asset_edits()
	stop_model_navigation()
	selected_model_ids = next
	selected_model_id = next.back() if not next.is_empty() else ""
	_force_redraw = true
	_last_activity = 0.0
	selection_changed.emit(selected_model_id)
	multi_selection_changed.emit(selected_model_ids.duplicate())
	return true

func toggle_model_selection(model_id: String) -> bool:
	var next := selected_model_ids.duplicate()
	if next.has(model_id): next.erase(model_id)
	else: next.append(model_id)
	return select_model_ids(next)

func get_selected_models() -> Array[GaussianSplat]:
	var result: Array[GaussianSplat] = []
	for record in _records.values():
		var node = record.node.get_ref()
		if is_instance_valid(node) and selected_model_ids.has(node.model_id) and record.status == "loaded": result.append(node)
	return result

func commit_transform_edit(before: Dictionary, after: Dictionary) -> void:
	if before == after or before.is_empty(): return
	_transform_undo.append({"before":before.duplicate(),"after":after.duplicate()})
	if _transform_undo.size()>100: _transform_undo.pop_front()
	_transform_redo.clear()

func undo_transform(redo: bool = false) -> bool:
	stop_model_navigation()
	if _atlas_migration or is_loading() or composition_busy or placement_active or not _pending_asset_edit.is_empty(): return false
	var source := _transform_redo if redo else _transform_undo
	if source.is_empty(): return false
	var edit: Dictionary = source.back()
	var values: Dictionary = edit.after if redo else edit.before
	var nodes := {}
	for node in managed_assets:nodes[node.model_id]=node
	for id in values:
		if not nodes.has(id) or nodes[id].transform_locked:return false
	for id in values: nodes[id].global_transform = values[id]
	source.pop_back()
	if redo: _transform_undo.append(edit)
	else: _transform_redo.append(edit)
	return true

func _selected_instance_id() -> int:
	var node := get_selected_model()
	return int(_records[node.get_instance_id()].instance_id) if node else 0

func _apply_queued_configuration() -> void:
	if not _queued_configuration or _applying_config or is_loading() or not _ready_complete: return
	var queued := _queued_configuration
	_queued_configuration = null
	config = queued
	_apply_config()

func _connect_renderer_signals() -> void:
	performance.reset()
	rasterizer.capacity_sampled.connect(_adapt_to_capacity.bind(rasterizer.get_instance_id()))
	rasterizer.model_pick_completed.connect(_on_model_pick_completed)
	rasterizer.frame_failed.connect(func(message, code):
		stop_rendering()
		_report_error(message, code)
	)


func _migrate_atlas(requested: GaussianSplattingConfig) -> Error:
	var plan := GaussianSplattingRasterizer.memory_plan(requested, (Vector2(get_viewport().size) * requested.default_render_scale).ceil())
	var count := 0
	var instances := 0
	for record in _records.values():
		if record.status == "loaded" and is_instance_valid(record.node.get_ref()):
			count += int(record.count)
			instances += 1
	if plan.has("error") or int(plan.get("splats",0)) < count or requested.memory_max_instances < instances: return ERR_OUT_OF_MEMORY
	var old := rasterizer
	var previous := _applied_config.duplicate(true)
	old.rendering_enabled = false
	old.update_camera_matrices()
	_atlas_migration = GSAtlasMigration.new()
	_atlas_migration.progress_changed.connect(func(fraction):configuration_migration_progress.emit(fraction))
	_apply_shadow_receivers({})
	configuration_migration_changed.emit(true)
	set_camera_blocker("atlas_migration", true)
	# The frame remains visible while only the atlas owner changes. No model is re-read from disk.
	var frozen := render_texture.get_image()
	var result: Error = ERR_FILE_CANT_READ
	if frozen:
		rendered_material.set_shader_parameter("render_texture", ImageTexture.create_from_image(frozen))
		result = await _atlas_migration.checkpoint(old, _records, get_tree())
	var restored := {}
	var replacement: GaussianSplattingRasterizer
	if result == OK:
		_detach_compositor()
		old.cleanup()
		replacement = _make_migration_renderer(requested)
		replacement.compute_shader_path = compute_shader_directory
		replacement.basis_override = old.basis_override
		result = replacement.init_gpu()
		if result == OK:
			restored = await _atlas_migration.restore(replacement, _records, get_tree(), true)
			result = restored.get("error", OK)
		if result != OK:
			replacement.cleanup()
			replacement = _make_migration_renderer(previous)
			replacement.compute_shader_path = compute_shader_directory
			replacement.basis_override = old.basis_override
			var rollback := replacement.init_gpu()
			if rollback == OK:
				restored = await _atlas_migration.restore(replacement, _records, get_tree(), false)
				rollback = restored.get("error", OK)
			if rollback != OK:
				_report_error("Atlas recovery failed; checkpoint retained at " + ProjectSettings.globalize_path(_atlas_migration.path), rollback, true)
				_atlas_migration.path = "" # Retain recovery evidence instead of deleting source data.
				restored = {}
	if replacement and not restored.is_empty() and not restored.has("error"):
		rasterizer = replacement
		render_texture = replacement.render_texture
		_connect_renderer_signals()
		_free_instance_ids.clear()
		var used := {}
		for record_id in _records.keys():
			var record: Dictionary = _records[record_id]
			var node = record.node.get_ref()
			if not is_instance_valid(node):
				_records.erase(record_id)
				continue
			if not restored.mapping.has(node.model_id): continue
			var destination: Dictionary = restored.mapping[node.model_id]
			record.offset = destination.offset
			record.instance_id = destination.instance_id
			node.buffer_offset = destination.offset
			record.transform = node.global_transform
			record.visible = node.is_visible_in_tree()
			used[int(destination.instance_id)] = true
			rasterizer.update_instance_transform(record.instance_id, record.transform, record.visible)
		for id in range(rasterizer.config.memory_max_instances,0,-1):
			if not used.has(id): _free_instance_ids.append(id)
		_attach_compositor(get_camera())
		rendered_material.set_shader_parameter("render_texture", render_texture)
		rendered_material.set_shader_parameter("integrated_frame",false)
		_force_redraw = true
	elif old.gpu_init_complete:
		rendered_material.set_shader_parameter("render_texture", render_texture)
	_atlas_migration.dispose()
	_atlas_migration = null
	set_camera_blocker("atlas_migration", false)
	configuration_migration_changed.emit(false)
	model_registry_changed.emit()
	for reference in _deferred_registration:
		var node = reference.get_ref()
		if is_instance_valid(node): register_splat.call_deferred(node)
	_deferred_registration.clear()
	if _clear_after_migration:
		_clear_after_migration = false
		_clear_scene_and_reset_atlas.call_deferred()
	return result

func _make_migration_renderer(settings: GaussianSplattingConfig) -> GaussianSplattingRasterizer:
	return GaussianSplattingRasterizer.new(get_viewport().size,Texture2DRD.new(),get_camera(),settings)

func set_color_comparison(original:bool)->void:
	_color_comparison=original
	if is_instance_valid(rendered_material):_update_color_uniforms()

func _only_color_changed()->bool:
	if not _applied_config:return false
	for property in config.get_property_list():
		var field:String=property.name
		if (int(property.usage)&PROPERTY_USAGE_STORAGE)==0 or field in GaussianSplattingConfig.COLOR_FIELDS or field=="color_settings_edited":continue
		if config.get(field)!=_applied_config.get(field):return false
	return true

func _update_color_uniforms()->void:
	var settings:Dictionary=GSColorSettings.profile("Natural") if _color_comparison else GSColorSettings.snapshot(config)
	for field in settings:rendered_material.set_shader_parameter(field.trim_prefix("post_"),settings[field])
	_force_redraw=true

func get_model_world_bounds(node:GaussianSplat)->AABB:
	if not is_instance_valid(node) or not _records.has(node.get_instance_id()):return AABB()
	return _world_transform(node)*_records[node.get_instance_id()].resource.aabb

func get_model_edit_transform(node:GaussianSplat)->Transform3D:
	return _world_transform(node)*Transform3D(config.source_basis().inverse(),Vector3.ZERO)

func set_model_edit_transform(node:GaussianSplat,value:Transform3D)->void:
	if not is_instance_valid(node) or not node.is_loaded or _atlas_migration:return
	var frame:=get_model_edit_transform(node)*node.global_transform.affine_inverse()
	node.global_transform=frame.affine_inverse()*value

func get_asset_by_id(id:String)->Node3D:
	for node in managed_assets:
		if node.model_id==id and node.is_loaded:return node
	return null
func mesh_changed()->void:
	_asset_revision+=1;_force_redraw=true;_last_activity=0.0
func get_selected_asset()->Node3D:return get_asset_by_id(selected_model_id)
func has_native_environment()->bool:
	for ref in _mesh_models.values():
		var mesh:GSSceneMesh=ref.get_ref()
		if is_instance_valid(mesh) and mesh.is_loaded and mesh.is_visible_in_tree() and resolve_import_kind(mesh)==GaussianSplat.ImportKind.ENVIRONMENT:return true
	return false
func get_selected_assets()->Array[Node3D]:
	var result:Array[Node3D]=[]
	for id in selected_model_ids:
		var node:=get_asset_by_id(id)
		if node:result.append(node)
	return result
func get_asset_world_bounds(node:Node3D)->AABB:
	if node is GaussianSplat:return get_model_world_bounds(node)
	if node is GSSceneMesh:return node.global_transform*node.bounds_local
	return AABB()
func get_asset_edit_transform(node:Node3D)->Transform3D:
	return get_model_edit_transform(node) if node is GaussianSplat else node.global_transform
func set_asset_edit_transform(node:Node3D,value:Transform3D)->void:
	if not is_instance_valid(node) or not value.is_finite() or not node.is_loaded or _atlas_migration:return
	if node is GaussianSplat:set_model_edit_transform(node,value)
	elif node is GSSceneMesh:node.global_transform=value
func set_mesh_edit_shape_quality(value:int)->void:
	if value not in [GSMeshMotionJob.Quality.FAST,GSMeshMotionJob.Quality.DETAILED] or value==mesh_edit_shape_quality:return
	cancel_asset_edits();mesh_edit_shape_quality=value as GSMeshMotionJob.Quality
func prepare_asset_edits(ids:Array)->bool:
	if not mesh_edit_collisions_enabled:return true
	var native:=false
	for id in ids:
		var node:=get_asset_by_id(id)
		if node is GSSceneMesh and resolve_import_kind(node)!=GaussianSplat.ImportKind.ENVIRONMENT:native=true
	if not native:return true
	if not _mesh_edit_guard:_mesh_edit_guard=GSMeshEditGuard.new(self)
	return _mesh_edit_guard.prepare(ids)
func apply_asset_edits(poses:Dictionary,node_space:bool=false)->bool:
	return request_asset_edits(poses,node_space) in [EditResult.APPLIED,EditResult.CONSTRAINED]

func request_asset_edits(poses:Dictionary,node_space:bool=false)->EditResult:
	if poses.is_empty() or _closing or _atlas_migration or composition_busy or placement_active or model_navigation_active:return EditResult.REFUSED
	for id in poses:
		if not id is String:return EditResult.REFUSED
		var node:=get_asset_by_id(id)
		if not node or node.transform_locked or not poses[id] is Transform3D or not poses[id].is_finite() or not is_finite(poses[id].basis.determinant()) or absf(poses[id].basis.determinant())<1.0e-18:return EditResult.REFUSED
		if node is GSSceneMesh and mesh_edit_collisions_enabled and resolve_import_kind(node)!=GaussianSplat.ImportKind.ENVIRONMENT and (node.has_deformation or node.motion_error!=OK):
			composition_progress.emit("Solid edits need rigid mesh geometry. Turn Solid off for this asset.")
			return EditResult.REFUSED
	if not prepare_asset_edits(poses.keys()):return EditResult.PENDING
	var native:=false
	for id in poses:
		var node:=get_asset_by_id(id)
		if node is GSSceneMesh and resolve_import_kind(node)!=GaussianSplat.ImportKind.ENVIRONMENT:native=true
	if mesh_edit_collisions_enabled and native and not Engine.is_in_physics_frame():
		if _completed_asset_edit.get("poses",{})==poses and _completed_asset_edit.get("node_space")==node_space:
			var completed:EditResult=_completed_asset_edit.result
			_completed_asset_edit={}
			return completed
		_completed_asset_edit={}
		_pending_asset_edit={"poses":poses.duplicate(),"node_space":node_space}
		return EditResult.PENDING
	var fraction:=1.0
	if mesh_edit_collisions_enabled and native and _mesh_edit_guard:
		camera_controller.set_model_camera_collision(true)
		fraction=_mesh_edit_guard.fraction(poses)
		camera_controller.set_model_camera_collision(false)
		if fraction<1.0 and poses.size()>1:
			# Keep a group's relative pose intact: accept or reject a colliding
			# rotation/scale step rather than shrinking member-origin chords.
			for id in poses:
				if not get_asset_edit_transform(get_asset_by_id(id)).basis.is_equal_approx(poses[id].basis):fraction=0.0;break
	for id in poses:
		var node:=get_asset_by_id(id)
		var current:Transform3D=node.global_transform if node_space else get_asset_edit_transform(node)
		var pose:Transform3D=GSMeshEditGuard.blend(current,poses[id],fraction)
		if node_space:node.global_transform=pose
		else:set_asset_edit_transform(node,pose)
	if fraction<0.99999:
		composition_progress.emit("Solid contact · move along the surface. Turn Solid off for intentional overlaps.")
		return EditResult.CONSTRAINED
	return EditResult.APPLIED
func cancel_asset_edits()->void:
	_pending_asset_edit.clear();_completed_asset_edit.clear()
func get_asset_snapshot()->Array[Dictionary]:
	var result:=get_model_snapshot()
	for item in result:item["asset_type"]="splat"
	for ref in _mesh_models.values():
		var node:GSSceneMesh=ref.get_ref()
		if not is_instance_valid(node):continue
		var pose:Transform3D=node.global_transform
		result.append({"model_id":node.model_id,"transform":pose,"name":str(node.name),"file":node.file_path.get_file(),"file_path":node.file_path,"status":"loaded" if node.is_loaded else "loading","visible":node.is_visible_in_tree(),"position":[pose.origin.x,pose.origin.y,pose.origin.z],"rotation_degrees":[node.global_rotation_degrees.x,node.global_rotation_degrees.y,node.global_rotation_degrees.z],"scale":[node.scale.x,node.scale.y,node.scale.z],"splat_count":0,"vertex_count":node.vertex_count,"instance_id":0,"buffer_offset_bytes":0,"bounds":node.bounds_local,"asset_type":"mesh","transparent_surfaces":node.transparent_surfaces})
	return result
func unregister_mesh(node:GSSceneMesh)->void:
	if _mesh_edit_guard:_mesh_edit_guard.remove_model(node)
	if not _mesh_models.has(node.get_instance_id()):return
	_mesh_models.erase(node.get_instance_id())
	var remaining:=selected_model_ids.duplicate();remaining.erase(node.model_id);select_model_ids(remaining)
	_transform_undo.assign(_transform_undo.filter(func(edit):return not edit.before.has(node.model_id)))
	_transform_redo.assign(_transform_redo.filter(func(edit):return not edit.before.has(node.model_id)))
	_asset_picks.clear();_force_redraw=true;model_registry_changed.emit()
func stage_mesh_asset(path:String)->Dictionary:
	if _mesh_job:return {"error":"Another mesh import is still finishing.","code":ERR_BUSY}
	var job:=GSSceneImportJob.new();_mesh_job=job
	var error:=job.start(path)
	if error!=OK:_mesh_job=null;return {"error":"Cannot start mesh reader.","code":error}
	var result:Dictionary=await job.completed
	if result.has("error"):return result
	var node:=GSSceneMesh.new();node.file_path=path;node.name=path.get_file().get_basename().validate_node_name()
	error=node.initialize(result.root,result.fingerprints)
	if error!=OK:node.free();return {"error":"The file contains no usable mesh geometry.","code":error}
	return {"asset":node}
func _pump_mesh_import()->void:
	if not _mesh_job or not _mesh_job.is_done():return
	var job:=_mesh_job;_mesh_job=null
	job.completed.emit(job.finish())
func adopt_mesh(node:GSSceneMesh,pose:Transform3D=Transform3D.IDENTITY)->void:
	for existing in managed_assets:
		if existing!=node and existing.model_id==node.model_id:node.model_id=Crypto.new().generate_random_bytes(16).hex_encode()
	node.assign_viewer(self);node.transform=global_transform.affine_inverse()*pose
	_mesh_models[node.get_instance_id()]=weakref(node)
	if node.get_parent()!=self:add_child(node)
	node._sync_collisions()
	model_registry_changed.emit();_force_redraw=true
func load_mesh_from_path(path:String,replace_scene:bool=false,kind:int=GaussianSplat.ImportKind.AUTO)->GSSceneMesh:
	if placement_active or composition_busy or is_loading() or _atlas_migration or _applying_config:_report_error("Finish the current scene operation first.",ERR_BUSY);return null
	var empty:=managed_assets.is_empty()
	var result:=await stage_mesh_asset(path)
	if result.has("error"):
		if result.get("code")!=ERR_SKIP:_report_error(result.error,result.get("code",FAILED))
		return null
	var node:GSSceneMesh=result.asset;node.import_kind=kind as GaussianSplat.ImportKind
	if replace_scene:_clear_scene_and_reset_atlas()
	adopt_mesh(node);node.show();_initial_framing=false;_initialize_mesh_lighting()
	if empty or replace_scene:
		if not enter_environment(node):_frame_asset_bounds([node.model_id])
	start_rendering()
	var history:=get_node_or_null("/root/HistoryManager")
	if history:history.add_file(path)
	return node
func _initialize_mesh_lighting()->void:
	if _mesh_models.size()==1 and atmosphere.editable() and not atmosphere.dirty() and GSSkySettings.soft_mesh_lighting(atmosphere.sky,true):
		composition_progress.emit("Mesh ready · soft sky fill applied. Lighting > Sky & time adjusts it.")
func _begin_mesh_placement(path:String,point:Vector2,kind:int,replace_scene:bool)->Error:
	var check:=GSSceneImportJob.source_files(path)
	if check.has("error"):_report_error(check.error,check.get("code",FAILED));return check.get("code",FAILED)
	var node:=GSSceneMesh.new();node.file_path=path;node.import_kind=kind as GaussianSplat.ImportKind;node.name=path.get_file().get_basename().validate_node_name();node.preview(true);node.hide()
	var session:=GSPlacementSession.new(self);session.model=node;session.previous_initial_framing=_initial_framing;session.was_rendering=is_rendering()
	_initial_framing=false
	_mesh_models[node.get_instance_id()]=weakref(node);node.assign_viewer(self);add_child(node)
	var rectangle:=get_viewport().get_visible_rect();session.set_cursor(point if point.is_finite() and rectangle.has_point(point) else rectangle.get_center())
	_placement=session;placement_changed.emit(true);model_registry_changed.emit()
	_selection_pick_request=-1;_asset_picks.clear();rasterizer.cancel_pick()
	_finish_mesh_import.call_deferred(path,session,replace_scene)
	return OK
func _finish_mesh_import(path:String,session:GSPlacementSession,replace_scene:bool)->void:
	if _placement!=session:return
	var result:=await stage_mesh_asset(path)
	if not is_instance_valid(self) or _closing:
		if result.has("asset"):result.asset.free()
		return
	if _placement!=session or not is_instance_valid(session.model):
		if result.has("asset"):result.asset.free()
		return
	if result.has("error"):
		cancel_model_placement()
		if result.get("code")!=ERR_SKIP:_report_error(result.error,result.get("code",FAILED))
		return
	var placeholder:GSSceneMesh=session.model
	var node:GSSceneMesh=result.asset
	node.import_kind=placeholder.import_kind;node.preview(true);node.hide()
	_mesh_models.erase(placeholder.get_instance_id());placeholder.queue_free()
	session.model=node
	if replace_scene:
		_replacement=GSComposition.SceneBackup.new(self)
		_replacement.initial=session.previous_initial_framing
		_replacement.pending=node
		_replacement.park(self)
	adopt_mesh(node)
	var history:=get_node_or_null("/root/HistoryManager")
	if history and not _replacement:history.add_file(path)

func _queue_asset_pick(point:Vector2,id:int)->void:
	_asset_picks.clear()
	var camera:=get_camera()
	var pixel:=point*get_viewport().get_visible_rect().size/Vector2(get_viewport().size)
	var has_gs:=total_splats_to_load>0
	_asset_picks[id]={"point":point,"mesh_done":_mesh_models.is_empty(),"mesh":"","mesh_position":Vector3.INF,
		"gpu_done":not has_gs,"instance":0,"gs_position":Vector3.INF,"camera":camera.get_instance_id(),
		"origin":camera.project_ray_origin(pixel),"ray":camera.project_ray_normal(pixel),
		"pose":camera.global_transform,"lens":_asset_pick_lens(),"viewport":get_viewport().size,
		"generation":_generation,"revision":_asset_revision}
	if has_gs:rasterizer.request_pick(point,id)
	elif _mesh_models.is_empty():_finish_asset_pick.call_deferred(id)
func _asset_pick_lens()->Array:
	var camera:=get_camera()
	return [camera.projection,camera.fov,camera.size,camera.near,camera.far,camera.frustum_offset,camera.h_offset,camera.v_offset]
func _finish_asset_pick(id:int)->void:
	if not _asset_picks.has(id):return
	var pick:Dictionary=_asset_picks[id]
	if not pick.mesh_done or not pick.gpu_done:return
	_asset_picks.erase(id)

	var camera:=get_camera()
	if pick.instance<0 or not camera or camera.get_instance_id()!=pick.camera or pick.generation!=_generation or pick.revision!=_asset_revision or pick.viewport!=get_viewport().size or pick.lens!=_asset_pick_lens() or not camera.global_transform.is_equal_approx(pick.pose):
		if id==_selection_pick_request:_selection_pick_request=-1
		if id==_model_probe_request:_model_probe_request=-1;model_probe_completed.emit(id,"",Vector3.INF)
		return
	var identity:String=pick.mesh;var point:Vector3=pick.mesh_position
	var origin:Vector3=pick.origin
	var direction:Vector3=pick.ray
	for record in _records.values():
		var node:GaussianSplat=record.node.get_ref()
		if is_instance_valid(node) and node.is_visible_in_tree() and record.status=="loaded" and record.instance_id==pick.instance and pick.gs_position.is_finite():
			var depth:=direction.dot(pick.gs_position-origin)
			if depth>=0 and (identity.is_empty() or depth<direction.dot(point-origin)):identity=node.model_id;point=pick.gs_position
	if id==_model_probe_request:
		_model_probe_request=-1;model_probe_completed.emit(id,identity,point);return
	if id!=_selection_pick_request:return
	_selection_pick_request=-1
	if identity.is_empty():select_model_id("");return
	if _selection_additive:toggle_model_selection(identity)
	else:select_model_id(identity)
	model_clicked.emit(identity,point)
	if _mesh_models.is_empty():
		splat_clicked.emit(point)
		camera_controller.focus_on_position(point)

func frame_models(ids:Array)->bool:
	if ids.size()==1:
		for candidate in managed_assets:
			if candidate.model_id==ids[0] and enter_environment(candidate):return true
	return _frame_asset_bounds(ids)
func _frame_asset_bounds(ids:Array)->bool:
	var bounds:=AABB()
	var found:=false
	for model in managed_assets:
		if not is_instance_valid(model) or not model.is_loaded or not model.is_visible_in_tree():continue
		if not ids.is_empty() and not ids.has(model.model_id):continue
		var box:=get_asset_world_bounds(model)
		bounds=bounds.merge(box) if found else box
		found=true
	if not found or not get_camera():return false
	stop_model_navigation()
	var extent:=maxf(bounds.size.length()*0.5,0.1)
	var distance:=extent/maxf(0.1,sin(deg_to_rad(get_camera().fov*0.5)))*1.15
	var center:=bounds.get_center()
	camera_controller.position_camera_at(center+Vector3(0.75,0.5,1).normalized()*distance,center)
	return true

func _prepare_transparency() -> void:
	var draws: Array[Dictionary]=[]
	var current: Array[GSAlphaMesh3D]=[]
	for candidate in get_tree().get_nodes_in_group("gs_alpha_meshes"):
		var node:=candidate as GSAlphaMesh3D
		if not node or node.get_world_3d()!=get_world_3d():continue
		var batch:=node.capture()
		if not batch.is_empty():draws.append_array(batch);current.append(node)
	var identity:Array=[]
	for draw in draws:identity.append([draw.key,draw.transform,draw.color,draw.texture,draw.cull])
	var signature:=hash([identity,GSColorSettings.snapshot(config),_color_comparison,rasterizer.texture_size,rasterizer.get_instance_id()])
	if signature==_hybrid_signature:
		_update_hybrid_presentation();return
	_hybrid_signature=signature
	var settings:GaussianSplattingConfig=config
	if _color_comparison:
		settings=GaussianSplattingConfig.create_default()
		GSColorSettings.apply(settings,GSColorSettings.profile("Natural"))
	var tint_color:=settings.post_tint.srgb_to_linear()
	var grade:=PackedFloat32Array([settings.post_exposure,settings.post_contrast,settings.post_saturation,settings.post_temperature,settings.post_black_point,settings.post_white_point,settings.post_sharpness,0,tint_color.r,tint_color.g,tint_color.b,0]).to_byte_array()
	var result:=rasterizer.prepare_transparency(draws,grade)
	for node in _hybrid_nodes:
		if is_instance_valid(node):node.set_integrated(false)
	_hybrid_nodes=current
	_update_hybrid_presentation()
	if result!=OK and _hybrid_error!=str(result):
		_hybrid_error=str(result);_report_error("Transparent integration could not fit or initialize; ordinary mesh rendering retained.",result)
	_force_redraw=true

func _update_hybrid_presentation()->void:
	var state:=rasterizer.transparency.presentation_status() if rasterizer.transparency_active and rasterizer.transparency else Vector2i.ZERO
	var integrated:=state.x!=0
	for node in _hybrid_nodes:
		if is_instance_valid(node):node.set_integrated(integrated)
	var output:Texture2DRD=rasterizer.transparency.output if integrated else rasterizer.render_texture
	if render_texture!=output:
		render_texture=output;rendered_material.set_shader_parameter("render_texture",output)
		rendered_material.set_shader_parameter("integrated_frame",integrated);_force_redraw=true
	if state.y!=0 and _hybrid_error!="overflow":
		_hybrid_error="overflow";_report_error("Transparent fragment capacity exceeded; last complete composition retained. Reduce overlapping transparent layers or render resolution.",ERR_OUT_OF_MEMORY)

func _prepare_shadows()->void:
	rasterizer.update_shadow_appearance(lighting.shadow_strength,lighting.shadow_bias)
	var request:Dictionary={}
	var signature:=hash([lighting.shadows_enabled,lighting.shadow_resolution])
	if lighting.shadows_enabled and is_instance_valid(shadow_light) and shadow_light.is_visible_in_tree() and shadow_light.light_energy>0 and _count_loaded_models()>0:
		var flags:=PackedInt32Array();flags.resize(config.memory_max_instances+1)
		var bounds:=AABB();var found:=false
		var poses:Array=[]
		for record in _records.values():
			var model:GaussianSplat=record.node.get_ref()
			if not is_instance_valid(model) or record.status!="loaded":continue
			flags[int(record.instance_id)]=(1 if model.cast_gaussian_shadows else 0)|(2 if model.receive_gaussian_shadows else 0)
			if not model.is_visible_in_tree():flags[int(record.instance_id)]=0;continue
			var box:=get_model_world_bounds(model)
			bounds=bounds.merge(box) if found else box;found=true
			poses.append([model.model_id,model.global_transform,flags[int(record.instance_id)],record.count])
		if found:
			var radius:=maxf(1,bounds.size.length()*0.55+0.25)
			var basis:=shadow_light.global_basis.orthonormalized()
			var position:=bounds.get_center()+basis.z*radius*2
			var view:=Projection(Transform3D(basis,position).affine_inverse())
			var projection:=Projection.create_orthogonal(-radius,radius,-radius,radius,0.01,radius*4)
			signature=hash([poses,basis,rasterizer.model_scale[0],rasterizer.basis_override,lighting.shadow_resolution,rasterizer.get_instance_id()])
			var matrices:=RenderingContext.pack_projection(view);matrices.append_array(RenderingContext.pack_projection(projection))
			request={"signature":signature,"resolution":lighting.shadow_resolution,"flags":flags.to_byte_array(),"position":position,"view":view,"projection":projection,"view_projection":matrices}
	if request.is_empty():_apply_shadow_receivers({})
	if signature!=_shadow_signature:
		_shadow_signature=signature
		var result:=rasterizer.prepare_shadow(request)
		if result!=OK and not _shadow_error:
			_shadow_error=true;_report_error("Gaussian shadows could not fit the remaining GPU budget; original appearance retained.",result)
		_force_redraw=true
	if rasterizer.shadow_pass and rasterizer.shadow_pass.failure()!=0 and not _shadow_error:
		_shadow_error=true;_report_error("Gaussian shadow footprint capacity exceeded; last complete shadow map retained.",ERR_OUT_OF_MEMORY)
	var active:Dictionary=rasterizer.shadow_pass.snapshot() if rasterizer.shadow_pass and lighting.shadows_enabled and not request.is_empty() else {}
	_apply_shadow_receivers(active)

func _apply_shadow_receivers(frame:Dictionary)->void:
	if not is_inside_tree():return
	for receiver in get_tree().get_nodes_in_group("gs_shadow_receivers"):
		if receiver.get_world_3d()==get_world_3d():receiver.apply_shadow(frame,lighting)
