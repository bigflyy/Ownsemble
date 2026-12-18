#!/usr/bin/env python3
"""The top bar's side of the Linux tray icon, for checks (plan 23 C1).

GNOME's AppIndicator extension finds tray icons through a
StatusNotifierWatcher on the session bus and reads their menus over
com.canonical.dbusmenu. A check runs the app on a private bus
(dbus-run-session), so its icon never reaches the owner's top bar; this
script stands in for the extension there.

  linux_tray_dbus.py watch STATE_FILE   - owns org.kde.StatusNotifierWatcher
                                          and writes each registered item
                                          ("bus-name object-path") to STATE_FILE
  linux_tray_dbus.py item STATE_FILE    - the icon's Status, Title, IconName
                                          and its menu as JSON
  linux_tray_dbus.py click STATE_FILE LABEL - clicks the menu item LABEL

Prints menu labels and states only.
"""

import json
import sys

import gi

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib  # noqa: E402

WATCHER_XML = """
<node>
  <interface name="org.kde.StatusNotifierWatcher">
    <method name="RegisterStatusNotifierItem">
      <arg type="s" direction="in" name="service"/>
    </method>
    <method name="RegisterStatusNotifierHost">
      <arg type="s" direction="in" name="service"/>
    </method>
    <property name="RegisteredStatusNotifierItems" type="as" access="read"/>
    <property name="IsStatusNotifierHostRegistered" type="b" access="read"/>
    <property name="ProtocolVersion" type="i" access="read"/>
    <signal name="StatusNotifierItemRegistered"><arg type="s"/></signal>
    <signal name="StatusNotifierItemUnregistered"><arg type="s"/></signal>
    <signal name="StatusNotifierHostRegistered"/>
  </interface>
</node>
"""


def watch(state_file):
    items = []
    loop = GLib.MainLoop()

    def write():
        with open(state_file, "w", encoding="utf-8") as out:
            out.write("".join(f"{item}\n" for item in items))

    def on_call(connection, sender, path, interface, method, params, call):
        if method == "RegisterStatusNotifierItem":
            service = params.unpack()[0]
            # Ayatana sends its object path; the bus name is the sender's.
            item = (
                f"{sender} {service}"
                if service.startswith("/")
                else f"{service} /StatusNotifierItem"
            )
            if item not in items:
                items.append(item)
                write()
            connection.emit_signal(
                None,
                "/StatusNotifierWatcher",
                "org.kde.StatusNotifierWatcher",
                "StatusNotifierItemRegistered",
                GLib.Variant("(s)", (item,)),
            )
        call.return_value(None)

    def on_get(connection, sender, path, interface, name):
        if name == "RegisteredStatusNotifierItems":
            return GLib.Variant("as", items)
        if name == "IsStatusNotifierHostRegistered":
            return GLib.Variant("b", True)
        return GLib.Variant("i", 0)

    info = Gio.DBusNodeInfo.new_for_xml(WATCHER_XML).interfaces[0]

    def on_bus(connection, name):
        connection.register_object(
            "/StatusNotifierWatcher", info, on_call, on_get, None
        )

    write()
    Gio.bus_own_name(
        Gio.BusType.SESSION,
        "org.kde.StatusNotifierWatcher",
        Gio.BusNameOwnerFlags.NONE,
        on_bus,
        None,
        lambda *_: loop.quit(),
    )
    loop.run()


def bus():
    return Gio.bus_get_sync(Gio.BusType.SESSION, None)


def call(name, path, interface, method, args, reply):
    return bus().call_sync(
        name, path, interface, method, args, GLib.VariantType(reply),
        Gio.DBusCallFlags.NONE, 5000, None,
    ).unpack()


def prop(name, path, interface, key):
    return call(
        name, path, "org.freedesktop.DBus.Properties", "Get",
        GLib.Variant("(ss)", (interface, key)), "(v)",
    )[0]


def the_item(state_file):
    with open(state_file, encoding="utf-8") as lines:
        items = [line.split() for line in lines if line.strip()]
    if not items:
        raise SystemExit("no tray icon registered")
    return items[-1]


def menu(name, item_path):
    menu_path = prop(name, item_path, "org.kde.StatusNotifierItem", "Menu")
    _, layout = call(
        name, menu_path, "com.canonical.dbusmenu", "GetLayout",
        GLib.Variant("(iias)", (0, -1, [])), "(u(ia{sv}av))",
    )
    entries = []

    def walk(node):
        node_id, props, children = node
        if node_id != 0:
            entries.append({
                "id": node_id,
                "label": props.get("label", ""),
                "type": props.get("type", "standard"),
                "enabled": props.get("enabled", True),
                "visible": props.get("visible", True),
            })
        for child in children:
            walk(child)

    walk(layout)
    return menu_path, entries


def item(state_file):
    name, path = the_item(state_file)
    key = "org.kde.StatusNotifierItem"
    _, entries = menu(name, path)
    print(json.dumps({
        "status": prop(name, path, key, "Status"),
        "title": prop(name, path, key, "Title"),
        "icon": prop(name, path, key, "IconName"),
        "menu": entries,
    }, ensure_ascii=False))


def click(state_file, label):
    name, path = the_item(state_file)
    menu_path, entries = menu(name, path)
    matches = [e for e in entries if e["label"] == label]
    if not matches:
        raise SystemExit(f"no menu item {label!r}")
    call(
        name, menu_path, "com.canonical.dbusmenu", "Event",
        GLib.Variant(
            "(isvu)", (matches[0]["id"], "clicked", GLib.Variant("i", 0), 0)
        ),
        "()",
    )
    print("clicked")


if __name__ == "__main__":
    command, state = sys.argv[1], sys.argv[2]
    if command == "watch":
        watch(state)
    elif command == "item":
        item(state)
    elif command == "click":
        click(state, sys.argv[3])
    else:
        raise SystemExit(f"unknown command {command}")
