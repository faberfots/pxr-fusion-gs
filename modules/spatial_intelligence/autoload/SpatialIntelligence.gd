extends Node
signal analysis_started
signal analysis_completed(response: String)
signal analysis_failed(error: String)
signal capture_ready(image: Image)
signal segmentation_capture_ready(capture:Dictionary)
signal diagnostics_ready(result:Dictionary)
signal configuration_changed
signal action_review_requested(description:String)
signal review_closed
signal undo_available(available:bool)
var _pending_actions:Array=[]
var _undo_action:Dictionary={}
var policy := AIAccessPolicy.new()
var segmentation:CortexSegmentationService
var connection_probe:CortexConnectionProbe
var local_runtime:CortexLocalRuntime
var conversations:=CortexConversations.new()
var _chat_ticket:Dictionary={}
var _chat_history:Array=[]
var _chat_scope:=""
var _action_grant:Dictionary={}
var _is_analyzing := false
var _generation := 0
var _llm_client: LLMClient
var _action_controller: ActionController
var _probe_client:LLMClient
var _probe_kind:=""
var _connection:=""
var _experience_id:=""
func _ready() -> void:
	SIConfig.setup_default_settings()
	_llm_client = LLMClient.new()
	_llm_client.policy = policy
	add_child(_llm_client)
	_llm_client.response_received.connect(_complete)
	_llm_client.tool_calls_received.connect(_on_tool_calls)
	_llm_client.error_occurred.connect(_fail)
	_action_controller = ActionController.new()
	_action_controller.policy = policy
	add_child(_action_controller)
	segmentation=CortexSegmentationService.new();segmentation.policy=policy;add_child(segmentation)
	local_runtime=CortexLocalRuntime.new();local_runtime.policy=policy;add_child(local_runtime)
	connection_probe=CortexConnectionProbe.new();connection_probe.policy=policy;add_child(connection_probe)
	connection_probe.completed.connect(func(result):diagnostics_ready.emit(result))
	_probe_client=LLMClient.new();_probe_client.policy=policy;add_child(_probe_client)
	_probe_client.response_received.connect(_probe_text)
	_probe_client.tool_calls_received.connect(_probe_tools)
	_probe_client.error_occurred.connect(func(error):diagnostics_ready.emit({"error":error,"kind":_probe_kind}))
	_connection=_connection_identity()
	_experience_id=SIConfig.settings().experience().preset
	SIConfig.settings().changed.connect(_settings_changed)
	SIConfig.settings().experience_changed.connect(_experience_changed)
func select_preset(id:String)->Error:
	if not policy.configuration_enabled:return ERR_UNAUTHORIZED
	if id==SIConfig.settings().experience().preset:_settings_changed(0);return OK
	return SIConfig.settings().update_experience(id,SIConfig.settings().experience().help_open)
func _experience_changed()->void:
	var id:String=SIConfig.settings().experience().preset
	if id==_experience_id:return
	_experience_id=id;_settings_changed(0)
func _scope_key(profile:Dictionary)->String:
	# Local identity only. Paths never enter the provider payload or the chat file.
	var viewer:=SceneContext.active_viewer(get_viewport().get_camera_3d())
	var assets:Array=[]
	if viewer:
		for item in viewer.get_asset_snapshot():
			if item.status!="loaded" or not item.visible:continue
			if profile.scope=="selected" and item.model_id not in viewer.selected_model_ids:continue
			assets.append([item.model_id,item.file_path])
	return JSON.stringify(assets).sha256_text()

func request_profile()->Dictionary:
	var profile:=SIConfig.settings().analysis_profile()
	profile.tools=profile.tools and policy.allows_action()
	return profile

