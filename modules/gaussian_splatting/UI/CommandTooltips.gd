extends Control
## One non-interactive, scene-authored tooltip follows the actual hovered command.
var _dock:Control
var _owner:Control
var _elapsed:=0.0
var _pointer:=Vector2.ZERO
@export var delay_seconds:=0.35
func bind(dock:Control)->void:_dock=dock
func _ready()->void:
	GSUiScale.apply(%Bubble)
func _input(event:InputEvent)->void:
	if event is InputEventMouseMotion:_pointer=event.position
	elif event is InputEventMouseButton:
		_elapsed=0;%Bubble.hide()
func _process(delta:float)->void:
	var hovered:=get_viewport().gui_get_hovered_control()
	while hovered and not hovered is GSHudTooltipButton:hovered=hovered.get_parent_control()
	if not is_instance_valid(_dock) or not _dock.is_visible_in_tree() or not hovered or not _dock.is_ancestor_of(hovered) or not hovered.is_visible_in_tree():hovered=null
	if hovered!=_owner:
		_owner=hovered;_elapsed=0;%Bubble.hide()
	if not _owner:return
	var text:=_owner.tooltip_text
	if text.is_empty():%Bubble.hide();return
	_elapsed+=delta
	if _elapsed<delay_seconds:return
	if %Text.text!=text:
		%Text.text=text
		var font:Font=%Text.get_theme_font("font")
		%Text.custom_minimum_size.x=clampf(font.get_string_size(text,HORIZONTAL_ALIGNMENT_LEFT,-1,%Text.get_theme_font_size("font_size")).x,80,360)
		%Bubble.reset_size()
	%Bubble.show()
	var viewport:=get_viewport_rect().size
	var extent:=GSUiScale.extent(%Bubble)
	%Bubble.position=(_pointer+Vector2(16,22)).clamp(Vector2(12,12),(viewport-extent-Vector2(12,12)).max(Vector2(12,12)))
