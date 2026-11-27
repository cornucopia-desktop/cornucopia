package pearuser

import forms "../../libforms/src"
import ui "../../libsc2ui/src"

// Which view a file opens in, by extension.
View_Rule :: struct {
    kind:       View_Kind,
    extensions: [dynamic]string,
}

// A named line. Its glyph puts it in its view's button row; its name calls it from a bind.
Action :: struct {
    name, glyph: string,
    view:        View_Kind,
    line:        string,
}

Bind :: struct {
    keys, line: string,
}

Configuration :: struct {
    views:   [dynamic]View_Rule,
    actions: [dynamic]Action,
    binds:   [dynamic]Bind,
    locked:  bool,  // a new terminal or listing tab starts locked
}

// (hole config-forms :tags pearuser :sev gap) views, actions, binds and (terminal :locked) are not read; their keys are not set (ws.md).
config_read :: proc(app: ^ui.App, file: ^forms.File) {
}
