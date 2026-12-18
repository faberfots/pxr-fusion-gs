class_name GSComposition
extends RefCounted
## Versioned data-only composition codec. The viewer owns live state and transactions.
const FORMAT := "PXRFusion GS scene"
const VERSION := 2
const HASH_CHUNK := 4 * 1024 * 1024
const MAX_DOCUMENT_BYTES:=16*1024*1024
const MAX_MODELS:=16384
var cancelled := false
var checkpoint:GSAtlasMigration
var _hash_job:GSFileHashJob
var profile:Dictionary={}
# Only the interactive recovery dialog supplies a preview. Scene JSON never
# supplies replacement paths. The original fingerprints remain authoritative.
var approved_links:Dictionary={}
signal completed(result:Dictionary)
var _completed:=false
var _staged_meshes:Array[GSSceneMesh]=[]
var _copied_files:Array[String]=[]
# Keep asynchronous IO alive until cancellation drains, even after its viewer exits.
static var _active:Dictionary={}

func begin(viewer:Node,path:String,opening:bool,adding:bool=false,include_assets:bool=false)->void:
	if cancelled or not is_instance_valid(viewer):
		finish(failure("Scene operation cancelled.",ERR_SKIP));return
	var identity:=get_instance_id()
	_active[identity]=self
	var result:Dictionary
	if adding:result=await append(viewer,path)
	else:result=await open(viewer,path) if opening else await save(viewer,path,include_assets)
	finish(result)
	_active.erase(identity)
func finish(result:Dictionary)->void:
	if result.has("error"):
		var open_files:Array[String]=[]
		for path in _copied_files:
			if FileAccess.file_exists(path) and DirAccess.remove_absolute(path)!=OK:open_files.append(path)
		_copied_files=open_files # Retry after a cancelled copy closes its file handles.
	else:_copied_files.clear()
	if _completed:return
	for mesh in _staged_meshes:
		if is_instance_valid(mesh) and not mesh.is_inside_tree():mesh.free()
	_staged_meshes.clear()
	_completed=true;completed.emit(result)
func cancel()->void:
	cancelled=true
	if _hash_job:_hash_job.cancel();_hash_job.join()
	if checkpoint:checkpoint.cancelled=true;checkpoint.dispose()
	finish(failure("Scene operation cancelled.",ERR_SKIP))

class CompositionCheckpoint extends GSAtlasMigration:
	func _read_chunk(rasterizer:GaussianSplattingRasterizer,offset:int,size:int,_tree:SceneTree)->PackedByteArray:
		# Read one bounded chunk without retaining a GPU callback past viewer teardown.
		# The inherited checkpoint still yields to the UI between chunks.
		if cancelled:return PackedByteArray()
		return rasterizer._sync(func():return rasterizer.context.device.buffer_get_data(rasterizer.descriptors.splats.rid,offset,size))

## One ownership transfer for scene documents, single-file imports and placement.
## Keep resident blocks when there is room. A verified checkpoint allows a
## full-size replacement even when two scenes cannot fit at once.
class SceneBackup:
	var records:Dictionary
	var meshes:Dictionary
	var visibility:Dictionary={}
	var free_ids:Array[int]
	var selection:Array
	var undo:Array[Dictionary]
	var redo:Array[Dictionary]
	var initial:bool
	var mode:int
	var rendering:bool
	var disk:GSAtlasMigration
	var parked:=false
	var pending:Node3D

	func _init(viewer:Node,checkpoint_file:GSAtlasMigration=null)->void:
		records=viewer._records
		meshes=viewer._mesh_models
		free_ids=viewer._free_instance_ids.duplicate()
		selection=viewer.selected_model_ids.duplicate()
		undo=viewer._transform_undo.duplicate()
		redo=viewer._transform_redo.duplicate()
		initial=viewer._initial_framing
		mode=viewer.current_scene_mode
		rendering=viewer.is_rendering()
		disk=checkpoint_file

	func park(viewer:Node)->void:
		parked=true
		viewer.cancel_asset_edits()
		viewer._generation+=1
		viewer._asset_picks.clear()
		viewer._selection_pick_request=-1
		viewer.rasterizer.cancel_pick()
		viewer._records={}
		viewer._mesh_models={}
		viewer.select_model_id("")
		viewer._transform_undo.clear()
		viewer._transform_redo.clear()
		for ref in meshes.values():
			var mesh:Node3D=ref.get_ref()
			if is_instance_valid(mesh):
				visibility[mesh.get_instance_id()]=mesh.visible
				mesh.hide()
		if disk:
			viewer.rasterizer.clear_gpu_memory()
			viewer._free_instance_ids.clear()
			for id in range(viewer.config.memory_max_instances,0,-1):viewer._free_instance_ids.append(id)
		else:
			for record in records.values():
				if record.status=="loaded":
					viewer.rasterizer.update_instance_transform(record.instance_id,record.transform,false)
		viewer._initial_framing=false
		viewer._force_redraw=true

	func commit(viewer:Node)->void:
		for record in records.values():
			var node:Node=record.node.get_ref()
			if not disk:viewer._release_record(record)
			if is_instance_valid(node):node.queue_free()
		for ref in meshes.values():
			var mesh:Node=ref.get_ref()
			if is_instance_valid(mesh):
				if viewer._mesh_edit_guard:viewer._mesh_edit_guard.remove_model(mesh)
				mesh.queue_free()
		if disk:disk.dispose()

	func rollback(viewer:Node)->Dictionary:
		viewer._composition_restoring=true
		viewer._cancel_job()
		viewer._pending.clear()
		viewer.rasterizer.cancel_pick()
		viewer._generation+=1
		for ref in viewer._mesh_models.values():
			var mesh:Node=ref.get_ref()
			if is_instance_valid(mesh):
				if viewer._mesh_edit_guard:viewer._mesh_edit_guard.remove_model(mesh)
				mesh.queue_free()
		for record in viewer._records.values():
			var node:Node=record.node.get_ref()
			if not disk:viewer._release_record(record)
			if is_instance_valid(node):node.queue_free()
		viewer._records={}
		viewer._mesh_models={}
		var restored:Dictionary={}
		if disk:
			viewer.rasterizer.clear_gpu_memory()
			restored=await disk.restore(viewer.rasterizer,records,viewer.get_tree(),false)
			if not is_instance_valid(viewer) or viewer._closing or disk.cancelled:
				return GSComposition.failure("Scene operation cancelled.",ERR_SKIP)
		viewer._records=records
		viewer._free_instance_ids=free_ids
		viewer._mesh_models=meshes
		for ref in meshes.values():
			var mesh:Node3D=ref.get_ref()
			if is_instance_valid(mesh):mesh.visible=visibility[mesh.get_instance_id()]
		if restored.has("error"):
			var recovery:=ProjectSettings.globalize_path(disk.path)
			disk.path=""
			viewer._composition_restoring=false
			return GSComposition.failure("GPU recovery failed. Resident checkpoint retained at "+recovery,restored.error)
		for record in records.values():
			var node:GaussianSplat=record.node.get_ref()
			if not is_instance_valid(node) or record.status!="loaded":continue
			if disk:
				var destination:Dictionary=restored.mapping[node.model_id]
				record.offset=destination.offset
				record.instance_id=destination.instance_id
				node.buffer_offset=destination.offset
			viewer.rasterizer.update_instance_transform(record.instance_id,node.global_transform,node.is_visible_in_tree())
		viewer._transform_undo=undo
		viewer._transform_redo=redo
		viewer._initial_framing=initial
		viewer.current_scene_mode=mode
		viewer.select_model_ids(selection)
		viewer.current_state=GaussianSplattingViewer.ViewerState.READY
		if rendering:viewer.start_rendering()
		viewer._composition_restoring=false
		viewer._force_redraw=true
		if disk:disk.dispose()
		viewer.model_registry_changed.emit()
		return {}

