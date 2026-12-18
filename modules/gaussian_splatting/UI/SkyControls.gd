extends VBoxContainer
## Bind authored controls to one viewer-owned atmosphere editing session.
var session:GSSkySession
var sky:Sky3D
var controls:Dictionary={}
var _dome:Dictionary={}
var _pages:=ButtonGroup.new()
var _page:="Sky"
var _last_tick:=0
var _message:=""
var _selected_look:=""
var _updating:=false

func _ready()->void:
	_bind.call_deferred()

func _bind()->void:
	if session:sky=session.sky
	var available:=is_instance_valid(sky)
	%Unavailable.visible=not available
	%Deck.visible=available
	$Scroll.visible=available
	%Content.visible=available
	if not available:return
	if not session:
		session=GSSkySession.new()
		session.bind(sky)
	_collect(%Deck)
	_collect(%Content)
	for button:Button in %Pages.get_children():
		button.button_group=_pages
		button.set_pressed_no_signal(button.text==_page)
		button.pressed.connect(_show_page.bind(button.text))
	%Preset.add_item("Jump to time")
	for title in GSSkySettings.TIMES:
		%Preset.add_item("%s · %02d:00" % [title,GSSkySettings.TIMES[title]])
		%Preset.set_item_metadata(%Preset.item_count-1,title)
	for title in ["Local sunrise","Local sunset"]:
		%Preset.add_item(title)
		%Preset.set_item_metadata(%Preset.item_count-1,title)
	%Preset.item_selected.connect(func(index:int):
		if index>0:
			_solar_result(session.preset(%Preset.get_item_metadata(index)))
	)
	%Looks.item_selected.connect(_choose_look)
	%Library.toggled.connect(func(on:bool):
		%NameRow.visible=on
		if on:
			%LookTitle.text=_selected_look if session.named_looks().has(_selected_look) else ""
			%LookTitle.grab_focus()
			%LookTitle.select_all()
		_sync()
	)
	%Store.pressed.connect(_save_look)
	%LookTitle.text_submitted.connect(func(_value):_save_look())
	%Delete.pressed.connect(_delete_look)
	%LookTitle.text_changed.connect(func(_text):_update_library_buttons())
	%Reset.pressed.connect(func():_finish(session.restore_scene()))
	%Activate.pressed.connect(func():
		if _page=="Clouds":
			if not sky.sky_enabled:session.change("sky_enabled",true)
			_change(true,"clouds_enabled")
		elif _page=="Fog":_change(true,"fog_enabled")
	)
	%MeshLight.pressed.connect(func():_finish(session.soft_lighting()))
	%Advanced.toggled.connect(func(on:bool):%AdvancedFields.visible=on)
	%Compare.button_down.connect(session.compare.bind(true))
	%Compare.button_up.connect(session.compare.bind(false))
	%Cancel.pressed.connect(session.cancel)
	%Apply.pressed.connect(session.keep)
	%Undo.pressed.connect(session.undo)
	%system_sync.toggled.connect(_change.bind("system_sync"))
	for field in ["Clock","Date"]+GSSkySettings.CALENDAR_RANGES.keys():
		var edit:=get_node("%"+field) as LineEdit
		edit.text_submitted.connect(func(_text):edit.release_focus())
		edit.focus_exited.connect(_submit.bind(edit,field))
	visibility_changed.connect(_visibility)
	session.refreshed.connect(_refresh)
	_refresh()

func _collect(parent:Node)->void:
	for child in parent.get_children():
		var field:=str(child.name)
		if field in GSSkySettings.BOOLS and child is BaseButton:
			controls[field]=child
			child.toggled.connect(_change.bind(field))
		elif child.has_meta("title") or field=="current_time":
			var slider:HSlider=child if field=="current_time" else child.get_node("Slider")
			var limits:Array
			if GSSkySettings.RANGES.has(field):
				controls[field]=slider
				limits=GSSkySettings.RANGES[field]
			else:
				_dome[field]=slider
				limits=GSSkySettings.DOME_RANGES.get(field,[0,360])
			slider.min_value=limits[0]
			slider.max_value=limits[1]
			if child!=slider:
				child.get_node("Heading/Label").text=child.get_meta("title")
				slider.tooltip_text=child.tooltip_text
				slider.step=child.get_meta("step")
			else:
				slider.max_value=1439.0/60.0
				slider.step=1.0/60.0
			slider.value_changed.connect(_change.bind(field))
		else:_collect(child)

