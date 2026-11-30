#!/usr/bin/env python3
"""A window titled source that starts a drag of the URIs given, as text/uri-list, as Thunar does.
With --png FILE first, it is titled image source and also offers FILE as image/png, as Firefox
does for an image."""
import sys
import gi
gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, Gio, GLib, Gtk


image = sys.argv[2] if sys.argv[1] == "--png" else None
arguments = sys.argv[3:] if image else sys.argv[1:]


def activate(application):
    window = Gtk.ApplicationWindow(application=application, title="image source" if image else "source")
    area = Gtk.Label(label="drag from here")
    source = Gtk.DragSource(actions=Gdk.DragAction.COPY)
    uris = "".join(uri + "\r\n" for uri in arguments).encode()
    providers = [Gdk.ContentProvider.new_for_bytes("text/uri-list", GLib.Bytes.new(uris))]
    if image:
        providers.append(Gdk.ContentProvider.new_for_bytes("image/png", GLib.Bytes.new(open(image, "rb").read())))
    source.set_content(Gdk.ContentProvider.new_union(providers))
    area.add_controller(source)
    window.set_child(area)
    window.present()


application = Gtk.Application(application_id="cornucopia.test.dragsource", flags=Gio.ApplicationFlags.NON_UNIQUE)
application.connect("activate", activate)
application.run([])
