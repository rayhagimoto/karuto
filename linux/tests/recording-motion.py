"""Give each presented frame a machine-readable visual ID."""

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import Gio, Gtk

frame = 0


def tick(area, _clock):
    global frame
    frame += 1
    area.queue_draw()
    return True


def paint(_area, context, _width, _height):
    context.set_source_rgb(0.24, 0.36, 0.68)
    context.paint()
    for bit in range(12):
        shade = float((frame >> bit) & 1)
        context.set_source_rgb(shade, shade, shade)
        context.rectangle(20 + bit * 8, 30, 8, 60)
        context.fill()


def open_window(app):
    window = Gtk.ApplicationWindow(application=app)
    area = Gtk.DrawingArea()
    area.set_draw_func(paint)
    area.add_tick_callback(tick)
    window.set_child(area)
    window.fullscreen()
    window.present()


app = Gtk.Application(application_id="local.karuto.MotionFixture", flags=Gio.ApplicationFlags.NON_UNIQUE)
app.connect("activate", open_window)
app.run([])