static func matrix(value:Transform3D)->Array:
	return [value.basis.x.x,value.basis.x.y,value.basis.x.z,value.basis.y.x,value.basis.y.y,value.basis.y.z,value.basis.z.x,value.basis.z.y,value.basis.z.z,value.origin.x,value.origin.y,value.origin.z]
static func transform(values:Array)->Transform3D:
	return Transform3D(Basis(Vector3(values[0],values[1],values[2]),Vector3(values[3],values[4],values[5]),Vector3(values[6],values[7],values[8])),Vector3(values[9],values[10],values[11]))
static func numbers(value:Variant,count:int)->bool:
	if not value is Array or value.size()!=count:return false
	for number in value:
		if typeof(number) not in [TYPE_INT,TYPE_FLOAT] or not is_finite(float(number)):return false
	return true
static func failure(message:String,code:Error=ERR_FILE_CORRUPT)->Dictionary:
	return {"error":message,"code":code}
static func relative_path(base:String,source:String)->String:
	var folders:=base.replace("\\","/").simplify_path().split("/",false)
	var target:=source.replace("\\","/").simplify_path().split("/",false)
	if folders.is_empty() or target.is_empty() or folders[0].to_lower()!=target[0].to_lower():return source
	var shared:=0
	while shared<mini(folders.size(),target.size()) and folders[shared].to_lower()==target[shared].to_lower():shared+=1
	return "../".repeat(folders.size()-shared)+"/".join(target.slice(shared))
static func view(viewer:Node)->Dictionary:
	var camera:Camera3D=viewer.get_camera()
	var grade:=GSColorSettings.snapshot(viewer.config)
	var tint:Color=grade.post_tint;grade.post_tint=[tint.r,tint.g,tint.b,tint.a]
	var point:Vector3=camera.orbit_point if camera is OrbitCamera else Vector3.ZERO
	var sun:Dictionary={}
	if is_instance_valid(viewer.shadow_light):
		var color:Color=viewer.shadow_light.light_color
		sun={"pose":matrix(viewer.shadow_light.global_transform),"color":[color.r,color.g,color.b,color.a],"energy":viewer.shadow_light.light_energy}
	return {"sky":GSSkySettings.snapshot(GSSkySettings.node(viewer)),"sky_looks":viewer.atmosphere.named_looks(),"color":grade,"renderer":{"basis":matrix(Transform3D(viewer.rasterizer.basis_override,Vector3.ZERO)),"scale":float(viewer.rasterizer.model_scale[0]),"heatmap":float(viewer.rasterizer.should_enable_heatmap[0]),"render_scale":viewer.config.default_render_scale},"camera":{"pose":matrix(camera.global_transform),"mode":"orbit" if camera is OrbitCamera else "free","orbit_point":[point.x,point.y,point.z],"protected":viewer.camera_controller.safety.protected_fly,"fov":camera.fov,"projection":camera.projection,"size":camera.size,"near":camera.near,"far":camera.far,"keep_aspect":camera.keep_aspect,"frustum_offset":[camera.frustum_offset.x,camera.frustum_offset.y]},"lighting":{"enabled":viewer.lighting.shadows_enabled,"strength":viewer.lighting.shadow_strength,"bias":viewer.lighting.shadow_bias,"resolution":viewer.lighting.shadow_resolution},"sun":sun,"editing":{"solid_meshes":viewer.mesh_edit_collisions_enabled,"shape_quality":"detailed" if viewer.mesh_edit_shape_quality==GSMeshMotionJob.Quality.DETAILED else "fast"}}