func ask_in_chat(prompt:String)->Error:
	if _is_analyzing:return ERR_BUSY
	if prompt.strip_edges().is_empty() or prompt.length()>16000:return ERR_INVALID_PARAMETER
	var profile:=request_profile()
	_chat_scope=_scope_key(profile)
	var key:=(CortexConversations.binding(profile,SIConfig.settings().experience().preset)+_chat_scope).sha256_text()
	_chat_history=conversations.history(key)
	_chat_ticket=conversations.begin_turn(prompt,key,profile.name)
	if _chat_ticket.is_empty():_chat_history=[];return ERR_INVALID_DATA
	if CortexPresets.kind(SIConfig.settings().experience().preset)=="private":analyze_privately(prompt)
	else:analyze_scene(prompt)
	return OK
func set_temporary_chat(enabled:bool)->void:
	if enabled==conversations.temporary:return
	cancel_analysis("Changed chat storage.")
	conversations.set_temporary(enabled)
	_discard_undo()

func new_chat()->String:
	cancel_analysis("Stopped because you opened a new chat.")
	return conversations.create_chat()
func select_chat(id:String)->Error:
	if id==conversations.active().id:return OK
	var exists:=false
	for chat in conversations.snapshot().chats:
		if chat.id==id:exists=true
	if not exists:return ERR_DOES_NOT_EXIST
	cancel_analysis("Stopped because you switched chats.")
	return conversations.select_chat(id)
func delete_chat(id:String)->Error:
	if id==conversations.active().id:cancel_analysis("Stopped because this chat was deleted.")
	return conversations.delete_chat(id)
func _finish_chat(text:String,state:String)->void:
	if not _pending_actions.is_empty():
		_pending_actions.clear()
		review_closed.emit()
	_action_grant.clear()
	_chat_scope=""
	var ticket:=_chat_ticket;_chat_ticket={};_chat_history=[]
	if not ticket.is_empty():conversations.finish_turn(ticket,text,state)
func analyze_privately(prompt:String)->void:
	# This explicit human action starts only the bundled, fixed loopback assistant.
	if _is_analyzing:return
	if CortexPresets.kind(SIConfig.settings().experience().preset)!="private":_fail("Choose a private assistant preset first.");return
	if prompt.strip_edges().is_empty() or prompt.length()>16000:_fail("Enter a question first.");return
	if SIConfig.settings().analysis_profile().scope=="selected":
		var found:=false
		for viewer in get_tree().get_nodes_in_group("gaussian_splat_viewers"):
			if viewer.get_camera()==get_viewport().get_camera_3d() and not viewer.selected_model_ids.is_empty():found=true
		if not found:_fail("Select a model in the scene or Scene navigator first.");return
	if not local_runtime.is_running() and not local_runtime.is_starting():
		local_runtime.stop() # Release an exited owned host before a user-requested retry.
		var error:=local_runtime.start_bundled()
		if error!=OK:_fail("The private assistant could not start: "+error_string(error));return
	policy.local_enabled=true
	_generation+=1;var generation:=_generation
	_is_analyzing=true;analysis_started.emit()
	while local_runtime.is_starting():
		await get_tree().process_frame
		if generation!=_generation:return
	if generation!=_generation:return
	_is_analyzing=false
	if not local_runtime.is_running() or not local_runtime.message.begins_with("Ready"):_fail(local_runtime.message);return
	analyze_scene(prompt)
