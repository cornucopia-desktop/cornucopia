-- pearuser answers file dialogs: each filechooser/ask, from kippbus's filechooser or any kipp app,
-- starts `sc2 pearuser --answer TOPIC`, one per dialog. pearuser/ws.md decision 39.
-- The subshell leaves each pearuser to init, so the loop holds no children.
source { name = "filechooser-pearuser", exec = [[while read -r topic; do (sc2 pearuser --answer "$topic" &); done]],
         takes = "filechooser/ask" }

function request(message)
	local topic = message.payload.topic
	if not (topic and topic:match("^filechooser/[^%c%*%?%[]+$")) then
		return nil, "badarg", "topic= names a filechooser/ fact"
	end
	return topic .. "\n"
end