static func capture(viewer:Node,path:String)->Dictionary:
	var models:Array=[]
	var base:=ProjectSettings.globalize_path(path).get_base_dir()
	for record in viewer._records.values():
		var node:GaussianSplat=record.node.get_ref()
		if not is_instance_valid(node) or record.status!="loaded":return failure("Finish loading or remove failed models before saving.",ERR_BUSY)
		var source:=ProjectSettings.globalize_path(record.path).simplify_path()
		if not FileAccess.file_exists(source):return failure("Original PLY is unavailable: "+source,ERR_FILE_NOT_FOUND)
		if not node.global_transform.is_finite():return failure("A model transform is not finite.",ERR_INVALID_DATA)
		models.append({"id":node.model_id,"name":str(node.name),"source":source,"relative_source":relative_path(base,source),"transform":matrix(node.global_transform),"import_kind":int(node.import_kind),"visible":node.visible,"cast_shadow":node.cast_gaussian_shadows,"receive_shadow":node.receive_gaussian_shadows,"splats":int(record.count)})
		models.back().merge(record.get("source_fingerprint",{}))
	for ref in viewer._mesh_models.values():
		var node:GSSceneMesh=ref.get_ref()
		if not is_instance_valid(node) or not node.is_loaded:return failure("Finish mesh loading before saving.",ERR_BUSY)
		var source:=ProjectSettings.globalize_path(node.file_path).simplify_path()
		if node.fingerprints.is_empty():return failure("Mesh source fingerprint is unavailable.",ERR_FILE_CORRUPT)
		var entry:={"id":node.model_id,"name":str(node.name),"source":source,"relative_source":relative_path(base,source),"transform":matrix(node.global_transform),"import_kind":int(node.import_kind),"visible":node.visible,"cast_shadow":false,"receive_shadow":false,"splats":0,"asset_type":"mesh","vertices":node.vertex_count,"bytes":node.fingerprints[0].bytes,"sha256":node.fingerprints[0].sha256,"dependencies":[],"locked":node.transform_locked}
		for item in node.fingerprints.slice(1):entry.dependencies.append({"source":item.source,"relative_source":relative_path(base,item.source),"sha256":item.sha256,"bytes":item.bytes})
		models.append(entry)
	for entry in models:
		var node:Node3D=viewer.get_asset_by_id(entry.id)
		entry["locked"]=node.transform_locked
	return {"format":FORMAT,"version":VERSION if not viewer._mesh_models.is_empty() else 1,"models":models,"selection":Array(viewer.selected_model_ids),"view":view(viewer)}
func fingerprint(path:String,tree:SceneTree)->Dictionary:
	var job:=GSFileHashJob.new();_hash_job=job
	var result:=job.start(path)
	if result!=OK:_hash_job=null;return failure("Cannot start source verification",result)
	while not job.is_done():
		if cancelled:job.cancel()
		await tree.process_frame
	var metadata:=job.join();_hash_job=null
	if cancelled:return failure("Scene operation cancelled.",ERR_SKIP)
	if metadata.has("error"):return metadata
	profile["source_verify_us"]=int(profile.get("source_verify_us",0))+int(metadata.elapsed_us)
	return {"bytes":metadata.bytes,"sha256":metadata.sha256}

func save(viewer:Node,path:String,include_assets:bool=false)->Dictionary:
	if path.get_extension().to_lower()!="pxrscene":return failure("Choose a .pxrscene file.",ERR_INVALID_PARAMETER)
	var document:=capture(viewer,path)
	if document.has("error"):return document
	var hashes:Dictionary={}
	for entry in document.models:
		viewer.composition_progress.emit("Checking original "+entry.source.get_file())
		if not hashes.has(entry.source):hashes[entry.source]=await fingerprint(entry.source,viewer.get_tree())
		if hashes[entry.source].has("error"):return hashes[entry.source]
		if entry.has("sha256") and hashes[entry.source].sha256!=entry.sha256:return failure("Original source changed since import. Reload the model before saving: "+entry.source)
		entry.merge(hashes[entry.source])
		for dependency in entry.get("dependencies",[]):
			var metadata:=await fingerprint(dependency.source,viewer.get_tree())
			if metadata.has("error"):return metadata
			if metadata.sha256!=dependency.sha256 or metadata.bytes!=dependency.bytes:return failure("A mesh dependency changed since import. Reload before saving.",ERR_FILE_CORRUPT)
	if cancelled or not is_instance_valid(viewer):return failure("Scene operation cancelled.",ERR_SKIP)
	if include_assets:
		var copied:=await copy_assets(viewer,path,document)
		if copied.has("error"):return copied
	if cancelled or not is_instance_valid(viewer):return failure("Scene operation cancelled.",ERR_SKIP)
	var validated:=validate(document)
	if validated.has("error"):return validated
	var temporary:=path+".tmp-"+Crypto.new().generate_random_bytes(8).hex_encode()
	var serialized:=JSON.stringify(document,"\t",true,true)
	if serialized.to_utf8_buffer().size()>MAX_DOCUMENT_BYTES:return failure("Scene description exceeds 16 MiB.",ERR_OUT_OF_MEMORY)
	var file:=FileAccess.open(temporary,FileAccess.WRITE)
	if not file:return failure("Cannot create scene file: "+path,ERR_CANT_CREATE)
	file.store_string(serialized);file.flush()
	var result:=file.get_error();file.close()
	if result==OK:result=DirAccess.rename_absolute(ProjectSettings.globalize_path(temporary),ProjectSettings.globalize_path(path))
	if result!=OK:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(temporary))
		return failure("Scene could not be saved; the previous file was preserved.",result)
	return {}
