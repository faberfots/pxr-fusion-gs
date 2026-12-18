class_name GSHudTooltipButton
extends Button
## The authored HUD presenter reads tooltip_text; no competing native popup.
func _get_tooltip(_point:Vector2)->String:return ""
