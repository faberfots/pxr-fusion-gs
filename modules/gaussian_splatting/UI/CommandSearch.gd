extends CanvasLayer
## Search is a view of existing controls. The original owner handles each action.
var _viewer:GaussianSplattingViewer
var _commands:Dictionary={}
var _index:=0

func bind(dock:GSCommandDock,viewer:GaussianSplattingViewer,open_sky:Callable)->void:
	_viewer=viewer
	for id in dock.COMMANDS:
		var button:Button=dock.get_node("%"+id)
		_commands[id]={"name":dock.COMMANDS[id],"button":button,"action":button.pressed.emit}
	_commands["SkyTime"]={"name":"Sky & time","button":dock.get_node("%LightingButton"),"action":open_sky,"help":"Sky3D · clouds, fog, daylight, sunset and atmosphere · Ctrl+Shift+L"}
	%Query.text_changed.connect(_filter)
	%Results.item_clicked.connect(func(index,_point,mouse):
		if mouse==MOUSE_BUTTON_LEFT:_activate(index)
	)
	%Dismiss.pressed.connect(close)
	%Shade.gui_input.connect(func(event):
		if event is InputEventMouseButton and event.pressed:close()
	)
	get_viewport().size_changed.connect(_layout)
	GSUiScale.apply(%Card)

func _layout()->void:
	if not visible:return
	var available:=get_viewport().get_visible_rect().size
	%Card.size=((available-Vector2(36,36))/GSUiScale.FACTOR).min(Vector2(650,548))
	%Card.position=((available-GSUiScale.extent(%Card))*Vector2(0.5,0.36)).round()

func open()->void:
	_viewer.set_camera_blocker("command_search",true)
	show()
	_layout()
	%Query.clear()
	_filter("")
	%Query.grab_focus()
	%Query.edit()

func close()->void:
	hide()
	%Query.release_focus()
	if is_instance_valid(_viewer):_viewer.set_camera_blocker("command_search",false)

func _exit_tree()->void:
	if is_instance_valid(_viewer):_viewer.set_camera_blocker("command_search",false)

func _reason(entry:Dictionary)->String:
	if entry.button.disabled or _viewer.composition_busy or _viewer.placement_active or _viewer.model_navigation_active:
		return "Finish the current operation to use this command."
	return ""

func _filter(text:String)->void:
	%Results.clear()
	var query:=text.to_lower().strip_edges()
	var matches:Array=[]
	for id in _commands:
		var entry:Dictionary=_commands[id]
		var title:String=entry.name.to_lower()
		var help:String=entry.get("help",entry.button.tooltip_text)
		var terms:String=(title+" "+help+" "+entry.button.get_node("Caption").text).to_lower()
		var rank:=0 if query.is_empty() or title.begins_with(query) else (1 if terms.contains(query) else 2)
		if rank==2 and not query.is_subsequence_of(title):continue
		matches.append({"id":id,"rank":rank,"order":matches.size()})
	matches.sort_custom(func(a,b):return a.rank<b.rank if a.rank!=b.rank else a.order<b.order)
	for match_item in matches:
		var entry:Dictionary=_commands[match_item.id]
		var index:int=%Results.add_item(entry.name,entry.button.get_node("Glyph").texture)
		%Results.set_item_metadata(index,match_item.id)
		%Results.set_item_tooltip_enabled(index,false)
		if not _reason(entry).is_empty():%Results.set_item_custom_fg_color(index,Color("8796a2"))
	%Count.text="%02d" % matches.size()
	_select(0)

func _select(index:int)->void:
	if %Results.item_count==0:
		%Help.text="No matches. Try camera, sky or import."
		return
	_index=posmod(index,%Results.item_count)
	%Results.select(_index)
	%Results.ensure_current_is_visible()
	var entry:Dictionary=_commands[%Results.get_item_metadata(_index)]
	var reason:=_reason(entry)
	%Help.text=entry.get("help",entry.button.tooltip_text) if reason.is_empty() else reason

func _activate(index:int)->void:
	if %Results.item_count==0:return
	_select(index)
	var entry:Dictionary=_commands[%Results.get_item_metadata(_index)]
	if not _reason(entry).is_empty():return
	close()
	entry.action.call()

func _input(event:InputEvent)->void:
	if not visible or not event is InputEventKey or not event.pressed:return
	match event.keycode:
		KEY_ESCAPE:close()
		KEY_UP:_select(_index-1)
		KEY_DOWN:_select(_index+1)
		KEY_ENTER,KEY_KP_ENTER:_activate(_index)
		_:return
	get_viewport().set_input_as_handled()
