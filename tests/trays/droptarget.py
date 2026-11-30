#!/usr/bin/env python3
"""A window titled target that takes dropped files, by copy or by move, and writes each URI it
gets, one a line, to the file given."""
import sys
import gi
gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, Gio, Gtk


def activate(application):
    window = Gtk.ApplicationWindow(application=application, title="target")
    area = Gtk.Label(label="drop here")
    target = Gtk.DropTarget.new(Gdk.FileList, Gdk.DragAction.COPY | Gdk.DragAction.MOVE)

    def dropped(target, value, x, y):
        with open(sys.argv[1], "a") as file:
            for each in value.get_files():
                file.write(each.get_uri() + "\n")
        return True

    target.connect("drop", dropped)
    area.add_controller(target)
    window.set_child(area)
    window.present()


application = Gtk.Application(application_id="cornucopia.test.droptarget", flags=Gio.ApplicationFlags.NON_UNIQUE)
application.connect("activate", activate)
application.run(sys.argv[:1])