func analyze_scene(prompt: String) -> void:
	if _is_analyzing: return
	var profile:=request_profile()
	if not policy.allows_connection(profile):
		_fail("Enable transmission to "+profile.name+" before requesting analysis.")
		return
	if prompt.strip_edges().is_empty() or prompt.length() > 16000:
		_fail("Enter a prompt of at most 16,000 characters.")
		return
	var viewer:=SceneContext.active_viewer(get_viewport().get_camera_3d())
	var stamp:=_request_stamp(viewer)
	_generation += 1
	var generation := _generation
	_is_analyzing = true
	analysis_started.emit()
	var image:Image
	if profile.include_image:image=await ViewportCapture.capture_scene_only(get_viewport())
	if generation != _generation or not _is_analyzing: return
	if profile.include_image and not image:
		_fail("Viewport capture failed.")
		return
	if image:capture_ready.emit(image)
	if generation!=_generation or not _is_analyzing:return
	if not policy.allows_connection(profile) or stamp!=_request_stamp(SceneContext.active_viewer(get_viewport().get_camera_3d())) or (not _chat_ticket.is_empty() and _chat_scope!=_scope_key(profile)):
		_fail("The scene or sharing permission changed. Review it and ask again.")
		return
	var selected_only:bool=profile.scope=="selected"
	var context:=SceneContext.get_context_payload(get_viewport().get_camera_3d(),selected_only)
	if selected_only and context.visible_objects.is_empty():
		_fail("Select a model in the camera view before asking about it.")
		return
	profile.tools=profile.tools and policy.allows_action()
	if profile.tools and viewer:
		var allowed_ids:Array=[]
		for item in context.visible_objects:allowed_ids.append(item.model_id)
		_action_grant={"stamp":stamp,"generation":generation,"ids":allowed_ids,"profile":profile}
	_llm_client.send_request(prompt,context,ViewportCapture.encode_image_to_base64(image) if image else "",profile,_chat_history)

func _request_stamp(viewer:GaussianSplattingViewer)->String:
	if not viewer:return ""
	return (scene_signature(viewer)+str([viewer.get_instance_id(),viewer.get_camera().get_instance_id(),viewer.selected_model_ids])).sha256_text()

func cancel_analysis(reason:String="Cancelled. You can ask again when ready.") -> void:
	_generation += 1
	_llm_client.cancel()
	_is_analyzing = false
	_finish_chat(reason,"cancelled")
func _connection_identity()->String:
	var profile:=SIConfig.settings().analysis_profile();return str(profile.id)+"|"+str(profile.endpoint)
func _settings_changed(_revision:int)->void:
	cancel_analysis();connection_probe.cancel();_probe_client.cancel();segmentation.cancel()
	var identity:=_connection_identity()
	if identity!=_connection:policy.cloud_enabled=false;policy.local_enabled=false;_connection=identity
	configuration_changed.emit()
func configure_profile(profile:Dictionary,secret:String="")->Error:
	if not policy.configuration_enabled:return ERR_UNAUTHORIZED
	var next:=SIConfig.settings().snapshot()
	for i in range(next.profiles.size()):
		if next.profiles[i].id==profile.get("id"):next.profiles[i]=profile.duplicate(true)
	if not CortexSettings.validate(next).is_empty():return ERR_INVALID_DATA
	var previous:=""
	if not secret.is_empty():
		previous=CortexCredentials.resolve(profile)
		var stored:=CortexCredentials.store(profile,secret)
		if stored!=OK:return stored
	var result:=SIConfig.settings().commit(next)
	if result!=OK and not secret.is_empty():
		if previous.is_empty():CortexCredentials.forget(profile)
		else:CortexCredentials.store(profile,previous)
	return result
func set_session_limit(index:int)->Error:
	if not policy.can_set_limit():return ERR_UNAUTHORIZED
	if index<0 or index>=AIAccessPolicy.SESSION_LIMITS.size():return ERR_INVALID_PARAMETER
	cancel_analysis()
	policy.session_limit=AIAccessPolicy.SESSION_LIMITS[index][1]
	segmentation.cancel()
	connection_probe.cancel()
	_probe_client.cancel()
	set_action_consent(false)
	configuration_changed.emit()
	return OK

func set_action_consent(enabled:bool)->void:
	policy.consent_to_actions(enabled)
	if not policy.allows_action():
		_action_grant.clear()
		_discard_undo()
		if not _pending_actions.is_empty():_fail("Scene permission withdrawn. Nothing was changed.")

