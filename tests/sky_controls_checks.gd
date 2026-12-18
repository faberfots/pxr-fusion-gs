extends SceneTree
const Checks=preload("res://tests/core_checks.gd")
var failures:Array[String]=[]
func _initialize()->void:run.call_deferred()
func check(value:bool,label:String)->void:
	print("PASS " if value else "FAIL ",label)
	if not value:failures.append(label)
func settle()->void:
	await create_timer(0.3).timeout;await RenderingServer.frame_post_draw
func click(control:Control,ratio:Vector2=Vector2(0.5,0.5))->void:
	var point:=control.get_global_transform_with_canvas()*(control.size*ratio)
	var motion:=InputEventMouseMotion.new();motion.position=point;root.push_input(motion,true)
	for pressed in [true,false]:
		var event:=InputEventMouseButton.new();event.position=point;event.button_index=MOUSE_BUTTON_LEFT;event.pressed=pressed;root.push_input(event,true)
func hold(control:Control,pressed:bool)->void:
	var event:=InputEventMouseButton.new()
	event.position=control.get_global_transform_with_canvas()*(control.size*0.5)
	event.button_index=MOUSE_BUTTON_LEFT
	event.pressed=pressed
	root.push_input(event,true)

func enter(edit:LineEdit,value:String)->void:
	edit.grab_focus()
	edit.text=value
	edit.text_submitted.emit(value)