func copy_assets(viewer:Node,path:String,document:Dictionary)->Dictionary:
	var base:=ProjectSettings.globalize_path(path).get_base_dir()
	var bundle:=ProjectSettings.globalize_path(path)+".assets-"+Crypto.new().generate_random_bytes(8).hex_encode()
	document["portable"]=true
	var copied:Dictionary={}
	var tree:SceneTree=viewer.get_tree()
	for entry in document.models:
		if cancelled or not is_instance_valid(viewer):return failure("Scene operation cancelled.",ERR_SKIP)
		if entry.get("asset_type","")=="mesh":
			var dependencies:=GSSceneImportJob.source_files(entry.source)
			if dependencies.has("error"):return dependencies
			if not dependencies.portable:return failure("This glTF uses absolute dependency paths. Export a GLB or relative glTF before making a portable scene.",ERR_UNAVAILABLE)
		var files:Array=[{"source":entry.source,"bytes":entry.bytes,"sha256":entry.sha256}]
		files.append_array(entry.get("dependencies",[]))
		var common:String=entry.source.get_base_dir()
		var signature:Array=[entry.sha256,entry.source.get_extension().to_lower()]
		for item in files.slice(1):signature.append([relative_path(common,item.source),item.sha256])
		var key:=JSON.stringify(signature).sha256_text()
		var destinations:Array[String]=[]
		for item in files:
			if cancelled or not is_instance_valid(viewer):return failure("Scene operation cancelled.",ERR_SKIP)
			if copied.has(key):
				destinations.assign(copied[key])
				break
			var relative:=relative_path(common,item.source)
			if relative.begins_with("../") or relative.is_absolute_path():return failure("A mesh resource is outside its source folder.")
			var destination:=bundle.path_join(key).path_join(relative)
			if DirAccess.make_dir_recursive_absolute(destination.get_base_dir())!=OK:return failure("Cannot create the portable asset folder.",ERR_CANT_CREATE)
			var source:=FileAccess.open(item.source,FileAccess.READ)
			if not source:return failure("Original asset is unavailable.",ERR_FILE_CANT_READ)
			var target:=FileAccess.open(destination,FileAccess.WRITE)
			if not target:source.close();return failure("Cannot write portable asset.",ERR_FILE_CANT_WRITE)
			_copied_files.append(destination)
			var hashing:=HashingContext.new();hashing.start(HashingContext.HASH_SHA256)
			var amount:=0
			while source.get_position()<source.get_length():
				if cancelled or not is_instance_valid(viewer):source.close();target.close();return failure("Scene operation cancelled.",ERR_SKIP)
				var bytes:=source.get_buffer(HASH_CHUNK)
				if bytes.is_empty():source.close();target.close();return failure("Original asset could not be read completely.",ERR_FILE_CANT_READ)
				hashing.update(bytes);target.store_buffer(bytes);amount+=bytes.size()
				if target.get_error()!=OK:source.close();target.close();return failure("Portable asset could not be written completely.",ERR_FILE_CANT_WRITE)
				viewer.composition_progress.emit("Including "+item.source.get_file()+" · %d / %d MiB" % [amount/1048576,int(item.bytes)/1048576])
				await tree.process_frame
			target.flush();var error:=target.get_error();source.close();target.close()
			if error!=OK or amount!=int(item.bytes) or hashing.finish().hex_encode()!=item.sha256:return failure("Source changed while copying; the previous saved scene was preserved.",ERR_FILE_CORRUPT)
			destinations.append(relative_path(base,destination))
		copied[key]=destinations
		entry.source=destinations[0];entry.relative_source=destinations[0]
		var dependencies:Array=entry.get("dependencies",[])
		for i in range(dependencies.size()):dependencies[i].source=destinations[i+1];dependencies[i].relative_source=destinations[i+1]
	return {}