func _visibility()->void:
	if not is_visible_in_tree():
		session.keep()
		%Library.button_pressed=false
		_message=""
	else:_sync()

func _notification(what:int)->void:
	if what==NOTIFICATION_WM_WINDOW_FOCUS_OUT and session:session.compare(false)

func _show_page(page:String)->void:
	_page=page
	_message=""
	for section:Control in %Content.get_children():section.visible=section.name==page
	$Scroll.scroll_vertical=0
	_sync()

func _finish(success:bool)->void:
	_message="" if success else "That change is unavailable. Check the allowed range."
	if success:_selected_look=""
	_sync()

func _solar_result(ok:bool)->void:
	_message="" if ok else "No matching sun angle on this date. Check Time for the location."
	if ok:_selected_look=""
	_sync()

func _change(value:Variant,field:String)->void:
	if _updating:return
	var ok:=session.change(field,value)
	_finish(ok)
	if not ok and field in ["fog_start","fog_end"]:
		_message="Start must be closer than the full fog distance."
		_sync()

func _submit(edit:LineEdit,field:String)->void:
	if _updating or not session.editable() or not edit.is_visible_in_tree():return
	var text:=edit.text.strip_edges()
	if text==edit.get_meta("display",""):return
	var ok:=false
	if field=="Clock":
		var parts:=text.split(":")
		if parts.size()==2 and parts[0].is_valid_int() and parts[1].is_valid_int():
			var hours:=int(parts[0])
			var minutes:=int(parts[1])
			if hours>=0 and hours<24 and minutes>=0 and minutes<60:
				ok=session.change("current_time",hours+minutes/60.0)
		_message="Enter a local time from 00:00 to 23:59."
	elif field=="Date":
		var parts:=text.split("-")
		if parts.size()==3 and parts[0].is_valid_int() and parts[1].is_valid_int() and parts[2].is_valid_int():
			ok=session.calendar({"year":int(parts[0]),"month":int(parts[1]),"day":int(parts[2])})
		_message="Enter a real date, for example 2028-02-29."
	else:
		var number:=text.replace(",",".")
		if number.is_valid_float():ok=session.calendar({field:float(number)})
		var bounds:Array=GSSkySettings.CALENDAR_RANGES[field]
		_message="Enter a value between %s and %s." % bounds
	if ok:
		_message=""
		_selected_look=""
	_sync()

func _save_look()->void:
	var title:String=%LookTitle.text.strip_edges()
	if session.store_look(title):
		_selected_look=title
		%Library.button_pressed=false
		_message="Look added. Save the scene to keep it on disk."
	else:_message="Choose a unique name. Each scene holds up to %d looks." % GSSkySettings.MAX_LOOKS
	_sync()

func _delete_look()->void:
	if %LookTitle.text!=_selected_look:return
	if session.delete_look(_selected_look):
		_selected_look=""
		%Library.button_pressed=false
		_message="Look removed. Cancel to recover it."
	_sync()

func _choose_look(index:int)->void:
	if index<=0:
		_selected_look=""
	else:
		var title:String=%Looks.get_item_text(index)
		if session.apply_look(title):
			_selected_look=title
			_message=""
		elif title=="Golden Hour" and session.editable():_solar_result(false)
	%LookTitle.text=_selected_look if session.named_looks().has(_selected_look) else ""
	_sync()

func _update_library_buttons()->void:
	var saved:bool=session.named_looks().has(_selected_look) and %LookTitle.text==_selected_look
	%Delete.disabled=not session.editable() or not saved
	%Store.disabled=not session.editable() or saved or %LookTitle.text.strip_edges().is_empty()

func _refresh()->void:
	if not session.dirty() or session.busy:
		_message=""
		_selected_look=""
	%Looks.clear()
	%Looks.add_item("Atmosphere")
	for title in GSSkySettings.LOOKS.keys()+session.named_looks().keys():%Looks.add_item(title)
	_sync()

func _process(_delta:float)->void:
	if not is_visible_in_tree() or not is_instance_valid(sky) or controls.is_empty():return
	var now:=Time.get_ticks_msec()
	if now-_last_tick<150:return
	_last_tick=now
	_sync()

func _display(edit:LineEdit,value:String,enabled:bool)->void:
	edit.editable=enabled
	if not edit.has_focus() and (edit.text!=value or not edit.has_meta("display")):
		edit.text=value
		edit.set_meta("display",value)