func studio(controls:Control,sky:Sky3D,viewer:GaussianSplattingViewer)->void:
	var session:=viewer.atmosphere
	var before:=GSSkySettings.snapshot(sky)
	var panel:=controls.get_parent().get_parent().get_parent() as Control
	check(root.get_visible_rect().encloses(GSUiScale.screen_rect(panel)),"compact sky studio fits inside the viewport")
	panel.hide()
	panel.get_node("%Tabs").current_tab=0
	var key:=InputEventKey.new()
	key.keycode=KEY_L
	key.ctrl_pressed=true
	key.shift_pressed=true
	key.pressed=true
	root.push_input(key,true)
	await settle()
	check(controls.is_visible_in_tree(),"Ctrl+Shift+L opens the existing Sky and time tab")
	root.get_texture().get_image().save_png("user://sky-studio.png")
	var clock:LineEdit=controls.get_node("%Clock")
	enter(clock,"16:45")
	await settle()
	check(is_equal_approx(sky.current_time,16.75) and clock.text=="16:45" and not sky.enable_game_time,"editable HH:MM pauses the live clock at the requested minute")
	enter(clock,"24:75")
	check(is_equal_approx(sky.current_time,16.75) and clock.text=="16:45","invalid clock input preserves the live time")
	click(controls.get_node("%CloudsPage"));await settle()
	var cover:HSlider=controls.get_node("Scroll/Content/Clouds/clouds_cumulus_coverage/Slider")
	click(cover,Vector2(0.8,0.5));await settle()
	check(cover.is_visible_in_tree() and sky.sky.clouds_cumulus_coverage>0.72,"click on low cloud coverage changes the live skydome")
	check(session.change("clouds_coverage",0.27) and is_equal_approx(sky.sky_material.get_shader_parameter("clouds_coverage"),0.27),"high cloud layer reaches the shader")
	var wind:=sky.sky.clouds_cumulus_direction
	check(session.change("clouds_cumulus_direction",135) and is_equal_approx(wind.y,sky.sky.clouds_cumulus_direction.y) and is_equal_approx(GSSkySettings.bearing(sky.sky,"clouds_cumulus_direction"),135.0),"wind bearing preserves the vertical component")
	root.get_texture().get_image().save_png("user://sky-studio-clouds.png")
	var preview:=GSSkySettings.snapshot(sky)
	var compare:Button=controls.get_node("%Compare")
	hold(compare,true);await settle()
	check(session.comparing() and GSSkySettings.snapshot(sky)==before and not session.change("sun_energy",8),"holding Compare shows the original and prevents transient edits")
	hold(compare,false);await settle()
	check(not session.comparing() and GSSkySettings.snapshot(sky)==preview,"release Compare returns the preview")
	click(controls.get_node("%Apply"));await settle()
	check(session.can_undo() and GSSkySettings.snapshot(sky)==preview,"apply groups the entire preview into one edit")
	click(controls.get_node("%Undo"));await settle()
	check(GSSkySettings.snapshot(sky)==before,"one Undo restores the original atmosphere and exact wind vectors")
	click(controls.get_node("%TimePage"));await settle()
	enter(controls.get_node("%Date"),"2028-02-29")
	enter(controls.get_node("%latitude"),"-8.65")
	enter(controls.get_node("%longitude"),"115.22")
	enter(controls.get_node("%utc"),"8")
	check(sky.tod.year==2028 and sky.tod.month==2 and sky.tod.day==29 and sky.tod.latitude==-8.65 and sky.tod.longitude==115.22 and sky.tod.utc==8,"leap day and manual coordinates update the live clock")
	enter(controls.get_node("%Date"),"2027-02-29")
	check(sky.tod.year==2028 and sky.tod.day==29,"impossible dates cannot partially mutate the calendar")
	click(controls.get_node("%system_sync"));await settle()
	check(sky.tod.system_sync and sky.enable_game_time,"system clock is opt-in")
	enter(clock,"09:42")
	check(not sky.tod.system_sync and not sky.enable_game_time,"manual entry releases the system clock")
	click(controls.get_node("%Cancel"));await settle()
	check(GSSkySettings.snapshot(sky)==before,"Cancel restores calendar, location and time")
	controls.get_node("%Preset").item_selected.emit(5)
	var sunrise:=sky.current_time
	controls.get_node("%Preset").item_selected.emit(6)
	var sunset:=sky.current_time
	check(sunrise<12 and sunset>12 and absf(absf(sky.sky.sun_altitude)-90)<0.4,"local sunrise and sunset match this scene's simulated horizon")
	controls.get_node("%Looks").item_selected.emit(3);await settle()
	check(sky.is_day() and absf(absf(sky.sky.sun_altitude)-83)<0.4 and sky.current_time<sunset and sky.sun_energy>1,"Golden Hour uses the scene's sun position and illuminates meshes before dusk")
	click(controls.get_node("%SkyPage"));await settle()
	await create_timer(1.0).timeout
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://sky-studio-golden.png")
	click(controls.get_node("%FogPage"));await settle()
	click(controls.get_node("%Activate"));await settle()
	var density:HSlider=controls.get_node("Scroll/Content/Fog/fog_density/Slider")
	click(density,Vector2(0.15,0.5))
	check(sky.fog_enabled and sky.sky.fog_density>0.005 and is_equal_approx(sky.sky.fog_material.get_shader_parameter("fog_density"),sky.sky.fog_density),"fog adjustments update the shader")
	check(session.change("fog_start",12) and session.change("fog_end",300) and not session.change("fog_start",301) and sky.sky.fog_start==12,"fog range rejects inverted distances")
	session.read_only=true
	check(not session.change("sun_energy",9) and not session.store_look("Denied") and not session.apply_look("Overcast") and not clock.editable and GSSkySettings.snapshot(sky)==before,"read-only revocation rolls back the preview and denies edits")
	session.read_only=false
	click(controls.get_node("%SkyPage"));await settle()
	click(controls.controls.sky_enabled)
	check(not sky.sky.clouds_visible and not sky.sky.clouds_cumulus_visible and controls.controls.clouds_enabled.disabled,"hidden sky suppresses both layers and cloud input")
	click(controls.controls.sky3d_enabled)
	var paused:=GSSkySettings.snapshot(sky)
	click(controls.controls.sky3d_enabled)
	check(sky.sky3d_enabled and not sky.sky_enabled and not sky.fog_enabled,"master switch preserves individual sky and fog preferences")
	check(GSSkySettings.apply(sky,paused) and session.change("sky3d_enabled",true) and not sky.sky_enabled and not sky.fog_enabled,"restoring a disabled sky retains its individual layer preferences")
	session.cancel()
	check(GSSkySettings.snapshot(sky)==before,"studio qualification leaves the authored scene intact")
