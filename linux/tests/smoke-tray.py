"""Exercise Karuto's tray and Stop action on a private D-Bus session."""

import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time

from gi.repository import Gio, GLib

WATCHER = "org.kde.StatusNotifierWatcher"
WATCHER_PATH = "/StatusNotifierWatcher"
MENU = "com.canonical.dbusmenu"
MENU_PATH = "/MenuBar"
ITEM = "org.kde.StatusNotifierItem"
ITEM_PATH = "/StatusNotifierItem"
WATCHER_XML = f"""
<node>
  <interface name="{WATCHER}">
    <method name="RegisterStatusNotifierItem">
      <arg name="service" type="s" direction="in"/>
    </method>
    <property name="IsStatusNotifierHostRegistered" type="b" access="read"/>
  </interface>
</node>
"""


def wait_for(operation, seconds=5):
    deadline = time.monotonic() + seconds
    context = GLib.MainContext.default()
    while time.monotonic() < deadline:
        while context.pending():
            context.iteration(False)
        result = operation()
        if result:
            return result
        time.sleep(0.01)
    raise TimeoutError(f"Timed out waiting for {operation}")


def inspect_idle(pid):
    proc = Path(f"/proc/{pid}")
    smaps = (proc / "smaps_rollup").read_text()
    pss = next(int(line.split()[1]) for line in smaps.splitlines() if line.startswith("Pss:"))
    fields = (proc / "stat").read_text().rsplit(")", 1)[1].split()
    ticks = int(fields[11]) + int(fields[12])
    return pss, ticks


def exercise(binary, runtime, address):
    environment = {**os.environ, "DBUS_SESSION_BUS_ADDRESS": address,
                   "XDG_RUNTIME_DIR": str(runtime)}
    connection = Gio.DBusConnection.new_for_address_sync(
        address, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT |
        Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None,
    )
    items = []
    owned = []

    def register(_connection, _sender, _path, _interface, _method, parameters, invocation):
        items.append(parameters.unpack()[0])
        invocation.return_value(None)

    def host_registered(*_args):
        return GLib.Variant("b", True)

    interface = Gio.DBusNodeInfo.new_for_xml(WATCHER_XML).interfaces[0]
    registration = connection.register_object(WATCHER_PATH, interface, register, host_registered, None)
    owner = Gio.bus_own_name_on_connection(connection, WATCHER, Gio.BusNameOwnerFlags.NONE,
                                           lambda *_: owned.append(True), None)
    try:
        wait_for(lambda: owned)
        started = time.perf_counter()
        process = subprocess.Popen([binary, "tray"], env=environment)
        try:
            service = wait_for(lambda: items[0] if items else None)
            registration_ms = (time.perf_counter() - started) * 1000

            def call(path, interface, method, args, result=None):
                return connection.call_sync(service, path, interface, method, args,
                                            GLib.VariantType.new(result) if result else None,
                                            Gio.DBusCallFlags.NONE, 2000, None)

            def menu():
                layout = call(MENU_PATH, MENU, "GetLayout", GLib.Variant("(iias)", (0, 1, ["label"])),
                              "(u(ia{sv}av))")
                _, (_, _, entries) = layout.unpack()
                return {data["label"]: item for item, data, _ in entries if "label" in data}

            def pixmaps():
                return call(ITEM_PATH, "org.freedesktop.DBus.Properties", "Get",
                            GLib.Variant("(ss)", (ITEM, "IconPixmap")), "(v)").unpack()

            def click(item):
                call(MENU_PATH, MENU, "Event",
                     GLib.Variant("(isvu)", (item, "clicked", GLib.Variant("s", ""), 0)))

            idle_menu = menu()
            assert {"Open Capture Toolbar", "Capture Previous Area", "Restore Last Capture",
                    "Settings", "Keyboard Shortcuts", "About Karuto", "Quit Tray"} <= idle_menu.keys()
            assert "Stop Capture" not in idle_menu
            idle_icon = pixmaps()
            assert {width for width, _, _ in idle_icon[0]} == {22, 44}
            subprocess.run([binary, "tray"], check=True, timeout=2, env=environment)
            assert len(items) == 1
            pss, before = inspect_idle(process.pid)
            time.sleep(2.0)
            _, after = inspect_idle(process.pid)

            control = runtime / "karuto" / "capture-control.sock"
            with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as receiver:
                receiver.bind(str(control))
                receiver.settimeout(2)
                action = wait_for(lambda: menu().get("Stop Capture"))
                wait_for(lambda: pixmaps() != idle_icon)
                click(action)
                assert receiver.recv(8) == b"stop"
                subprocess.run([binary, "stop"], check=True, timeout=2, env=environment)
                assert receiver.recv(8) == b"stop"

            wait_for(lambda: "Stop Capture" not in menu() and pixmaps() == idle_icon)
            click(menu()["Quit Tray"])
            assert process.wait(timeout=5) == 0
            print(f"Tray registration {registration_ms:.1f} ms, idle PSS {pss} KiB, "
                  f"{after - before} CPU ticks in 2 s")
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=5)
    finally:
        Gio.bus_unown_name(owner)
        connection.unregister_object(registration)
        connection.close_sync(None)


if __name__ == "__main__":
    if len(sys.argv) != 2 or not os.access(sys.argv[1], os.X_OK):
        sys.exit(f"Usage: {sys.argv[0]} /path/to/karuto")
    with tempfile.TemporaryDirectory(prefix="karuto-tray.") as temporary:
        runtime = Path(temporary)
        os.environ["XDG_RUNTIME_DIR"] = temporary
        for key in ("DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "SWAYSOCK",
                    "HYPRLAND_INSTANCE_SIGNATURE", "DBUS_SESSION_BUS_ADDRESS"):
            os.environ.pop(key, None)
        with subprocess.Popen(
            ["dbus-daemon", "--session", "--nofork", "--print-address=1",
             f"--address=unix:path={runtime / 'bus'}"],
            stdout=subprocess.PIPE, text=True,
        ) as daemon:
            try:
                address = daemon.stdout.readline().strip()
                assert address, "Could not start the private D-Bus daemon"
                exercise(Path(sys.argv[1]).resolve(), runtime, address)
            finally:
                daemon.terminate()
