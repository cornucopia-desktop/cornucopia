#!/usr/bin/env python3
"""A window titled three, then a dialog titled child whose parent it is."""
import gi
gi.require_version("Gtk", "4.0")
from gi.repository import Gio, GLib, Gtk


def activate(application):
    parent = Gtk.ApplicationWindow(application=application, title="three")
    parent.present()

    def open_child():
        Gtk.Window(title="child", transient_for=parent, default_width=200, default_height=100).present()
        return GLib.SOURCE_REMOVE

    GLib.timeout_add(500, open_child)


application = Gtk.Application(application_id="cornucopia.test.family", flags=Gio.ApplicationFlags.NON_UNIQUE)
application.connect("activate", activate)
application.run([])