func run()->void:
	var scene:Node=load("res://main.tscn").instantiate()
	scene.get_node("DemoUIController").show_ui=false
	var viewer:GaussianSplattingViewer=scene.get_node("GaussianSplattingViewer")
	viewer.config=GaussianSplattingConfig.create_default();viewer.config.memory_max_vram_budget_mb=128
	var sky:Sky3D=scene.get_node("Sky3D")
	var before:=GSSkySettings.snapshot(sky)
	root.add_child(scene);scene.get_node("DemoUIController").set_process(false)
	await settle()
	var ui=scene.get_node("ProductionUI")
	var panel:GSFloatingPanel=ui.get_node("%LightingPanel")
	var controls=panel.get_node("%SkyControls")
	check(controls.sky==sky and controls.controls.size()==GSSkySettings.BOOLS.size()+GSSkySettings.RANGES.size(),"all authored sky controls bind to the existing Sky3D owner")
	var original:=GSSkySettings.snapshot(sky)
	check(original.current_time==before.current_time and original.fog_enabled==before.fog_enabled and original.auto_exposure==before.auto_exposure,"opening the application preserves authored atmosphere settings")
	var grade:=GSColorSettings.snapshot(viewer.config)
	var lighting:=viewer.lighting.shadows_enabled
	ui.get_node("%MainControls").set_expanded(false)
	ui._toggle_panel(panel);panel.get_node("%Tabs").current_tab=1
	await settle()
	await studio(controls,sky,viewer)
	controls.get_node("%Preset").item_selected.emit(2)
	check(sky.current_time==12 and not sky.enable_game_time,"Daylight preset controls solar time and pauses animation")
	var sun_pose:=sky.sun.global_transform
	click(controls.controls.current_time,Vector2(0.72,0.5));await settle()
	check(sky.current_time>15 and not sky.sun.global_transform.is_equal_approx(sun_pose),"scaled time slider pointer input updates the live sun direction")
	check(controls.get_node("%Clock").text!="12:00","time readout follows the authoritative Sky3D time")
	controls.get_node("Scroll").ensure_control_visible(controls.controls.fog_enabled)
	await settle()
	var fog:=sky.fog_enabled
	click(controls.controls.fog_enabled);await settle()
	check(sky.fog_enabled!=fog and sky.sky.fog_visible==sky.fog_enabled,"fog switch controls the existing atmospheric effect")
	controls.controls.sun_energy.value=2.0
	check(is_equal_approx(sky.sun_energy,2) and is_equal_approx(sky.sky.sun_light_energy,2),"sun energy slider updates Sky3D's real light driver")
	controls.controls.enable_game_time.button_pressed=true
	var time:=sky.current_time
	await create_timer(0.4).timeout
	check(sky.enable_game_time and sky.current_time>time,"day-night animation advances the live clock")
	controls.controls.enable_game_time.button_pressed=false
	check(GSColorSettings.snapshot(viewer.config)==grade and viewer.lighting.shadows_enabled==lighting,"sky controls preserve GS colour grading and Gaussian-shadow opt-in")
	click(controls.get_node("%LightPage"));await settle()
	controls.get_node("%Advanced").button_pressed=true;await settle()
	check(controls.get_node("%AdvancedFields").visible,"advanced atmosphere controls expand within the same scrollable tab")
	root.get_texture().get_image().save_png("user://sky-controls-advanced.png")
	controls.get_node("%Advanced").button_pressed=false
	click(controls.get_node("%SkyPage"));await settle()
	controls.get_node("Scroll").scroll_vertical=0
	controls.get_node("%Reset").pressed.emit();await settle()
	check(GSSkySettings.snapshot(sky)==original,"Restore scene atmosphere returns to the original authored settings")
	var invalid:=original.duplicate(true);invalid.current_time=999
	check(not GSSkySettings.apply(sky,invalid) and GSSkySettings.snapshot(sky)==original,"invalid saved settings are rejected without partial mutation")
	check(not GSSkySettings.set_value(sky,"script","res://other.gd"),"sky commands reject properties outside the explicit settings contract")
	var model:=viewer.load_new_splat_from_path(Checks.fixture("user://sky-source.ply",3))
	while not model.is_loaded:await process_frame
	GSSkySettings.preset(sky,"Sunset");sky.clouds_enabled=false;sky.fog_enabled=true
	viewer.atmosphere.change("clouds_speed",0.22)
	viewer.atmosphere.change("fog_end",512.0)
	click(controls.get_node("%Library"));await settle()
	enter(controls.get_node("%LookTitle"),"Island dusk")
	await settle()
	check(viewer.atmosphere.named_looks().has("Island dusk") and not viewer.atmosphere.store_look("Island dusk"),"named sky look is unique within this composition")
	var saved:=GSSkySettings.snapshot(sky)
	var path:="user://sky-scene.pxrscene"
	viewer.atmosphere.compare(true)
	check(await viewer.save_composition(path)==OK,"composition saves the current atmosphere")
	check(not viewer.atmosphere.comparing() and GSSkySettings.snapshot(sky)==saved,"saving during Compare keeps the actual edited atmosphere")
	viewer.atmosphere.delete_look("Island dusk")
	viewer.atmosphere.keep()
	GSSkySettings.preset(sky,"Night");sky.clouds_enabled=true;sky.fog_enabled=false
	check(await viewer.open_composition(path)==OK and GSSkySettings.snapshot(sky)==saved,"reopening the scene restores time, visibility, lighting, exposure and calendar")
	check(viewer.atmosphere.apply_look("Island dusk") and GSSkySettings.snapshot(sky)==saved,"custom looks survive save and reopen with fog and clouds")
	viewer.atmosphere.cancel()
	var baseline:=GSSkySettings.snapshot(sky)
	viewer.atmosphere.apply_look("Clear Morning")
	viewer.atmosphere.keep()
	var morning:=GSSkySettings.snapshot(sky)
	check(await viewer.add_composition(path)==OK and GSSkySettings.snapshot(sky)==morning,"adding a composition retains the active sky")
	controls.get_node("%Reset").pressed.emit()
	check(GSSkySettings.snapshot(sky)==baseline,"Restore uses the atmosphere last opened, independent of app startup")
	var document:Dictionary=JSON.parse_string(FileAccess.get_file_as_string(path))
	document.view.sky_looks["Island dusk"].dome.fog_start=600
	check(GSComposition.validate(document).has("error"),"malformed scene look is rejected before loading")
	document.view.erase("sky_looks")
	document.view.sky.erase("dome")
	check(not GSComposition.validate(document).has("error"),"legacy Sky3D scenes without cloud details remain valid")
	document.view.erase("sky")
	check(not GSComposition.validate(document).has("error"),"older scene files without Sky3D data remain valid")
	controls.get_node("%Reset").pressed.emit();await settle()
	root.get_texture().get_image().save_png("user://sky-controls-default.png")
	var empty:Control=load("res://modules/gaussian_splatting/UI/SkyControls.tscn").instantiate()
	root.add_child(empty);await settle()
	check(empty.get_node("%Unavailable").visible and not empty.get_node("%Content").visible,"a scene without Sky3D exposes an unavailable state without a crash")
	empty.free();scene.free();await process_frame
	print("SKY CONTROLS COMPLETE: ",failures.size()," failures")
	quit(0 if failures.is_empty() else 1)
