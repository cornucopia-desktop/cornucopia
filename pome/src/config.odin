package pome

import "core:mem/virtual"
import "core:slice"
import "core:strings"
import forms "../../vendor/forms/libforms/src"
import ui "libs:libsc2ui/src"
import "pear:host"

BUILT_IN :: #load("pome.conf", string)

// Rebuilt at each load, in its own arena. The settings are all the host's.
Configuration :: struct {
    arena:    virtual.Arena,
    built_in: ^forms.File,
}

config_read :: proc(app: ^ui.App, file: ^forms.File) {
    pome := (^Pome)(app)
    configuration := &pome.configuration
    if configuration.built_in == nil {
        configuration.built_in = forms.read_text("the built-in pome.conf", strings.clone_to_cstring(BUILT_IN))
    }
    free_all(virtual.arena_allocator(&configuration.arena))
    context.allocator = virtual.arena_allocator(&configuration.arena)
    host.settings_read(pome, configuration.built_in, file, {{"view", slice.enumerated_array(&VIEW_NAMES)}})
}