func test_connection(kind:String)->void:
	_probe_client.cancel();connection_probe.cancel();_probe_kind=kind
	var profile:=SIConfig.settings().active()
	if kind=="models":connection_probe.discover(profile);return
	profile.include_image=false
	if kind!="tools":profile.tools=false
	if kind=="tools" and (not policy.allows_action() or not profile.tools):diagnostics_ready.emit({"error":"Authorize AI scene commands and declare tool capability before this test."});return
	var prompt:="Reply with exactly: cortex-ready"
	var encoded:=""
	if kind=="vision":
		if not profile.vision:diagnostics_ready.emit({"error":"Declare vision capability for this model first."});return
		var image:=Image.create(64,64,false,Image.FORMAT_RGB8);image.fill(Color.RED)
		encoded=ViewportCapture.encode_image_to_base64(image);prompt="What is the dominant color in this synthetic test image? Reply with one color word."
	if kind=="tools":prompt="For this synthetic protocol test, call reset_view once. The test harness will validate the call without executing it."
	_probe_client.send_request(prompt,{"synthetic_capability_test":true},encoded,profile)
func _probe_text(text:String)->void:
	if _probe_kind=="tools":diagnostics_ready.emit({"error":"The model returned text rather than a tool call.","kind":_probe_kind});return
	if _probe_kind=="vision" and not text.to_lower().contains("red"):diagnostics_ready.emit({"error":"The model did not identify the synthetic red image.","kind":_probe_kind});return
	diagnostics_ready.emit({"status":("Vision" if _probe_kind=="vision" else "Text")+" inference verified with synthetic input.","kind":_probe_kind,"metrics":_probe_client.last_result.duplicate()})
func _probe_tools(calls:Array)->void:
	if calls.size()!=1 or calls[0].name!="reset_view" or not calls[0].args.is_empty():diagnostics_ready.emit({"error":"Tool test returned an unexpected command or arguments."});return
	diagnostics_ready.emit({"status":"Tool call schema verified; the command was not executed.","kind":_probe_kind,"metrics":_probe_client.last_result.duplicate()})
func capture_segmentation()->void:
	if not policy.allows_segmentation():
		segmentation_capture_ready.emit({"error":"Segmentation is disabled in this session."})
		return
	cancel_analysis()
	var generation:=_generation
	var viewport:=get_viewport();var viewer:GaussianSplattingViewer
	for candidate in get_tree().get_nodes_in_group("gaussian_splat_viewers"):
		if candidate.get_camera()==viewport.get_camera_3d():viewer=candidate;break
	if not viewer or viewer.is_loading() or viewer.composition_busy or viewer.placement_active:segmentation_capture_ready.emit({"error":"Finish the current scene operation before capturing."});return
	viewer.set_camera_blocker("cortex_capture",true)
	var image:=await ViewportCapture.capture_scene_only(viewport)
	if is_instance_valid(viewer):viewer.set_camera_blocker("cortex_capture",false)
	if generation!=_generation or not is_instance_valid(viewer):return
	if not image:segmentation_capture_ready.emit({"error":"Scene capture failed."});return
	image.convert(Image.FORMAT_RGB8)
	segmentation_capture_ready.emit({"image":image,"id":Crypto.new().generate_random_bytes(12).hex_encode(),"signature":scene_signature(viewer),"viewport_size":Vector2(viewport.size)})
func scene_signature(viewer:GaussianSplattingViewer)->String:
	if not is_instance_valid(viewer) or not viewer.get_camera():return ""
	var camera:=viewer.get_camera()
	return (str(viewer.get_asset_snapshot())+str(camera.global_transform)+str([camera.fov,camera.projection,camera.size,camera.keep_aspect,camera.frustum_offset,camera.near,camera.far,camera.h_offset,camera.v_offset,viewer.get_viewport().size])+str(viewer.get("_generation"))).sha256_text()
func get_debug_context() -> String:
	return SceneContext.get_context_as_text()
func _complete(response: String) -> void:
	_is_analyzing = false
	_finish_chat(response,"complete")
	analysis_completed.emit(response)