static func validate(document:Variant)->Dictionary:
	if not document is Dictionary or document.get("format")!=FORMAT or (document.get("version")!=1 and document.get("version")!=VERSION):return failure("Unsupported or invalid PXRFusion scene.")
	if not document.get("models") is Array or not document.get("selection") is Array or not document.get("view") is Dictionary:return failure("Scene models, selection or view are missing.")
	if not document.get("portable",false) is bool or document.models.size()>MAX_MODELS or document.selection.size()>document.models.size():return failure("Invalid scene limits or package type.")
	var ids:Dictionary={}
	for entry in document.models:
		if not entry is Dictionary:return failure("Invalid scene model entry.")
		if not entry.get("id") is String or entry.id.is_empty() or ids.has(entry.id):return failure("Scene model identities must be unique.")
		ids[entry.id]=true
		var mesh:bool=entry.get("asset_type","splat")=="mesh"
		if entry.get("asset_type","splat") not in ["splat","mesh"] or (mesh and document.version<2):return failure("Unsupported scene asset type.")
		if entry.has("locked") and not entry.locked is bool:return failure("Invalid asset lock.")
		if not entry.get("source") is String or not entry.get("relative_source") is String or not entry.get("name") is String or not numbers(entry.get("transform"),12):return failure("A model source or transform is invalid.")
		var pose:=transform(entry.transform)
		if not pose.is_finite() or not is_finite(pose.basis.determinant()) or absf(pose.basis.determinant())<1.0e-18:return failure("A model transform is singular or outside the supported range.")
		var kind:Variant=entry.get("import_kind",GaussianSplat.ImportKind.AUTO)
		if not numbers([kind],1) or kind!=floor(kind) or int(kind) not in GaussianSplat.ImportKind.values():return failure("Invalid model import kind.")
		if entry.name.is_empty():return failure("A model name is missing.")
		if not entry.get("sha256") is String or entry.sha256.length()!=64:return failure("A model fingerprint is missing or invalid.")
		for character in entry.sha256:
			if character not in "0123456789abcdefABCDEF":return failure("A model fingerprint is invalid.")
		for key in ["splats","bytes"]:
			if typeof(entry.get(key)) not in [TYPE_INT,TYPE_FLOAT] or entry[key]<(0 if mesh and key=="splats" else 1) or entry[key]!=floor(entry[key]):return failure("A model population or file length is invalid.")
		if mesh:
			if entry.splats!=0 or not numbers([entry.get("vertices")],1) or entry.vertices<1 or entry.vertices!=floor(entry.vertices) or not entry.get("dependencies") is Array:return failure("Invalid mesh metadata.")
			if entry.dependencies.size()>GSSceneImportJob.MAX_DEPENDENCIES:return failure("Too many mesh dependencies.")
			for dependency in entry.dependencies:
				if not dependency is Dictionary or not dependency.get("source") is String or not dependency.get("relative_source") is String or not dependency.get("sha256") is String or not RegEx.create_from_string("^[0-9a-fA-F]{64}$").search(dependency.sha256) or not numbers([dependency.get("bytes")],1) or dependency.bytes<1 or dependency.bytes!=floor(dependency.bytes):return failure("Invalid mesh dependency.")
		for key in ["visible","cast_shadow","receive_shadow"]:
			if not entry.get(key) is bool:return failure("Invalid model visibility or shadow settings.")
	for id in document.selection:
		if not id is String or not ids.has(id):return failure("Selection references an unknown model.")
	var settings:Dictionary=document.view
	if settings.has("editing") and (not settings.editing is Dictionary or not settings.editing.get("solid_meshes") is bool):return failure("Invalid saved editing policy.")
	if settings.get("editing",{}).get("shape_quality","fast") not in ["fast","detailed"]:return failure("Invalid saved solid-shape quality.")
	for key in ["camera","color","renderer","lighting","sun"]:
		if not settings.get(key) is Dictionary:return failure("Incomplete saved view.")
	if settings.has("sky") and not GSSkySettings.valid(settings.sky):return failure("Invalid saved Sky3D atmosphere.")
	if not GSSkySettings.valid_looks(settings.get("sky_looks",{})):return failure("Invalid saved atmosphere presets.")
	var camera:Dictionary=settings.camera
	if not numbers(camera.get("pose"),12) or absf(transform(camera.pose).basis.determinant())<0.000001 or not numbers(camera.get("orbit_point"),3) or not numbers(camera.get("frustum_offset"),2):return failure("Invalid saved camera pose.")
	if camera.get("mode") not in ["free","orbit"] or not camera.get("protected") is bool or not numbers([camera.get("projection"),camera.get("keep_aspect")],2):return failure("Invalid saved camera mode.")
	if camera.projection!=floor(camera.projection) or int(camera.projection) not in [0,1,2] or camera.keep_aspect!=floor(camera.keep_aspect) or int(camera.keep_aspect) not in [0,1]:return failure("Invalid saved camera mode.")
	for key in ["fov","size","near","far"]:
		if not numbers([camera.get(key)],1) or camera[key]<=0:return failure("Invalid camera lens.")
	if camera.fov>=180 or camera.far<=camera.near:return failure("Invalid camera lens range.")
	var colors:Dictionary=settings.color.duplicate()
	if not numbers(colors.get("post_tint"),4):return failure("Invalid saved tint.")
	colors.post_tint=Color(colors.post_tint[0],colors.post_tint[1],colors.post_tint[2],colors.post_tint[3])
	for field in GSColorSettings.FIELDS:
		if not colors.has(field):return failure("Incomplete saved color grade.")
	if not GSColorSettings.apply(GaussianSplattingConfig.create_default(),colors):return failure("Invalid saved color grade.")
	var renderer:Dictionary=settings.renderer
	if not numbers(renderer.get("basis"),12) or absf(transform(renderer.basis).basis.determinant())<0.000001:return failure("Invalid renderer basis.")
	for key in ["scale","heatmap","render_scale"]:
		if not numbers([renderer.get(key)],1):return failure("Invalid renderer settings.")
	if renderer.scale<=0 or renderer.scale>10 or renderer.heatmap<0 or renderer.heatmap>1 or renderer.render_scale<0.25 or renderer.render_scale>2:return failure("Renderer settings are outside the supported range.")
	var light:Dictionary=settings.lighting
	if not light.get("enabled") is bool or not numbers([light.get("resolution"),light.get("strength"),light.get("bias")],3):return failure("Invalid saved lighting.")
	if light.resolution!=floor(light.resolution) or int(light.resolution) not in [256,512,1024]:return failure("Invalid saved shadow resolution.")
	if light.strength<0 or light.strength>1 or light.bias<0.001 or light.bias>0.2:return failure("Invalid saved shadow settings.")
	if not settings.sun.is_empty():
		if not numbers(settings.sun.get("pose"),12) or not numbers(settings.sun.get("color"),4) or not numbers([settings.sun.get("energy")],1) or settings.sun.energy<0:return failure("Invalid saved directional light.")
	return document
static func read_manifest(path:String)->Dictionary:
	var file:=FileAccess.open(path,FileAccess.READ)
	if not file:return failure("Cannot open scene: "+path,ERR_FILE_NOT_FOUND)
	if file.get_length()>MAX_DOCUMENT_BYTES:return failure("Scene description exceeds 16 MiB.",ERR_OUT_OF_MEMORY)
	var parser:=JSON.new()
	var content:=file.get_as_text();file.close()
	if parser.parse(content)!=OK:return failure("Scene JSON is invalid at line %d." % parser.get_error_line())
	var document:=validate(parser.data)
	if document.has("error"):return document
	return {"document":document,"digest":content.sha256_text()}

static func _source_path(path:String,entry:Dictionary,portable:bool)->String:
	var base:=ProjectSettings.globalize_path(path).get_base_dir()
	if portable:return GSSceneImportJob.local_asset(base,entry.relative_source)
	var relative:String=entry.relative_source if entry.relative_source.is_absolute_path() else base.path_join(entry.relative_source).simplify_path()
	return relative if FileAccess.file_exists(relative) else entry.source

