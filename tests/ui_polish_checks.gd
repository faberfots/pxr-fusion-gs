extends "res://tests/native_gizmo_checks.gd"
## Actual clipping/pointer presentation and contextual Escape, in the real main scene.
func key(code:int)->void:
	var event:=InputEventKey.new();event.keycode=code;event.physical_keycode=code;event.pressed=true;root.push_input(event,true)
func shortcut_search()->void:
	var event:=InputEventKey.new()
	event.keycode=KEY_K;event.ctrl_pressed=true;event.pressed=true
	root.push_input(event,true)
	event.pressed=false;root.push_input(event,true)
func type_query(text:String)->void:
	for character in text:
		var event:=InputEventKey.new()
		event.keycode=character.to_upper().unicode_at(0)
		event.unicode=character.unicode_at(0)
		event.pressed=true;root.push_input(event,true)
		event.pressed=false;root.push_input(event,true)
func run()->void:
	var scene:Node=load("res://main.tscn").instantiate();scene.get_node("DemoUIController").show_ui=false
	root.add_child(scene);scene.get_node("DemoUIController").set_process(false)
	var viewer:GaussianSplattingViewer=scene.get_node("GaussianSplattingViewer")
	GSSkySettings.node(viewer).auto_exposure=false
	var ui=scene.get_node("ProductionUI");var lighting:Control=ui.get_node("%LightingPanel")
	var dock:GSCommandDock=ui.get_node("%MainControls");dock.hide()
	ui._toggle_panel(lighting);await settle();lighting.position=Vector2(30,35);lighting._placed=true;await settle()
	var slider:HSlider=lighting.get_node("%ShadowStrength")
	# Keep the sampled pixels stable while the live sky animates behind the HUD.
	# As a sibling behind the panel, this cannot conceal a leaking slider border.
	var backdrop:=ColorRect.new()
	backdrop.mouse_filter=Control.MOUSE_FILTER_IGNORE
	backdrop.color=Color(0.75,0.8,0.9)
	var surface:=lighting.get_parent()
	surface.add_child(backdrop)
	surface.move_child(backdrop,lighting.get_index())
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	slider.grab_focus();await settle()
	var clean:=root.get_texture().get_image()
	# Fault-inject an overflowing child border at the actual slider edges.
	# This exercises parent clipping without relying on platform-specific
	# keyboard/mouse focus-decoration rules in an off-screen test window.
	var rect:=GSUiScale.screen_rect(slider);var overflow:Array[Line2D]=[]
	for x in [rect.position.x+0.67,rect.end.x-0.67]:
		var line:=Line2D.new();var origin:Vector2=lighting.get_global_transform().affine_inverse()*Vector2(x,rect.position.y)
		line.points=PackedVector2Array([origin,origin+Vector2(0,2000)]);line.width=3;line.default_color=Color.BLACK
		lighting.add_child(line);overflow.append(line)
	lighting.clip_contents=false;await settle()
	var uncontained:=root.get_texture().get_image()
	lighting.clip_contents=true;await settle()
	var injected:=root.get_texture().get_image();var scale:=Vector2(injected.get_size())/root.get_visible_rect().size
	var bottom:=GSUiScale.screen_rect(lighting).end.y
	var difference:=0.0
	var leak_difference:=0.0
	for x in [rect.position.x+0.67,rect.end.x-0.67]:
		for y in range(int(bottom+12),mini(int(bottom+90),int(root.get_visible_rect().end.y)-2),4):
			var pixel:=Vector2i(Vector2(x,y)*scale)
			var a:=clean.get_pixelv(pixel);var b:=injected.get_pixelv(pixel)
			difference=maxf(difference,Vector3(a.r-b.r,a.g-b.g,a.b-b.b).length())
			var c:=uncontained.get_pixelv(pixel)
			leak_difference=maxf(leak_difference,Vector3(a.r-c.r,a.g-c.g,a.b-c.b).length())
	print("LIGHTING OUTSIDE PIXEL DIFFERENCE ",difference)
	print("UNCONTAINED FOCUS LEAK ",leak_difference)
	check(leak_difference>0.1,"the pixel fixture reproduces the uncontained black vertical borders")
	check(difference<0.02,"focused lighting controls cannot paint vertical stems below the panel")
	for line in overflow:line.free()
	backdrop.free()
	await settle()
	var focus:StyleBoxFlat=slider.get_theme_stylebox("focus")
	check(focus.bg_color.a==0 and focus.border_color.r>focus.border_color.g and focus.expand_margin_bottom==0,"sliders retain a bounded visible keyboard focus indication")
	root.get_texture().get_image().save_png("user://ui-polish-lighting.png")
	lighting.get_node("%Tabs").current_tab=1;await settle()
	check(lighting.get_node("%SkyControls").is_visible_in_tree(),"Sky and time controls remain available in their existing tab")
	lighting.hide();dock.show();dock.set_expanded(true);dock.position=Vector2(200,45);await settle()
	var presenter:Control=ui.get_node("%CommandTooltips");var camera_pose:=viewer.get_camera().global_transform
	for name in ["Toggle","CognitiveButton","SettingsButton","CameraButton","LightingButton","ColorButton","SceneManagerButton","LoadFileButton"]:
		var button:Control=dock.get_node("%"+name)
		var point:Vector2=button.get_global_transform_with_canvas()*(button.size*0.5)
		motion(point);await process_frame;await process_frame
		check(not presenter.get_node("%Bubble").visible,"moving to "+name+" hides the preceding tooltip immediately")
		await create_timer(0.55).timeout;await RenderingServer.frame_post_draw
		check(presenter.get_node("%Bubble").visible and presenter.get_node("%Text").text==button.tooltip_text,"hovering "+name+" displays that command's own authored help")
		check(root.gui_get_hovered_control()==button,"the tooltip cannot steal pointer ownership from "+name)
		var bubble:=GSUiScale.screen_rect(presenter.get_node("%Bubble"))
		check(root.get_visible_rect().encloses(bubble),"the "+name+" tooltip stays inside the viewport")
	root.get_texture().get_image().save_png("user://ui-polish-tooltip.png")
	motion(Vector2(20,root.get_visible_rect().size.y-20));await settle()
	check(not presenter.get_node("%Bubble").visible and viewer.get_camera().global_transform.is_equal_approx(camera_pose),"leaving the command rig hides help without changing the scene camera")
	dock.set_expanded(false)
	var gs:=viewer.load_new_splat_from_path(Checks.fixture("user://ui-polish-gs.ply",3));await process_frame
	while viewer.is_loading():await process_frame
	var mesh:=await viewer.load_mesh_from_path(box_fixture(),false,GaussianSplat.ImportKind.OBJECT)
	var population:=viewer.total_splats_to_load;var gs_pose:=gs.global_transform;var mesh_pose:=mesh.global_transform
	viewer.select_model_ids([gs.model_id,mesh.model_id]);await settle();key(KEY_ESCAPE);await settle()
	check(viewer.selected_model_ids.is_empty() and viewer.selected_model_id.is_empty() and not ui.transform_controls.toolbar.visible,"idle Escape deselects the whole GS/GLB selection and hides its controls")
	check(viewer.total_splats_to_load==population and gs.global_transform.is_equal_approx(gs_pose) and mesh.global_transform.is_equal_approx(mesh_pose),"Escape deselection preserves every loaded asset and its exact pose")
	viewer._selection_pick_request=919;key(KEY_ESCAPE);viewer._on_model_pick_completed(919,int(viewer._records[gs.get_instance_id()].instance_id),gs.global_position);await settle()
	check(viewer.selected_model_ids.is_empty(),"Escape invalidates a late asynchronous selection result")
	viewer.select_model_id(mesh.model_id);viewer.mesh_edit_collisions_enabled=false
	viewer.camera_controller.position_camera_at(Vector3(4,3,7),Vector3(0,1,0));ui.transform_controls.set_mode(GSModelTransformControls.Mode.MOVE);await settle()
	var tools:GSModelTransformControls=ui.transform_controls
	tools.begin_drag(0,tools._center);tools.update_drag(tools._center+Vector2(35,0));key(KEY_ESCAPE);await settle()
	check(not tools.dragging and mesh.global_transform.is_equal_approx(mesh_pose) and viewer.selected_model_id==mesh.model_id,"Escape during a drag cancels the edit first and keeps its selection")
	check(viewer.start_model_navigation()==OK,"the rigid model can still enter Drive")
	key(KEY_ESCAPE);await settle()
	check(not viewer.model_navigation_active and viewer.selected_model_id==mesh.model_id,"Escape exits Drive before attempting deselection")
	var toggle:Control=dock.get_node("%Toggle");var held_point:Vector2=toggle.get_global_transform_with_canvas()*(toggle.size*0.5)
	motion(held_point);click(held_point,true);key(KEY_ESCAPE);await settle()
	check(viewer.selected_model_id==mesh.model_id,"Escape during a held floating-control gesture does not deselect the scene")
	click(held_point,false);await settle()
	var settings:Control=ui.get_node("%SettingsPanel");ui._toggle_panel(settings)
	settings.get_node("%GizmoSection").button_pressed=true;settings.get_node("%GizmoSettings").get_node("Tabs").current_tab=1;await settle()
	settings.get_node("%GizmoSettings").get_node("%MoveSnap").get_line_edit().grab_focus();key(KEY_ESCAPE);await settle()
	check(viewer.selected_model_id==mesh.model_id,"Escape in a text or numeric editor leaves scene selection intact")
	settings.hide();root.gui_release_focus();key(KEY_ESCAPE);await settle()
	check(viewer.selected_model_ids.is_empty(),"a subsequent idle Escape deselects the model")
	viewer.select_model_id(mesh.model_id)
	shortcut_search();await settle()
	var search=ui.get_node("%CommandSearch")
	var query:LineEdit=search.get_node("%Query")
	var results:ItemList=search.get_node("%Results")
	check(search.visible and query.has_focus() and viewer.camera_controller.is_movement_blocked(),"Ctrl+K focuses search and protects scene navigation")
	check(results.item_count==GSCommandDock.COMMANDS.size()+1 and root.get_visible_rect().encloses(GSUiScale.screen_rect(search.get_node("%Card"))),"search lists every orbit command and the Sky shortcut within the viewport")
	root.get_texture().get_image().save_png("user://ui-command-search.png")
	key(KEY_DOWN)
	check(results.get_selected_items().has(1),"arrow keys move between command results")
	key(KEY_UP)
	dock.get_node("%LoadFileButton").disabled=true
	key(KEY_ENTER);await settle()
	check(search.visible and not viewer.show_load_zone and search.get_node("%Help").text.contains("Finish"),"search rechecks availability when the underlying command becomes disabled")
	dock.get_node("%LoadFileButton").disabled=false
	key(KEY_ESCAPE);await settle()
	check(not search.visible and viewer.selected_model_id==mesh.model_id,"Escape dismisses search without losing selection")
	shortcut_search();await settle()
	type_query("clouds");await settle()
	check(results.item_count==1 and results.get_item_metadata(0)=="SkyTime","natural search terms reveal Sky3D without navigating panels")
	key(KEY_ENTER);await settle()
	check(not search.visible and lighting.visible and lighting.get_node("%Tabs").current_tab==1,"Enter opens the existing Sky and time workspace")
	lighting.hide();root.gui_release_focus()
	shortcut_search();await settle()
	type_query("cmra");await settle()
	key(KEY_ENTER);await settle()
	check(ui.get_node("%CameraPanel").visible and not search.visible,"fuzzy search executes the existing camera command")
	ui._toggle_panel(settings)
	settings.get_node("%PerformanceSection").button_pressed=true
	await settle()
	var performance_mode:OptionButton=settings.get_node("%PerformanceMode")
	check(performance_mode.item_count==4 and performance_mode.selected==0 and performance_mode.is_visible_in_tree(),"Workspace presents four performance policies with Automatic selected")
	performance_mode.item_selected.emit(2)
	await settle()
	check(viewer.performance.profile==2 and settings.get_node("%PerformanceStats").text.contains("Tiles") and root.get_visible_rect().grow(1).encloses(GSUiScale.screen_rect(settings)),"performance telemetry reflects the live viewer and the panel fits")
	root.get_texture().get_image().save_png("user://ui-performance.png")
	settings.get_node("%GizmoSection").button_pressed=true
	check(not settings.get_node("%PerformanceSettings").visible,"only one settings section expands at a time")
	scene.free();await process_frame
	print("UI POLISH COMPLETE: ",failures.size()," failures");quit(0 if failures.is_empty() else 1)
