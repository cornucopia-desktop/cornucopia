package pearuser

// t0's cwd.
// (hole workspace-follow :tags pearuser :sev gap :needs (terminal-shared listing-from-oter)) the workspace is never read; unlocked tabs do not follow, and busy terminals are not skipped.
workspace_follow :: proc(pearuser: ^Pearuser) {
}

// Two tabs: places, and a listing of the workspace.
// (hole places-sidebar :tags pearuser :sev gap :needs (workspace-follow)) no sidebar: neither places nor the workspace listing is drawn.
sidebar_draw :: proc(pearuser: ^Pearuser) {
}
