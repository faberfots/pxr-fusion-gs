extends ConfirmationDialog
## An interactive import may offer recovery. No search runs on project startup.
signal decided(links:Dictionary)
var _path:String
var _replace:bool
var _search:GSComposition
var _preview:Dictionary={}
var _folder:FileDialog
var _details:TextEdit

func offer(path:String,replace_scene:bool)->void:
	_path=path
	_replace=replace_scene
	title="Find missing scene files"
	get_ok_button().text="Choose folder…"
	dialog_text="Some original files have moved. Choose a folder to search, including its subfolders.\nOnly exact matches can be used. You can review them before opening the scene."
	confirmed.connect(_confirm)
	canceled.connect(_cancel)
	_folder=FileDialog.new()
	_folder.title="Choose a folder containing the original models"
	_folder.access=FileDialog.ACCESS_FILESYSTEM
	_folder.file_mode=FileDialog.FILE_MODE_OPEN_DIR
	_folder.current_dir=ProjectSettings.globalize_path(path).get_base_dir()
	_folder.dir_selected.connect(_scan)
	_folder.canceled.connect(_cancel)
	add_child(_folder)
	_details=TextEdit.new()
	_details.editable=false
	_details.custom_minimum_size=Vector2(440,150)
	_details.wrap_mode=TextEdit.LINE_WRAPPING_BOUNDARY
	_details.hide()
	add_child(_details)
	popup_centered()

func _confirm()->void:
	if _preview.is_empty():
		_folder.popup_centered_ratio(0.75)
	else:
		decided.emit(_preview)

func _scan(folder:String)->void:
	_search=GSComposition.new()
	dialog_text="Checking original file sizes and SHA-256 fingerprints…"
	get_ok_button().disabled=true
	popup_centered()
	var result:=await _search.preview_relink(_path,folder,get_tree())
	if not is_inside_tree() or not _search:return
	_search=null
	get_ok_button().disabled=false
	if result.has("error"):
		dialog_text=result.error
		get_ok_button().text="Choose another folder…"
		return
	_preview=result
	var lines:=PackedStringArray()
	for id in result.paths:
		lines.append(str(result.originals[id]).get_file()+"  →  "+result.paths[id])
	_details.text="\n\n".join(lines)
	_details.show()
	# Keep the explanatory text and the scrollable list in one layout.
	get_label().hide()
	_details.text="Exact matches · "+str(lines.size())+"\nThe saved scene stays unchanged. Use Save Scene to keep these paths.\n\n"+_details.text
	title="Review replacement files"
	get_ok_button().text="Replace current scene" if _replace else "Add to scene"
	popup_centered(Vector2i(610,320))

func _cancel()->void:
	if _search:_search.cancel();_search=null
	decided.emit({})

func _exit_tree()->void:
	if _search:_search.cancel();_search=null
