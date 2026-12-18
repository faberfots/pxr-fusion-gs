class_name GSSkySession
extends RefCounted
## Local scene editing. Sky3D owns every live value. Snapshots only exist for
## restoring the scene, named looks and reversible editing. No AI grant is implied.
signal refreshed

var sky:Sky3D
var read_only:=false:
	set(value):
		if value and not read_only:cancel()
		read_only=value
		refreshed.emit()
var busy:=false
var _original:Dictionary={}
var _looks:Dictionary={}
var _before:Dictionary={}
var _undo:Dictionary={}
var _preview:Dictionary={}

func bind(node:Sky3D)->void:
	sky=node
	replace_scene({})

func replace_scene(looks:Dictionary)->void:
	_original=GSSkySettings.snapshot(sky)
	_looks=looks.duplicate(true)
	_before={}
	_undo={}
	_preview={}
	refreshed.emit()

func named_looks()->Dictionary:
	return _looks.duplicate(true)

func editable()->bool:
	return is_instance_valid(sky) and not read_only and not busy and not comparing()

func dirty()->bool:return not _before.is_empty()
func comparing()->bool:return not _preview.is_empty()
func can_undo()->bool:return not _undo.is_empty() and not dirty() and editable()

func _snapshot()->Dictionary:
	return {"state":GSSkySettings.snapshot(sky),"looks":named_looks()}

func _restore(data:Dictionary)->void:
	if data.is_empty() or not is_instance_valid(sky):return
	GSSkySettings.apply(sky,data.state)
	_looks=data.looks.duplicate(true)

func _remember(before:Dictionary)->void:
	if not dirty():
		_before=before
		refreshed.emit()

func change(field:String,value:Variant)->bool:
	if not editable():return false
	var before:Dictionary={} if dirty() else _snapshot()
	var ok:=false
	if field in GSSkySettings.DOME_RANGES or field in ["clouds_direction","clouds_cumulus_direction"]:
		ok=GSSkySettings.set_dome(sky,field,value)
	elif field=="system_sync" and sky.tod and value is bool:
		sky.tod.system_sync=value
		sky.enable_game_time=value
		ok=true
	elif field=="enable_game_time" and value is bool:
		if sky.tod:sky.tod.system_sync=false
		ok=GSSkySettings.set_value(sky,field,value)
	else:
		ok=GSSkySettings.set_value(sky,field,value)
	if ok:_remember(before)
	return ok

func calendar(values:Dictionary)->bool:
	if not editable() or not sky.tod:return false
	var state:=GSSkySettings.snapshot(sky)
	for key in values:
		if key not in ["year","month","day"] and not GSSkySettings.CALENDAR_RANGES.has(key):return false
		state.calendar[key]=values[key]
	if values.has("day") or values.has("month") or values.has("year"):
		state.calendar.system_sync=false
		state.enable_game_time=false
	return _apply(state)

func _apply(state:Dictionary)->bool:
	if not editable() or state.is_empty():return false
	var before:Dictionary={} if dirty() else _snapshot()
	if not GSSkySettings.apply(sky,state):return false
	_remember(before)
	return true

func restore_scene()->bool:return _apply(_original)

func soft_lighting()->bool:
	if not editable():return false
	var before:=_snapshot()
	if not GSSkySettings.soft_mesh_lighting(sky):return false
	_remember(before)
	return true

func preset(title:String)->bool:
	if not editable():return false
	if title in ["Local sunrise","Local sunset"]:
		var hour:=GSSkySettings.solar_time(sky,title=="Local sunrise")
		return hour>=0 and change("current_time",hour)
	if GSSkySettings.TIMES.has(title):return change("current_time",GSSkySettings.TIMES[title])
	return false

func apply_look(title:String)->bool:
	if not editable():return false
	if _looks.has(title):return _apply(_looks[title])
	return _apply(GSSkySettings.look(sky,title))

func store_look(title:String)->bool:
	if not editable() or _looks.has(title):return false
	var candidate:=named_looks()
	candidate[title]=GSSkySettings.snapshot(sky)
	if not GSSkySettings.valid_looks(candidate):return false
	_remember(_snapshot())
	_looks=candidate
	refreshed.emit()
	return true

func delete_look(title:String)->bool:
	if not editable() or not _looks.has(title):return false
	_remember(_snapshot())
	_looks.erase(title)
	refreshed.emit()
	return true

func compare(held:bool)->void:
	if held:
		if not dirty() or not editable():return
		_preview=GSSkySettings.snapshot(sky)
		GSSkySettings.apply(sky,_before.state)
		sky.enable_game_time=false
	elif comparing():
		if is_instance_valid(sky):GSSkySettings.apply(sky,_preview)
		_preview={}
	else:return
	refreshed.emit()

func cancel()->void:
	if not dirty():return
	_preview={}
	_restore(_before)
	_before={}
	refreshed.emit()

func keep()->void:
	compare(false)
	if not dirty() or not editable():return
	_undo=_before
	_before={}
	refreshed.emit()

func undo()->void:
	if not can_undo():return
	_restore(_undo)
	_undo={}
	refreshed.emit()

func on_composition(active:bool)->void:
	# A held comparison must never be serialized or carried into another scene.
	if active:keep()
	busy=active
	refreshed.emit()