func _fail(message: String) -> void:
	_is_analyzing = false
	_finish_chat(message,"failed")
	analysis_failed.emit(message)
func _grant_valid(grant:Dictionary)->bool:
	if grant.is_empty() or grant.generation!=_generation or not policy.allows_action() or not policy.allows_connection(grant.profile):return false
	var viewer:=SceneContext.active_viewer(get_viewport().get_camera_3d())
	return viewer!=null and grant.stamp==_request_stamp(viewer)

func _on_tool_calls(calls: Array) -> void:
	if not _is_analyzing:return
	var grant:=_action_grant
	if not _grant_valid(grant):
		_fail("The view, selection or permission changed. No assistant commands ran.")
		return
	if calls.is_empty() or calls.size()>8 or not _pending_actions.is_empty():
		_fail("Ask for up to eight commands at a time.")
		return
	var lines:=PackedStringArray()
	for call in calls:
		if not call is Dictionary or not call.get("name") is String or not call.get("args") is Dictionary:
			_fail("Invalid command. Nothing was changed.")
			return
		if call.name=="select_object" and call.args.get("model_id") not in grant.ids:
			_fail("The assistant requested a model outside the shared context.")
			return
		var review:=_action_controller.execute_action(call.name,call.args,true)
		if review.status!="preview":
			_fail(review.message)
			return
		lines.append("• "+str(review.message))
	_pending_actions=calls.duplicate(true)
	action_review_requested.emit("\n".join(lines))

func resolve_review(approved:bool)->void:
	if _pending_actions.is_empty():return
	if not approved:
		_complete("Declined. Nothing was changed.")
		return
	var viewer:=SceneContext.active_viewer(get_viewport().get_camera_3d())
	if not _is_analyzing or not _grant_valid(_action_grant) or viewer.model_navigation_active:
		_fail("The view or permissions changed. Ask again from the current view.")
		return
	var camera:=viewer.get_camera()
	var saved:={"pose":camera.global_transform,"selected":viewer.selected_model_ids.duplicate(),"chat":conversations.active().id}
	var feedback:Array[String]=[]
	var changed:=false
	var actions:=_pending_actions
	_pending_actions=[]
	review_closed.emit()
	for command in actions:
		if not _is_analyzing or not _grant_valid(_action_grant):
			feedback.append("The view or permissions changed. Remaining commands were skipped.")
			break
		var result:=_action_controller.execute_action(command.name,command.args)
		feedback.append(result.message)
		if result.status!="success":break
		changed=true
		# Only the accepted action may advance the reviewed scene snapshot.
		if _action_grant.is_empty():break
		_action_grant.stamp=_request_stamp(viewer)
	if changed:
		saved["stamp"]=_request_stamp(viewer)
		_undo_action=saved
		undo_available.emit(true)
	_complete("\n".join(feedback))

func _discard_undo()->void:
	if _undo_action.is_empty():return
	_undo_action.clear()
	undo_available.emit(false)

func undo_reviewed_action()->Error:
	if _undo_action.is_empty() or not policy.allows_action():return ERR_UNAUTHORIZED
	if _is_analyzing:return ERR_BUSY
	var viewer:=SceneContext.active_viewer(get_viewport().get_camera_3d())
	if not viewer or _undo_action.chat!=conversations.active().id or _undo_action.stamp!=_request_stamp(viewer):
		_discard_undo()
		return ERR_INVALID_DATA
	if viewer.is_loading() or viewer.composition_busy or viewer.placement_active or viewer.model_navigation_active:return ERR_BUSY
	var state:=_undo_action.duplicate(true)
	_discard_undo()
	if not viewer.get_camera().global_transform.is_equal_approx(state.pose):viewer.camera_controller.set_camera_transform(state.pose)
	if viewer.selected_model_ids!=state.selected:viewer.select_model_ids(state.selected)
	return OK

func can_show_undo()->bool:
	return not _undo_action.is_empty() and _undo_action.chat==conversations.active().id and policy.allows_action()
