#!/usr/bin/env python3
"""A window titled four, which exports its handle to a second process, as an app does for a portal.
That process opens a dialog titled portal with four as its parent, through xdg-foreign."""
import subprocess, sys
import gi
gi.require_version("Gtk", "4.0")
gi.require_version("GdkWayland", "4.0")
from gi.repository import GdkWayland, Gio, GLib, Gtk  # GdkWayland adds export_handle to the surface


def open_parent(application):
    parent = Gtk.ApplicationWindow(application=application, title="four")
    parent.present()

    def exported(toplevel, handle):
        subprocess.Popen([sys.executable, __file__, handle])

    GLib.timeout_add(500, lambda: parent.get_surface().export_handle(exported) and GLib.SOURCE_REMOVE)


def open_dialog(application, handle):
    dialog = Gtk.Window(application=application, title="portal", default_width=200, default_height=100)
    dialog.realize()
    dialog.get_surface().set_transient_for_exported(handle)
    dialog.present()


application = Gtk.Application(application_id="cornucopia.test.foreign", flags=Gio.ApplicationFlags.NON_UNIQUE)
if len(sys.argv) > 1:
    application.connect("activate", open_dialog, sys.argv[1])
else:
    application.connect("activate", open_parent)
application.run([])