# Search only a user-selected folder. Skip links, cap traversal and yield
# between batches. Unrelated sizes and extensions never enter the hash worker.
func preview_relink(path:String,folder:String,tree:SceneTree)->Dictionary:
	var parsed:=read_manifest(path)
	if parsed.has("error"):return parsed
	var document:Dictionary=parsed.document
	if document.get("portable",false):return failure("Restore the missing files inside the portable bundle.",ERR_UNAUTHORIZED)
	var wanted:Dictionary={}
	var missing:Dictionary={}
	for entry in document.models:
		var original:=_source_path(path,entry,false)
		if FileAccess.file_exists(original):continue
		var extension:=original.get_extension().to_lower()
		if extension not in ["ply","gsres","glb","gltf"]:return failure("Unsupported missing asset.")
		var key:=extension+"|"+str(int(entry.bytes))
		if not wanted.has(key):wanted[key]={}
		var digest:String=entry.sha256.to_lower()
		if not wanted[key].has(digest):wanted[key][digest]=[]
		wanted[key][digest].append(entry.id)
		missing[entry.id]=original
	if missing.is_empty():return failure("No missing source files. Try opening the scene again.",ERR_SKIP)
	var paths:Dictionary={}
	var pending:Array[String]=[ProjectSettings.globalize_path(folder).simplify_path()]
	var scanned:=0
	while not pending.is_empty():
		var base:String=pending.pop_back()
		var dir:=DirAccess.open(base)
		if not dir or dir.list_dir_begin()!=OK:continue
		while true:
			if cancelled:return failure("Search cancelled.",ERR_SKIP)
			var name:=dir.get_next()
			if name.is_empty():break
			scanned+=1
			if scanned>50000:return failure("This folder is too large. Choose a smaller folder.",ERR_OUT_OF_MEMORY)
			if scanned%128==0:
				await tree.process_frame
				if cancelled:return failure("Search cancelled.",ERR_SKIP)
			if dir.is_link(name):continue
			var candidate:=base.path_join(name)
			if dir.current_is_dir():
				pending.append(candidate)
				continue
			var extension:=name.get_extension().to_lower()
			if extension not in ["ply","gsres","glb","gltf"]:continue
			var file:=FileAccess.open(candidate,FileAccess.READ)
			if not file:continue
			var key:=extension+"|"+str(file.get_length())
			file.close()
			if not wanted.has(key):continue
			var result:=await fingerprint(candidate,tree)
			if cancelled:return failure("Search cancelled.",ERR_SKIP)
			if result.has("error") or not wanted[key].has(result.sha256):continue
			for id in wanted[key][result.sha256]:paths[id]=candidate
			wanted[key].erase(result.sha256)
			if wanted[key].is_empty():wanted.erase(key)
			if wanted.is_empty():
				return {"digest":parsed.digest,"paths":paths,"originals":missing}
	return failure("Found %d of %d missing references. Choose a folder containing all the originals." % [paths.size(),missing.size()],ERR_FILE_NOT_FOUND)

func read(path:String,viewer:Node)->Dictionary:
	var parsed:=read_manifest(path)
	if parsed.has("error"):return parsed
	var document:Dictionary=parsed.document
	var portable:bool=document.get("portable",false)
	if not approved_links.is_empty() and (portable or approved_links.digest!=parsed.digest):
		return failure("Scene changed since the search. Open it again.",ERR_INVALID_DATA)
	var splat_instances:=0
	for entry in document.models:
		if entry.get("asset_type","splat")=="splat":splat_instances+=1
	if splat_instances>viewer.config.memory_max_instances:return failure("Scene exceeds the current atlas instance capacity.",ERR_OUT_OF_MEMORY)
	var count:=0;var hashes:Dictionary={}
	for entry in document.models:
		var source:=_source_path(path,entry,portable)
		if portable and source.is_empty():return failure("Invalid portable asset location.",ERR_UNAUTHORIZED)
		if not approved_links.is_empty():source=approved_links.paths.get(entry.id,source)
		if not FileAccess.file_exists(source):
			if portable:return failure("Missing file in the portable bundle: "+entry.relative_source,ERR_FILE_NOT_FOUND)
			return failure("Missing original file: "+source.get_file(),ERR_FILE_MISSING_DEPENDENCIES)
		var mesh:bool=entry.get("asset_type","splat")=="mesh"
		if source.get_extension().to_lower() not in (["glb","gltf"] if mesh else ["ply","gsres"]):return failure("Unsupported source for this asset type.")
		viewer.composition_progress.emit("Verifying original "+source.get_file())
		if not hashes.has(source):hashes[source]=await fingerprint(source,viewer.get_tree())
		if hashes[source].has("error"):return hashes[source]
		if hashes[source].bytes!=entry.bytes or hashes[source].sha256!=entry.sha256.to_lower():return failure("Original asset differs from the saved scene: "+source)
		if not mesh:
			var metadata:=PlyConverter.inspect(source,viewer.config.max_vertices)
			if metadata.has("error"):return metadata
			if metadata.vertex_count!=entry.splats:return failure("Original PLY population differs from the saved scene: "+source)
		else:
			# Hash the actual dependencies resolved from this mesh. Never read a
			# separate arbitrary path named by a scene's dependency metadata.
			var actual:=GSSceneImportJob.source_files(source)
			if actual.has("error"):return actual
			if actual.files.size()!=entry.dependencies.size()+1:return failure("Mesh dependency count changed.")
			for i in entry.dependencies.size():
				var dependency:Dictionary=entry.dependencies[i]
				var resolved:String=actual.files[i+1]
				if not hashes.has(resolved):hashes[resolved]=await fingerprint(resolved,viewer.get_tree())
				var metadata:Dictionary=hashes[resolved]
				if metadata.has("error"):return metadata
				if metadata.sha256!=dependency.sha256 or metadata.bytes!=dependency.bytes:return failure("A mesh dependency differs from the saved scene.")
		entry["resolved_source"]=source;count+=int(entry.splats)
	if count>viewer.rasterizer.atlas_capacity_splats:return failure("Scene needs %d splats; current atlas holds %d. Increase the quality/atlas budget first; the current scene is preserved." % [count,viewer.rasterizer.atlas_capacity_splats],ERR_OUT_OF_MEMORY)
	return document
func stage_meshes(viewer:Node,document:Dictionary)->Dictionary:
	for entry in document.models:
		if entry.get("asset_type","splat")!="mesh":continue
		viewer.composition_progress.emit("Preparing mesh "+entry.source.get_file())
		var result:Dictionary=await viewer.stage_mesh_asset(entry.resolved_source)
		if result.has("error"):return result
		var mesh:GSSceneMesh=result.asset
		if cancelled:mesh.free();return failure("Scene operation cancelled.",ERR_SKIP)
		_staged_meshes.append(mesh)
		if mesh.vertex_count!=int(entry.vertices) or mesh.fingerprints[0].sha256!=entry.sha256:return failure("Mesh content changed during scene import.")
		var expected:Array=[];var actual:Array=[]
		for dependency in entry.dependencies:expected.append(dependency.sha256)
		for dependency in mesh.fingerprints.slice(1):actual.append(dependency.sha256)
		expected.sort();actual.sort()
		if expected!=actual:return failure("Mesh dependency content changed during scene import.")
		entry["prepared_mesh"]=mesh
	return {}
