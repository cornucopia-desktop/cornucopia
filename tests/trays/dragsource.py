#!/usr/bin/env python3
"""A window titled source that starts a drag of the URIs given, as text/uri-list, as Thunar does."""
import sys
import gi
gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, Gio, GLib, Gtk


def activate(application):
    window = Gtk.ApplicationWindow(application=application, title="source")
    area = Gtk.Label(label="drag from here")
    source = Gtk.DragSource(actions=Gdk.DragAction.COPY)
    uris = "".join(uri + "\r\n" for uri in sys.argv[1:]).encode()
    source.set_content(Gdk.ContentProvider.new_for_bytes("text/uri-list", GLib.Bytes.new(uris)))
    area.add_controller(source)
    window.set_child(area)
    window.present()


application = Gtk.Application(application_id="fig.test.dragsource", flags=Gio.ApplicationFlags.NON_UNIQUE)
application.connect("activate", activate)
application.run([])
