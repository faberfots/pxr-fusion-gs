extends SceneTree
const Checks=preload("res://tests/core_checks.gd")
class UnavailableRenderer extends GaussianSplattingRasterizer:
	func init_gpu()->Error:return ERR_UNAVAILABLE
class RecoveringViewer extends GaussianSplattingViewer:
	var fail_next := false
	func _make_migration_renderer(settings:GaussianSplattingConfig)->GaussianSplattingRasterizer:
		if fail_next:
			fail_next=false
			return UnavailableRenderer.new(get_viewport().size,Texture2DRD.new(),get_camera(),settings)
		return super._make_migration_renderer(settings)
var failures:Array[String]=[]
func _initialize()->void:call_deferred("run")
func check(value:bool,label:String)->void:
	print("PASS " if value else "FAIL ",label)
	if not value:failures.append(label)
func settle(viewer:GaussianSplattingViewer)->bool:
	if await Checks.wait_for_configuration(viewer):return true
	check(false,"migration completes before reading its renderer resources")
	viewer.free();quit(1);return false
func bytes_for(viewer:GaussianSplattingViewer,node:GaussianSplat)->PackedByteArray:
	return viewer.rasterizer._sync(func():return viewer.rasterizer.context.device.buffer_get_data(viewer.rasterizer.descriptors.splats.rid,node.buffer_offset,node.splat_count*240))
func run()->void:
	var viewer:=RecoveringViewer.new()
	viewer.config=GaussianSplattingConfig.create_default()
	# Keep the same fixture capacity when the test window is larger than 64x64.
	viewer.config.memory_max_vram_budget_mb=32+ceili(root.size.x*root.size.y*16.0/0.8/1048576.0)
	root.add_child(viewer)
	var a:=viewer.load_new_splat_from_path(Checks.fixture("user://migration-a.ply",7))
	var b:=viewer.load_new_splat_from_path(Checks.fixture("user://migration-b.ply",40000))
	viewer.config.tile_size=8
	if not await settle(viewer):return
	check(a.is_loaded and b.is_loaded and viewer.config.tile_size==8,"configuration requested during loading applies after the full batch")
	if not a.is_loaded or not b.is_loaded:
		viewer.free();quit(1);return
	viewer.select_model_id(b.model_id)
	var original:=bytes_for(viewer,b)
	var signature:=viewer.config.gpu_signature()
	viewer.fail_next=true
	viewer.config.tile_size=32
	if not await settle(viewer):return
	check(viewer.config.gpu_signature()==signature and viewer.rasterizer.gpu_init_complete,"failed GPU rebuild restores the previous working layout")
	check(bytes_for(viewer,b)==original and viewer.get_selected_model()==b and a.is_loaded,"failed rebuild preserves both Gaussian populations and stable selection")
	viewer.config.memory_max_instances=1
	if not await settle(viewer):return
	check(viewer.config.memory_max_instances>1 and a.is_loaded and b.is_loaded,"valid configuration with insufficient instance capacity is rejected before modifying residency")
	var once:=[false]
	var deleted:WeakRef=weakref(a)
	viewer.configuration_migration_changed.connect(func(active):
		if active and not once[0]:once[0]=true;deleted.get_ref().queue_free()
	)
	viewer.config.tile_size=32
	if not await settle(viewer):return
	check(viewer.total_splats_to_load==40000 and b.is_loaded and viewer.get_selected_model()==b,"deletion during migration preserves the remaining model")
	var after:=bytes_for(viewer,b)
	for i in range(b.splat_count):
		original.encode_float(i*240+44,after.decode_float(i*240+44))
	check(after==original,"compacted instance IDs do not change remaining Gaussian geometry or radiance")
	# Use the actual GPU buffers with a small allocation ledger to create holes.
	viewer._clear_scene_and_reset_atlas()
	viewer.rasterizer.allocator=SplatBlockAllocator.new(24*GSConstants.SPLAT_STRUCT_BYTES)
	var left:=viewer.load_new_splat_from_path(Checks.fixture("user://compact-left.ply",6))
	var middle:=viewer.load_new_splat_from_path(Checks.fixture("user://compact-gap.ply",4))
	var right:=viewer.load_new_splat_from_path(Checks.fixture("user://compact-right.ply",6))
	while viewer.is_loading():await process_frame
	middle.free()
	right.position=Vector3(1,2,3)
	var before_compaction:=bytes_for(viewer,right)
	var spans:=viewer.rasterizer.allocator.get_stats()
	check(spans.free_splats==12 and spans.largest_free_span_splats==8,"fragmented free capacity differs from usable span")
	var extra:=viewer.load_new_splat_from_path(Checks.fixture("user://compact-incoming.ply",10))
	if not await settle(viewer):return
	check(extra.is_loaded and viewer.total_splats_to_load==22 and viewer.get_load_profiles().back().has("repack_us"),"a fragmented append repacks once and loads the complete asset")
	var repacked:=bytes_for(viewer,right)
	for i in range(6):before_compaction.encode_float(i*240+44,repacked.decode_float(i*240+44))
	check(left.is_loaded and right.position==Vector3(1,2,3) and before_compaction==repacked,"automatic repack preserves resident coordinates and color")
	viewer.free()
	print("MIGRATION RECOVERY COMPLETE: ",failures.size()," failures")
	quit(0 if failures.is_empty() else 1)
