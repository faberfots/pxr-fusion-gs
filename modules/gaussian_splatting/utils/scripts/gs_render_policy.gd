extends RefCounted
## Owns adaptive resolution only. Quality presets own the requested scale and
## atlas. The renderer owns all device resources and the active scale.
enum Profile { AUTOMATIC, FIDELITY, BALANCED, RESPONSIVE }
const OPTIONS:=[
	["Automatic","Uses full resolution until a frame approaches the GPU limit.",0.94],
	["Maximum fidelity","Keeps the requested resolution. Move the camera if a frame exceeds capacity.",1.0],
	["Balanced","Reserves more GPU headroom for complex views.",0.78],
	["Maximum responsiveness","Reduces resolution sooner to keep dense views responsive.",0.60]
]
const MIN_SCALE:=0.25
const HEALTHY_SAMPLES:=6
var profile:=Profile.AUTOMATIC
var healthy:=0
var retries:=0
var limited:=false

func reset()->void:
	healthy=0
	retries=0
	limited=false

func sample(overflow:bool,pressure:float,current:float,requested:float)->float:
	var limit:float=OPTIONS[profile][2]
	if profile==Profile.FIDELITY:
		limited=overflow
		return requested
	if overflow or pressure>limit:
		healthy=0
		if current<=MIN_SCALE+0.001:
			limited=overflow
			return current
		limited=false
		return maxf(MIN_SCALE,snappedf(current*(0.72 if overflow else 0.88),0.01))
	limited=false
	if current>=requested-0.001:return requested
	# Require spare room at the next size, not only at the reduced size.
	var next:=minf(requested,current*1.2)
	healthy=healthy+1 if pressure*pow(next/current,2.0)<limit*0.8 else 0
	if healthy<HEALTHY_SAMPLES:return current
	healthy=0
	return next

func describe(current:float,requested:float)->String:
	if limited:return "Frame limit reached · move the camera or lower quality"
	if current<requested-0.001:
		return "Temporary resolution · %d%% of requested" % roundi(100.0*current/requested)
	return "Full requested resolution"
