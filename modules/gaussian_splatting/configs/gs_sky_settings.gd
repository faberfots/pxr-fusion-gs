class_name GSSkySettings
extends RefCounted
## Whitelisted serialization and commands. Sky3D remains the sole live state owner.
const BOOLS=["sky3d_enabled","sky_enabled","clouds_enabled","lights_enabled","fog_enabled","enable_game_time","auto_exposure","night_ambient","show_azimuthal_grid","show_equatorial_grid"]
const RANGES={
	"current_time":[0.0,23.99999],"minutes_per_day":[-1440.0,1440.0],"update_interval":[0.016,10.0],
	"camera_exposure":[0.0,16.0],"tonemap_exposure":[0.0,16.0],"skydome_energy":[0.0,16.0],
	"cloud_intensity":[0.0,16.0],"sun_energy":[0.0,16.0],"sun_shadow_opacity":[0.0,1.0],
	"sky_contribution":[0.0,1.0],"ambient_energy":[0.0,16.0],
	"auto_exposure_scale":[0.01,16.0],"auto_exposure_min":[0.0,1600.0],"auto_exposure_max":[30.0,64000.0],"auto_exposure_speed":[0.1,64.0],
	"moon_energy":[0.0,16.0],"moon_shadow_opacity":[0.0,1.0],"night_ambient_min":[0.0,1.0],"ambient_tween_time":[0.0,30.0]}
const TIMES={"Morning":8.0,"Daylight":12.0,"Sunset":18.0,"Night":23.0}
const DOME_RANGES={
	"clouds_coverage":[0.0,1.0], "clouds_thickness":[0.01,8.0], "clouds_speed":[-1.0,1.0],
	"clouds_cumulus_coverage":[0.0,1.0], "clouds_cumulus_thickness":[0.001,0.2],
	"clouds_cumulus_speed":[-1.0,1.0], "fog_density":[0.0,0.1],
	"fog_start":[0.0,5000.0], "fog_end":[0.0,5000.0]
}
const CALENDAR_RANGES={"latitude":[-90,90],"longitude":[-180,180],"utc":[-12,14]}
const LOOKS={
	"Clear Morning":{"time":8.0,"high":0.16,"low":0.12,"sun":1.1,"ambient":1.0},
	"Overcast":{"time":12.0,"high":0.86,"low":0.88,"sun":0.45,"ambient":1.15},
	"Golden Hour":{"high":0.26,"low":0.35,"sun":1.25,"ambient":0.85},
	"Moonlit Night":{"time":23.0,"high":0.1,"low":0.18,"sun":1.0,"ambient":0.65}
}
const MAX_LOOKS=12
const PAUSED_LAYERS=&"_pxr_sky_paused_layers"
const LAYERS=["clouds_enabled","lights_enabled","fog_enabled","sky_enabled","enable_game_time"]

## Find the requested solar elevation using the installed plugin and the scene's
## calendar. These detached nodes have no scene, timers, lights or GPU resources.
## Run only on an explicit shortcut, never during frame updates or slider drags.
static func solar_time(sky:Sky3D,rising:bool,elevation:float=0.0)->float:
	if not is_instance_valid(sky) or not sky.tod:return -1.0
	var clock:=TimeOfDay.new()
	clock.compute_moon_coords=false
	clock.compute_deep_space_coords=false
	for field in ["year","month","day","latitude","longitude","utc","celestials_calculations"]:
		clock.set(field,sky.tod.get(field))
	var dome:=Skydome.new()
	clock.add_child(dome)
	clock.dome_path=NodePath(str(dome.name))
	var crossing:=-1.0
	clock.total_hours=0.0
	var target:=90.0-elevation
	var was_above:=absf(dome.sun_altitude)<=target
	for step in range(1,97):
		var high:=mini(step*15,1439)
		clock.total_hours=high/60.0
		var above:=absf(dome.sun_altitude)<=target
		if above!=was_above and above==rising:
			var low:=(step-1)*15
			while high-low>1:
				var mid:=(low+high)>>1
				clock.total_hours=mid/60.0
				if (absf(dome.sun_altitude)<=target)==rising:high=mid
				else:low=mid
			crossing=high/60.0
			break
		was_above=above
	clock.free()
	return crossing

static func valid_looks(looks:Variant)->bool:
	if not looks is Dictionary or looks.size()>MAX_LOOKS:return false
	for title in looks:
		if not title is String or title.is_empty() or title.length()>32 or title.strip_edges()!=title or title in LOOKS or title=="Atmosphere":return false
		for character in title:
			if character.unicode_at(0)<32:return false
		if not valid(looks[title]) or looks[title].is_empty():return false
	return true

