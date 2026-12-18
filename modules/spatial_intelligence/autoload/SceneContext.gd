class_name SceneContext
extends Node
static func vec(value: Vector3) -> Array:
	return [value.x, value.y, value.z]
static func active_viewer(camera:Camera3D)->GaussianSplattingViewer:
	if not is_instance_valid(camera):return null
	for viewer in camera.get_tree().get_nodes_in_group("gaussian_splat_viewers"):
		if viewer.get_camera()==camera:return viewer
	return null

static func get_context_payload(camera: Camera3D, selected_only:bool=false) -> Dictionary:
	var payload := {"schema_version": 1, "visible_objects": [], "semantics": "Asset bounds intersect the camera frustum. Occlusion is unverified. Names do not prove object identity."}
	if not is_instance_valid(camera): return payload
	if not selected_only:
		payload.frame=Engine.get_process_frames()
		payload.timestamp=Time.get_datetime_string_from_system()
		payload.camera = {"position": vec(camera.global_position), "rotation_degrees": vec(camera.global_rotation_degrees), "fov": camera.fov, "projection": camera.projection}
	var viewer:=active_viewer(camera)
	if viewer:
		if not selected_only:payload.rendering_capabilities = GaussianSplattingRasterizer.get_render_capabilities()
		var frustum:=camera.get_frustum()
		for item in viewer.get_asset_snapshot():
			if item.status != "loaded" or not item.visible: continue
			if selected_only and item.model_id not in viewer.selected_model_ids:continue
			var transform: Transform3D = item.transform
			var bounds: AABB = transform * item.bounds
			var outside := false
			for plane in frustum:
				var all_outside := true
				for i in range(8):
					if not plane.is_point_over(bounds.get_endpoint(i)):
						all_outside = false
						break
				if all_outside:
					outside = true
					break
			if outside: continue
			payload.visible_objects.append({"model_id": item.model_id, "name": item.name,"asset_type":item.asset_type, "bounds_world": {"min": vec(bounds.position), "max": vec(bounds.end)}, "splat_count": item.splat_count,"vertex_count":item.get("vertex_count",0)})
	if selected_only:return payload
	payload.spatial_graph = []
	for provider in camera.get_tree().get_nodes_in_group("spatial_context_providers"):
		if provider.has_method("get_context_snapshot"):
			payload.spatial_graph.append(provider.get_context_snapshot())
	return payload
static func get_context_as_text() -> String:
	var tree := Engine.get_main_loop() as SceneTree
	return JSON.stringify(get_context_payload(tree.root.get_camera_3d()), "\t") if tree else "{}"