func _value_text(field:String,value:float)->String:
	if field.ends_with("_direction"):return "%03d°" % roundi(value)
	if field.ends_with("_coverage") or field.ends_with("_opacity") or field=="sky_contribution":return "%d%%" % roundi(value*100)
	if field in ["fog_start","fog_end"]:return "%d m" % roundi(value)
	if field=="fog_density":return "%.4f" % value
	if field.ends_with("_speed") or field=="clouds_cumulus_thickness" or field=="update_interval":return "%.3f" % value
	return "%.2f" % value

func _slider(slider:HSlider,field:String,value:float,enabled:bool)->void:
	slider.editable=enabled
	slider.set_value_no_signal(value)
	if field!="current_time":
		var label:Label=slider.get_parent().get_node("Heading/Value")
		label.text=_value_text(field,value)

func _sync()->void:
	if _updating or not is_instance_valid(sky) or controls.is_empty():return
	_updating=true
	var edit:=session.editable()
	var active:=edit and sky.sky3d_enabled
	var clouds:=active and sky.sky_enabled and sky.clouds_enabled
	var synced:=sky.tod!=null and sky.tod.system_sync
	var minutes:=clampi(roundi(sky.current_time*60.0),0,1439)
	_display(%Clock,"%02d:%02d" % [minutes/60,minutes%60],active)
	var driver:="PAUSED"
	if not sky.sky3d_enabled:driver="OFF"
	elif sky.enable_game_time:driver="SYSTEM" if synced else "LIVE"
	%State.text=driver+" · "+("DAY" if sky.is_day() else "NIGHT")
	for field:String in controls:
		var control:Control=controls[field]
		var enabled:=active
		if field=="sky3d_enabled":enabled=edit
		if field=="clouds_enabled":enabled=active and sky.sky_enabled
		if field=="cloud_intensity":enabled=clouds
		if field=="minutes_per_day":enabled=active and not synced
		if field.begins_with("auto_exposure_"):enabled=active and sky.auto_exposure
		if control is BaseButton:
			control.disabled=not enabled
			control.set_pressed_no_signal(sky.get(field))
		else:_slider(control,field,sky.get(field),enabled)
	if sky.sky:
		for field:String in _dome:
			var value:float=GSSkySettings.bearing(sky.sky,field) if field.ends_with("_direction") else sky.sky.get(field)
			_slider(_dome[field],field,value,(active and sky.fog_enabled) if field.begins_with("fog_") else clouds)
	if sky.tod:
		%system_sync.disabled=not active
		%system_sync.set_pressed_no_signal(synced)
		_display(%Date,"%04d-%02d-%02d" % [sky.tod.year,sky.tod.month,sky.tod.day],active and not synced)
		for field:String in GSSkySettings.CALENDAR_RANGES:_display(get_node("%"+field),str(sky.tod.get(field)),active)
	%Preset.disabled=not active
	%Preset.select(0)
	if not sky.enable_game_time:
		for index in range(1,GSSkySettings.TIMES.size()+1):
			if is_equal_approx(sky.current_time,GSSkySettings.TIMES[%Preset.get_item_metadata(index)]):%Preset.select(index)
	%Looks.disabled=not edit
	%Looks.select(0)
	for index in range(1,%Looks.item_count):
		if %Looks.get_item_text(index)==_selected_look:%Looks.select(index)
	%Reset.disabled=not edit
	%MeshLight.disabled=not active
	%Library.disabled=not edit
	if %NameRow.visible:_update_library_buttons()
	%Activate.visible=active and ((_page=="Clouds" and not clouds) or (_page=="Fog" and not sky.fog_enabled))
	%Activate.text="Enable fog" if _page=="Fog" else ("Enable clouds" if sky.sky_enabled else "Enable sky and clouds")
	%Actions.visible=session.dirty() or session.can_undo()
	%Compare.visible=session.dirty()
	%Cancel.visible=session.dirty()
	%Apply.visible=session.dirty()
	%Undo.visible=session.can_undo()
	%Cancel.disabled=not edit
	%Apply.disabled=not edit
	var note:=_message
	if session.read_only:note="View only · atmosphere editing is locked."
	elif session.busy:note="Finishing a scene operation…"
	elif session.comparing():note="Original atmosphere · release to return."
	elif not sky.sky3d_enabled:note="Enable Sky3D in Sky to adjust the environment."
	%Feedback.text=note
	%Feedback.visible=not note.is_empty()
	_updating=false