func instantiate(viewer:Node,entry:Dictionary,id:String)->Node3D:
	var node:Node3D
	if entry.get("asset_type","splat")=="mesh":
		node=entry.prepared_mesh;node.model_id=id
		viewer.adopt_mesh(node,transform(entry.transform))
	else:
		var pose:Transform3D=viewer.global_transform.affine_inverse()*transform(entry.transform)
		node=viewer._load_new_splat_from_path(entry.resolved_source,GaussianSplattingViewer.LoadMode.APPEND,pose)
		if not node:return null
		node.model_id=id;node.cast_gaussian_shadows=entry.cast_shadow;node.receive_gaussian_shadows=entry.receive_shadow
	node.import_kind=int(entry.get("import_kind",GaussianSplat.ImportKind.AUTO)) as GaussianSplat.ImportKind
	node.visible=entry.visible;node.transform_locked=entry.get("locked",false)
	return node
static func apply_view(viewer:Node,settings:Dictionary)->void:
	viewer.mesh_edit_collisions_enabled=settings.get("editing",{}).get("solid_meshes",true)
	viewer.set_mesh_edit_shape_quality(GSMeshMotionJob.Quality.DETAILED if settings.get("editing",{}).get("shape_quality","fast")=="detailed" else GSMeshMotionJob.Quality.FAST)
	var sky:=GSSkySettings.node(viewer)
	var sky_drives_sun:bool=is_instance_valid(sky) and not settings.get("sky",{}).is_empty()
	if sky_drives_sun:GSSkySettings.apply(sky,settings.sky)
	viewer.atmosphere.replace_scene(settings.get("sky_looks",{}))
	var grade:Dictionary=settings.color.duplicate()
	var tint:Array=grade.post_tint;grade.post_tint=Color(tint[0],tint[1],tint[2],tint[3])
	GSColorSettings.apply(viewer.config,grade)
	viewer.config.default_render_scale=settings.renderer.render_scale
	viewer.config.default_model_scale=settings.renderer.scale
	viewer.config.enable_heatmap_by_default=settings.renderer.heatmap>0
	viewer.rasterizer.basis_override=transform(settings.renderer.basis).basis
	viewer.rasterizer.model_scale[0]=settings.renderer.scale
	viewer.rasterizer.should_enable_heatmap[0]=settings.renderer.heatmap
	viewer.lighting.shadows_enabled=settings.lighting.enabled
	viewer.lighting.shadow_strength=settings.lighting.strength
	viewer.lighting.shadow_bias=settings.lighting.bias
	viewer.lighting.shadow_resolution=int(settings.lighting.resolution)
	# Legacy compositions and standalone directional lights have no Sky3D clock.
	if not sky_drives_sun and not settings.sun.is_empty() and is_instance_valid(viewer.shadow_light):
		viewer.shadow_light.global_transform=transform(settings.sun.pose)
		var color:Array=settings.sun.color
		viewer.shadow_light.light_color=Color(color[0],color[1],color[2],color[3]);viewer.shadow_light.light_energy=settings.sun.energy
	var controller:CameraController=viewer.camera_controller
	var camera:=controller.get_node_or_null("OrbitCamera" if settings.camera.mode=="orbit" else "FreeLookCamera") as CameraInterface
	if not camera:camera=controller.get_camera()
	if camera is OrbitCamera:camera.orbit_point=Vector3(settings.camera.orbit_point[0],settings.camera.orbit_point[1],settings.camera.orbit_point[2])
	# Opening a view teleports; it does not sweep the camera through intervening walls.
	controller.set_protection(false);controller.set_camera(camera);controller.set_camera_transform(transform(settings.camera.pose))
	controller.set_protection(settings.camera.protected)
	for field in ["fov","size","near","far"]:camera.set(field,settings.camera[field])
	camera.projection=int(settings.camera.projection);camera.keep_aspect=int(settings.camera.keep_aspect)
	camera.frustum_offset=Vector2(settings.camera.frustum_offset[0],settings.camera.frustum_offset[1])
