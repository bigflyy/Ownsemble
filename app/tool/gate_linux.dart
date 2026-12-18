// The speed gate's window helpers on Linux (plan 23 C3), for an X11 screen
// of the gate's own (Xvfb, GDK_BACKEND=x11). On a Wayland screen nothing
// outside the app can see or close its window: there they answer 0 and
// false, and the gate says what it skipped.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Whether the gate's app windows are on an X11 screen it can query.
bool get onX11 =>
    Platform.isLinux &&
    (Platform.environment['DISPLAY'] ?? '').isNotEmpty &&
    Platform.environment['GDK_BACKEND'] == 'x11';

/// The visible (mapped) top-level window of process [pid], or 0: xdotool
/// finds it by the _NET_WM_PID that GTK sets.
int linuxVisibleWindow(int pid) {
  if (!onX11) return 0;
  final ProcessResult result;
  try {
    result = Process.runSync('xdotool', [
      'search',
      '--onlyvisible',
      '--pid',
      '$pid',
    ]);
  } on ProcessException {
    // No xdotool: the window cannot be seen.
    return 0;
  }
  if (result.exitCode != 0) return 0;
  final ids = (result.stdout as String)
      .split(RegExp(r'\s+'))
      .map(int.tryParse)
      .nonNulls;
  return ids.isEmpty ? 0 : ids.first;
}

typedef _OpenDisplay = Pointer<Void> Function(Pointer<Utf8>);
typedef _InternAtomC = UnsignedLong Function(Pointer<Void>, Pointer<Utf8>, Int);
typedef _InternAtom = int Function(Pointer<Void>, Pointer<Utf8>, int);
typedef _SendEventC = Int Function(
  Pointer<Void>,
  UnsignedLong,
  Int,
  Long,
  Pointer<Uint8>,
);
typedef _SendEvent = int Function(Pointer<Void>, int, int, int, Pointer<Uint8>);

/// Asks [window] to close the way a window manager's close button does: a
/// WM_DELETE_WINDOW client message, which GTK turns into "delete-event", the
/// same path as the user's click. xdotool has no such command (its
/// windowclose destroys the window under the app).
bool linuxCloseWindow(int window) {
  if (!onX11 || window == 0) return false;
  final x11 = DynamicLibrary.open('libX11.so.6');
  final openDisplay = x11.lookupFunction<_OpenDisplay, _OpenDisplay>(
    'XOpenDisplay',
  );
  final internAtom = x11.lookupFunction<_InternAtomC, _InternAtom>(
    'XInternAtom',
  );
  final sendEvent = x11.lookupFunction<_SendEventC, _SendEvent>('XSendEvent');
  final flush = x11
      .lookupFunction<Int Function(Pointer<Void>), int Function(Pointer<Void>)>(
        'XFlush',
      );
  final closeDisplay = x11
      .lookupFunction<Int Function(Pointer<Void>), int Function(Pointer<Void>)>(
        'XCloseDisplay',
      );
  final display = openDisplay(nullptr);
  if (display == nullptr) return false;
  return using((arena) {
    try {
      final protocols = internAtom(
        display,
        'WM_PROTOCOLS'.toNativeUtf8(allocator: arena),
        0,
      );
      final delete = internAtom(
        display,
        'WM_DELETE_WINDOW'.toNativeUtf8(allocator: arena),
        0,
      );
      // XClientMessageEvent in the 192-byte XEvent union, 64-bit layout:
      // type 0, serial 8, send_event 16, display 24, window 32,
      // message_type 40, format 48, data.l[5] from 56.
      final event = arena<Uint8>(192);
      final bytes = event.asTypedList(192)..fillRange(0, 192, 0);
      final data = bytes.buffer.asByteData(bytes.offsetInBytes, 192);
      const clientMessage = 33;
      data.setInt32(0, clientMessage, Endian.host);
      data.setInt32(16, 1, Endian.host);
      data.setUint64(24, display.address, Endian.host);
      data.setUint64(32, window, Endian.host);
      data.setUint64(40, protocols, Endian.host);
      data.setInt32(48, 32, Endian.host);
      data.setUint64(56, delete, Endian.host);
      // l[1]: CurrentTime, already 0.
      final sent = sendEvent(display, window, 0, 0, event);
      flush(display);
      return sent != 0;
    } finally {
      closeDisplay(display);
    }
  });
}
