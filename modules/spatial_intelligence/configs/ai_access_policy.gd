class_name AIAccessPolicy
extends RefCounted
## Local session capability policy. A multi-user host must supply authenticated roles.
enum Role { ANALYST, OPERATOR, OBSERVER, ADMINISTRATOR }
const SESSION_LIMITS:=[
	["Observe · ask only",Role.OBSERVER],
	["Analyze · ask and segment",Role.ANALYST],
	["Operate · review scene actions",Role.OPERATOR],
	["Manage · local owner",Role.ADMINISTRATOR]
]
# A personal-session ceiling only narrows the host's grants. It never issues
# an authenticated role. The local OS owner can remove their own ceiling.
var session_limit:=Role.ADMINISTRATOR
var _owner_config:=true
var role := Role.ANALYST
var cloud_enabled := false
var actions_enabled := false
var local_enabled := false
var configuration_enabled:bool:
	get:return _owner_config and session_limit==Role.ADMINISTRATOR
	set(value):_owner_config=value
func can_set_limit()->bool:return _owner_config
func can_start_bundled()->bool:return _owner_config
func allows_segmentation()->bool:
	return role!=Role.OBSERVER and session_limit!=Role.OBSERVER
func may_authorize_actions()->bool:
	return session_limit in [Role.OPERATOR,Role.ADMINISTRATOR] and (role in [Role.OPERATOR,Role.ADMINISTRATOR] or (_owner_config and role==Role.ANALYST))
func consent_to_actions(enabled:bool)->void:
	actions_enabled=enabled and may_authorize_actions()
	if _owner_config and role in [Role.OPERATOR,Role.ANALYST]:
		role=Role.OPERATOR if actions_enabled else Role.ANALYST
func allows_connection(profile:Dictionary)->bool:
	return local_enabled if CortexProviders.loopback(str(profile.get("endpoint",""))) else cloud_enabled
func allows_action() -> bool:
	return role in [Role.OPERATOR,Role.ADMINISTRATOR] and may_authorize_actions() and actions_enabled