func append(viewer:Node,path:String)->Dictionary:
	var document:=await read(path,viewer)
	if document.has("error"):return document
	if cancelled:return failure("Scene operation cancelled.",ERR_SKIP)
	if viewer.managed_assets.is_empty():return await open(viewer,path,document)
	var count:int=viewer.total_splats_to_load;var instances:int=viewer._records.size();var has_splats:=false
	for entry in document.models:
		if entry.get("asset_type","splat")=="splat":count+=int(entry.splats);instances+=1;has_splats=true
	if count>viewer.rasterizer.atlas_capacity_splats or instances>viewer.config.memory_max_instances:
		return failure("The combined scene exceeds the current atlas budget. Existing models were kept. Increase the atlas budget or choose Clear scene before importing.",ERR_OUT_OF_MEMORY)
	var current:Dictionary=view(viewer).renderer
	if has_splats and (not transform(current.basis).basis.is_equal_approx(transform(document.view.renderer.basis).basis) or not is_equal_approx(current.scale,document.view.renderer.scale)):
		return failure("This scene uses a different render orientation or scale. Open it with Clear scene before importing to preserve its appearance.",ERR_INVALID_DATA)
	var staged:=await stage_meshes(viewer,document)
	if staged.has("error"):return staged
	var selection:Array=viewer.selected_model_ids.duplicate()
	var initial:bool=viewer._initial_framing;var scene_mode:int=viewer.current_scene_mode
	var was_rendering:bool=viewer.is_rendering()
	var undo:Array[Dictionary]=viewer._transform_undo.duplicate();var redo:Array[Dictionary]=viewer._transform_redo.duplicate()
	var added:Array[Node3D]=[];var remap:Dictionary={};var result:=OK;var identities:Dictionary={}
	for item in viewer.get_asset_snapshot():identities[item.model_id]=true
	viewer._initial_framing=false
	for entry in document.models:
		var id:String=entry.id
		if identities.has(id):id=Crypto.new().generate_random_bytes(16).hex_encode()
		identities[id]=true;remap[entry.id]=id
		var node:=instantiate(viewer,entry,id)
		if not node:result=ERR_CANT_CREATE;break
		node.name=entry.name.validate_node_name();added.append(node)
	while not cancelled and is_instance_valid(viewer) and viewer.is_loading():await viewer.get_tree().process_frame
	if cancelled or not is_instance_valid(viewer):return failure("Scene operation cancelled.",ERR_SKIP)
	for entry in document.models:
		var node:Node3D=viewer.get_asset_by_id(remap.get(entry.id,""))
		if not node:result=ERR_FILE_CORRUPT;continue
		if node is GaussianSplat:
			var record:Dictionary=viewer._records.get(node.get_instance_id(),{})
			if record.get("status","")!="loaded" or record.get("source_fingerprint",{}).get("sha256","")!=entry.sha256:result=ERR_FILE_CORRUPT
	viewer._initial_framing=initial;viewer.current_scene_mode=scene_mode
	if result!=OK:
		for node in added:
			if node is GSSceneMesh:viewer.unregister_mesh(node)
			else:viewer.unregister_splat(node)
			node.queue_free()
		viewer._transform_undo=undo;viewer._transform_redo=redo;viewer.select_model_ids(selection)
		viewer.current_state=GaussianSplattingViewer.ViewerState.READY
		if was_rendering:viewer.start_rendering()
		return failure("The added scene could not load completely. Your existing models were preserved.",result)
	var selected:Array=[]
	for id in document.selection:selected.append(remap[id])
	viewer.select_model_ids(selected if not selected.is_empty() else selection)
	viewer._shadow_signature=0;viewer._hybrid_signature=0;viewer._force_redraw=true;viewer.model_registry_changed.emit()
	var history:=viewer.get_node_or_null("/root/HistoryManager")
	if history:history.add_file(path)
	return {}

func open(viewer:Node,path:String,verified:Dictionary={})->Dictionary:
	var document:Dictionary=await read(path,viewer) if verified.is_empty() else verified
	if document.has("error"):return document
	if cancelled:return failure("Scene operation cancelled.",ERR_SKIP)
	var prepared:=await stage_meshes(viewer,document)
	if prepared.has("error"):return prepared
	checkpoint=CompositionCheckpoint.new()
	var backup:=SceneBackup.new(viewer,checkpoint)
	viewer._composition_protecting=true
	viewer.stop_rendering();viewer.rasterizer.rendering_enabled=false;viewer.rasterizer.cancel_pick();viewer.rasterizer.update_camera_matrices()
	var checkpoint_started:=Time.get_ticks_usec()
	viewer.composition_progress.emit("Protecting current composition…")
	var result:=await checkpoint.checkpoint(viewer.rasterizer,backup.records,viewer.get_tree())
	if is_instance_valid(viewer):viewer._composition_protecting=false
	profile["checkpoint_us"]=Time.get_ticks_usec()-checkpoint_started
	profile["checkpoint"]=checkpoint.profile.duplicate()
	if result!=OK or cancelled:
		if is_instance_valid(viewer) and not viewer._closing and backup.rendering:viewer.start_rendering()
		checkpoint.dispose();return failure("Cannot protect current composition; it was preserved.",result if result!=OK else ERR_SKIP)
	backup.park(viewer)
	for entry in document.models:
		if not instantiate(viewer,entry,entry.id):result=ERR_CANT_CREATE;break
	while not cancelled and is_instance_valid(viewer) and viewer.is_loading():await viewer.get_tree().process_frame
	if cancelled:return failure("Scene operation cancelled.",ERR_SKIP)
	for record in viewer._records.values():
		if record.status!="loaded":result=ERR_FILE_CORRUPT
		for entry in document.models:
			if record.node.get_ref().model_id==entry.id and record.get("source_fingerprint",{}).get("sha256","")!=entry.sha256:result=ERR_FILE_CORRUPT
	if viewer.managed_assets.size()!=document.models.size():result=ERR_FILE_CORRUPT
	if result==OK:
		var previous_scale:float=viewer.rasterizer.render_scale[0]
		viewer.rasterizer.render_scale[0]=document.view.renderer.render_scale
		result=viewer.rasterizer.resize(viewer.get_viewport().size)
		if result!=OK:viewer.rasterizer.render_scale[0]=previous_scale
	if result!=OK:
		var recovery:=await backup.rollback(viewer)
		if recovery.has("error"):return recovery
		return failure("Scene could not load completely. The previous composition was restored.",result)
	backup.commit(viewer)
	# Restore saved names after old nodes relinquish their names in this parent.
	await viewer.get_tree().process_frame
	if cancelled or not is_instance_valid(viewer):checkpoint.dispose();return failure("Scene operation cancelled.",ERR_SKIP)
	for entry in document.models:
		var node:Node3D=viewer.get_asset_by_id(entry.id)
		if is_instance_valid(node):node.name=entry.name.validate_node_name()
	# A queued pre-open grade must not overwrite the deliberately restored scene view.
	viewer._queued_configuration=null
	apply_view(viewer,document.view)
	viewer.select_model_ids(document.selection);viewer.current_state=GaussianSplattingViewer.ViewerState.READY
	viewer.start_rendering();viewer._shadow_signature=0;viewer._hybrid_signature=0
	viewer.model_registry_changed.emit()
	var history:=viewer.get_node_or_null("/root/HistoryManager")
	if history:history.add_file(path)
	return {}
