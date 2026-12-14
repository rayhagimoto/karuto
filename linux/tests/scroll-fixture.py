"""A private Wayland document with distinct rows and deterministic scroll steps."""

import random
import signal

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import Gio, GLib, Gtk

HEIGHT = 1300
rng = random.Random(52)
marks = [
    (rng.random(), rng.random(), rng.random(), rng.uniform(0, 580), rng.uniform(20, 100))
    for _ in range(HEIGHT // 5)
]


def paint(_widget, context, _width, _height):
    context.set_source_rgb(0.95, 0.92, 0.84)
    context.paint()
    for index, (red, green, blue, x, length) in enumerate(marks):
        context.set_source_rgb(red, green, blue)
        context.rectangle(0, index * 5, 72 + abs(x - 300), 5)
        context.rectangle(x, index * 5, length, 5)
        context.fill()
        context.set_source_rgb(blue, red, green)
        context.rectangle(490 + x / 9, index * 5, length * 1.1, 5)
        context.fill()


def open_window(app):
    window = Gtk.ApplicationWindow(application=app)
    window.set_title("Karuto Scroll Fixture")
    area = Gtk.DrawingArea()
    area.set_content_width(600)
    area.set_content_height(HEIGHT)
    area.set_draw_func(paint)
    scroller = Gtk.ScrolledWindow()
    scroller.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.EXTERNAL)
    scroller.set_child(area)
    adjustment = scroller.get_vadjustment()

    def scroll_step():
        adjustment.set_value(adjustment.get_value() + 65)
        return True

    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR1, scroll_step)
    window.set_child(scroller)
    window.fullscreen()
    window.present()


app = Gtk.Application(application_id="local.karuto.ScrollFixture", flags=Gio.ApplicationFlags.NON_UNIQUE)
app.connect("activate", open_window)
app.run([])