static func look(sky:Sky3D,title:String)->Dictionary:
	if not LOOKS.has(title) or not is_instance_valid(sky) or not sky.sky:return {}
	var result:=snapshot(sky)
	result.erase("paused_layers")
	var style:Dictionary=LOOKS[title]
	var hour:float=solar_time(sky,false,7.0) if title=="Golden Hour" else style.time
	if hour<0:return {}
	result.merge({"sky3d_enabled":true,"sky_enabled":true,"lights_enabled":true,
		"clouds_enabled":true,"fog_enabled":false,"current_time":hour,"enable_game_time":false,
		"sky_contribution":0.7,
		"sun_energy":style.sun,"ambient_energy":style.ambient,"moon_energy":0.65 if title=="Moonlit Night" else 0.3},true)
	result.dome.clouds_coverage=style.high
	result.dome.clouds_cumulus_coverage=style.low
	if result.has("calendar"):result.calendar.system_sync=false
	return result

static func _dome_snapshot(dome:Skydome)->Dictionary:
	var result:Dictionary={}
	for field in DOME_RANGES:result[field]=dome.get(field)
	# Save the original vectors, including the vertical component and wind magnitude.
	var high:=dome.clouds_direction
	var low:=dome.clouds_cumulus_direction
	result.clouds_direction=[high.x,high.y]
	result.clouds_cumulus_direction=[low.x,low.y,low.z]
	return result

static func _valid_dome(dome:Variant)->bool:
	if not dome is Dictionary:return false
	for field in DOME_RANGES:
		var bounds:Array=DOME_RANGES[field]
		if not number(dome.get(field),bounds[0],bounds[1]):return false
	for key in ["clouds_direction","clouds_cumulus_direction"]:
		var components:Variant=dome.get(key)
		if not components is Array or components.size()!=(2 if key=="clouds_direction" else 3):return false
		for component in components:
			if not number(component,-1000,1000):return false
	return dome.fog_start<dome.fog_end

static func bearing(dome:Skydome,field:String)->float:
	var low:=dome.clouds_cumulus_direction
	var wind:=dome.clouds_direction if field=="clouds_direction" else Vector2(low.x,low.z)
	return fposmod(rad_to_deg(wind.angle()),360.0)

static func set_dome(sky:Sky3D,field:String,value:Variant)->bool:
	if not is_instance_valid(sky) or not sky.sky:return false
	var dome:=sky.sky
	if field=="clouds_direction" or field=="clouds_cumulus_direction":
		if not number(value,0,360):return false
		var direction:=Vector2.from_angle(deg_to_rad(value))
		if field=="clouds_direction":
			var length:=dome.clouds_direction.length()
			dome.clouds_direction=direction*(length if length>0 else 1.0)
		else:
			var wind:=dome.clouds_cumulus_direction
			var length:=Vector2(wind.x,wind.z).length()
			direction*=length if length>0 else 1.0
			dome.clouds_cumulus_direction=Vector3(direction.x,wind.y,direction.y)
		return true
	if not DOME_RANGES.has(field) or not number(value,DOME_RANGES[field][0],DOME_RANGES[field][1]):return false
	if field=="fog_start" and value>=dome.fog_end:return false
	if field=="fog_end" and value<=dome.fog_start:return false
	dome.set(field,value)
	return true

static func soft_mesh_lighting(sky:Sky3D,only_defaults:bool=false)->bool:
	if not is_instance_valid(sky):return false
	if only_defaults and (not is_equal_approx(sky.sky_contribution,1.0) or not is_equal_approx(sky.ambient_energy,1.0) or not sky.sky_enabled or not sky.lights_enabled):return false
	# The Sky3D radiance path can leave fully shadowed native materials black.
	# Blend its existing ambient color through the existing live owner instead.
	sky.sky_contribution=0.7;sky.ambient_energy=1.0
	return true
static func node(viewer:Node)->Sky3D:
	if is_instance_valid(viewer.shadow_light):return viewer.shadow_light.get_parent() as Sky3D
	return viewer.get_node_or_null("../Sky3D") as Sky3D if viewer.get_parent() else null
static func snapshot(sky:Sky3D)->Dictionary:
	if not is_instance_valid(sky):return {}
	var result:Dictionary={}
	for field in BOOLS+RANGES.keys():result[field]=sky.get(field)
	if not sky.sky3d_enabled and sky.has_meta(PAUSED_LAYERS):
		result.paused_layers=sky.get_meta(PAUSED_LAYERS).duplicate()
	if sky.sky:result.dome=_dome_snapshot(sky.sky)
	var tod:=sky.get_node_or_null("TimeOfDay") as TimeOfDay
	if tod:
		result.calendar={"year":tod.year,"month":tod.month,"day":tod.day,"latitude":tod.latitude,"longitude":tod.longitude,"utc":tod.utc,"system_sync":tod.system_sync}
	return result
static func number(value:Variant,minimum:float,maximum:float)->bool:
	return typeof(value) in [TYPE_INT,TYPE_FLOAT] and is_finite(float(value)) and value>=minimum and value<=maximum
static func valid(settings:Variant)->bool:
	if not settings is Dictionary:return false
	if settings.is_empty():return true
	if settings.has("paused_layers"):
		if not settings.paused_layers is Dictionary or settings.paused_layers.size()!=LAYERS.size():return false
		for key in LAYERS:
			if not settings.paused_layers.get(key) is bool:return false
	if settings.has("dome") and not _valid_dome(settings.dome):return false
	for field in BOOLS:
		if not settings.get(field) is bool:return false
	for field in RANGES:
		if not number(settings.get(field),RANGES[field][0],RANGES[field][1]):return false
	if settings.auto_exposure_min>settings.auto_exposure_max:return false
	if settings.has("calendar"):
		var date:Variant=settings.calendar
		if not date is Dictionary or not date.get("system_sync") is bool:return false
		for field in ["year","month","day"]:
			var limits:Dictionary={"year":[-9999,9999],"month":[1,12],"day":[1,31]}
			if not number(date.get(field),limits[field][0],limits[field][1]) or date[field]!=floor(date[field]):return false
		var days:=29 if DateTimeUtil.compute_leap_year(int(date.year)) else 28
		if int(date.month)!=2:days=31 if int(date.month) in [1,3,5,7,8,10,12] else 30
		if date.day>days:return false
		for key in CALENDAR_RANGES:
			if not number(date.get(key),CALENDAR_RANGES[key][0],CALENDAR_RANGES[key][1]):return false
	return true
static func set_value(sky:Sky3D,field:String,value:Variant)->bool:
	if not is_instance_valid(sky):return false
	if field in BOOLS:
		if not value is bool:return false
	elif RANGES.has(field):
		if not number(value,RANGES[field][0],RANGES[field][1]):return false
		if field=="auto_exposure_min" and value>sky.auto_exposure_max:return false
		if field=="auto_exposure_max" and value<sky.auto_exposure_min:return false
	else:return false
	if field=="current_time":
		sky.enable_game_time=false
		if sky.tod:sky.tod.system_sync=false
	if field=="sky3d_enabled":
		# The plugin's master switch otherwise turns every layer (including fog)
		# on when re-enabled. Only store preferences while the layers are off.
		if value==sky.sky3d_enabled:return true
		if not value:
			var layers:Dictionary={}
			for key in LAYERS:layers[key]=sky.get(key)
			sky.set_meta(PAUSED_LAYERS,layers)
			sky.sky3d_enabled=false
			sky.enable_game_time=false
		else:
			sky.sky3d_enabled=true
			if sky.has_meta(PAUSED_LAYERS):
				var layers:Dictionary=sky.get_meta(PAUSED_LAYERS)
				for key in LAYERS:sky.set(key,layers[key])
				sky.remove_meta(PAUSED_LAYERS)
		return true
	sky.set(field,value)
	if field=="current_time" and sky.is_inside_tree():sky.update_day_night()
	if field=="clouds_enabled" and not sky.sky_enabled:sky.sky_enabled=false
	return true
static func apply(sky:Sky3D,settings:Dictionary)->bool:
	if not is_instance_valid(sky) or not valid(settings):return false
	if settings.is_empty():return true
	if settings.has("dome") and not sky.sky:return false
	sky.enable_game_time=false
	if sky.has_meta(PAUSED_LAYERS):sky.remove_meta(PAUSED_LAYERS)
	if not settings.sky3d_enabled and settings.has("paused_layers"):
		sky.set_meta(PAUSED_LAYERS,settings.paused_layers.duplicate())
	sky.sky3d_enabled=settings.sky3d_enabled
	var tod:=sky.get_node_or_null("TimeOfDay") as TimeOfDay
	if tod and settings.has("calendar"):
		# Set day to one before changing month/year to avoid rollover from the old date.
		tod.day=1
		for field in ["year","month","day","latitude","longitude","utc","system_sync"]:tod.set(field,settings.calendar[field])
	for field in RANGES:sky.set(field,settings[field])
	if settings.has("dome"):
		var dome:Dictionary=settings.dome
		for field in DOME_RANGES:sky.sky.set(field,dome[field])
		var high:Array=dome.clouds_direction
		var low:Array=dome.clouds_cumulus_direction
		sky.sky.clouds_direction=Vector2(high[0],high[1])
		sky.sky.clouds_cumulus_direction=Vector3(low[0],low[1],low[2])
	for field in BOOLS:
		if field not in ["sky3d_enabled","enable_game_time","sky_enabled"]:sky.set(field,settings[field])
	sky.sky_enabled=settings.sky_enabled
	sky.enable_game_time=settings.enable_game_time and sky.sky3d_enabled
	if sky.is_inside_tree():sky.update_day_night()
	return true
static func preset(sky:Sky3D,label:String)->bool:
	if not is_instance_valid(sky) or not TIMES.has(label):return false
	return set_value(sky,"current_time",TIMES[label])
