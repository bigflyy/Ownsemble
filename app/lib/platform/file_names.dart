/// File names Windows accepts (and Linux, whose names hold at most 255
/// bytes), free names beside existing files, and the user's known folders
/// (Videos, Music), shared by karaoke videos and readable song files.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// The longest "Artist - Title" part of a name, in characters: with the
/// folder and the bracket the whole path stays well under Windows' 260.
const _stemMax = 150;

/// The longest part in UTF-8 bytes off Windows: Linux file systems take at
/// most 255 bytes a name, and a Cyrillic letter is two (150 of them were
/// 300). 200 leaves room for " (karaoke, no voice, vertical) (99).mp4".
const _stemMaxBytes = 200;

/// Names Windows keeps for devices. Windows compares the part before the
/// first dot with its trailing spaces removed ("con .x" is CON too).
final _reserved = RegExp(
  // The superscript digits one, two and three count as digits there.
  '^(con|prn|aux|nul|conin\\\$|conout\\\$|com[0-9¹²³]|'
  'lpt[0-9¹²³])\$',
  caseSensitive: false,
);

bool _isDeviceName(String name) {
  final dot = name.indexOf('.');
  final base = (dot < 0 ? name : name.substring(0, dot)).trimRight();
  return _reserved.hasMatch(base);
}

/// Characters Windows refuses in a file name, and control characters.
final _refused = RegExp(r'[<>:"/\\|?*\x00-\x1f]');

/// [text] made safe as part of a Windows file name: refused characters
/// become '_', runs of spaces one space, no dots or spaces at the end, at
/// most [max] UTF-16 units (whole characters, never half a pair) and at
/// most [maxBytes] UTF-8 bytes. [maxBytes] defaults to no cap on Windows
/// (its names are counted in UTF-16 units) and 200 elsewhere.
String safeFileNamePart(String text, {int max = _stemMax, int? maxBytes}) {
  final byteCap = maxBytes ?? (Platform.isWindows ? null : _stemMaxBytes);
  // Tabs and line breaks are spaces first; other control characters and
  // the refused ones become '_'.
  var safe = text
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(_refused, '_')
      .trim();
  // At most [max] UTF-16 units (NTFS counts those; an emoji is two) and
  // [byteCap] UTF-8 bytes (ext4 counts those), never half a character.
  if (safe.length > max || (byteCap != null && safe.length * 3 > byteCap)) {
    final kept = StringBuffer();
    var bytes = 0;
    for (final rune in safe.runes) {
      final units = rune > 0xFFFF ? 2 : 1;
      final runeBytes = rune < 0x80
          ? 1
          : rune < 0x800
          ? 2
          : rune < 0x10000
          ? 3
          : 4;
      if (kept.length + units > max) break;
      if (byteCap != null && bytes + runeBytes > byteCap) break;
      kept.writeCharCode(rune);
      bytes += runeBytes;
    }
    safe = kept.toString();
  }
  safe = safe.replaceFirst(RegExp(r'[. ]+$'), '');
  if (_isDeviceName(safe)) safe = '_$safe';
  return safe;
}

/// [name] in [folder], or "stem (2).mp4", "stem (3).mp4" ... when a file of
/// that name exists.
File freeTarget(Directory folder, String name) {
  final first = File(p.join(folder.path, name));
  if (!first.existsSync()) return first;
  final stem = p.basenameWithoutExtension(name);
  final extension = p.extension(name);
  for (var n = 2; ; n++) {
    final next = File(p.join(folder.path, '$stem ($n)$extension'));
    if (!next.existsSync()) return next;
  }
}

final class _Guid extends Struct {
  @Uint32()
  external int data1;
  @Uint16()
  external int data2;
  @Uint16()
  external int data3;
  @Array(8)
  external Array<Uint8> data4;
}

/// A Windows known folder's path through SHGetKnownFolderPath: [data1],
/// [data2], [data3] and the 8 bytes of [tail] are its GUID. Null off Windows
/// or when it fails.
String? knownFolderPath(int data1, int data2, int data3, List<int> tail) {
  if (!Platform.isWindows) return null;
  try {
    final shell = DynamicLibrary.open('shell32.dll');
    final ole = DynamicLibrary.open('ole32.dll');
    final getPath = shell
        .lookupFunction<
          Int32 Function(
            Pointer<_Guid>,
            Uint32,
            IntPtr,
            Pointer<Pointer<Utf16>>,
          ),
          int Function(Pointer<_Guid>, int, int, Pointer<Pointer<Utf16>>)
        >('SHGetKnownFolderPath');
    final free = ole
        .lookupFunction<
          Void Function(Pointer<Void>),
          void Function(Pointer<Void>)
        >('CoTaskMemFree');
    final id = calloc<_Guid>();
    final out = calloc<Pointer<Utf16>>();
    try {
      id.ref
        ..data1 = data1
        ..data2 = data2
        ..data3 = data3;
      for (var i = 0; i < 8; i++) {
        id.ref.data4[i] = tail[i];
      }
      final result = getPath(id, 0, 0, out);
      final pointer = out.value;
      if (pointer == nullptr) return null;
      // Freed even when the call failed, as its documentation asks.
      final path = result == 0 ? pointer.toDartString() : '';
      free(pointer.cast());
      return path.isEmpty ? null : path;
    } finally {
      calloc.free(id);
      calloc.free(out);
    }
  } on Object {
    return null;
  }
}

/// The user's [xdgName] folder ('MUSIC', 'VIDEOS') off Windows, from
/// user-dirs.dirs in the config folder (where xdg-user-dirs keeps the
/// desktop's choice, translated or moved), else HOME/[fallback]. [env]
/// stands in for the environment in tests. POSIX paths on every system:
/// the file is an XDG one.
String xdgUserFolder(
  String xdgName,
  String fallback, {
  Map<String, String>? env,
}) {
  final environment = env ?? Platform.environment;
  final home = environment['HOME'] ?? '.';
  final config = environment['XDG_CONFIG_HOME'];
  final configDir = config != null && p.posix.isAbsolute(config)
      ? config
      : p.posix.join(home, '.config');
  try {
    final file = File(p.posix.join(configDir, 'user-dirs.dirs'));
    if (file.existsSync()) {
      final found = xdgUserDirOf(file.readAsStringSync(), xdgName, home);
      if (found != null) return found;
    }
  } on FileSystemException {
    // Unreadable: the plain folder below.
  }
  return p.posix.join(home, fallback);
}

/// XDG_[name]_DIR from a user-dirs.dirs [text]: "$HOME/Music" or an
/// absolute path in double quotes (the file's only two forms). Null when
/// missing, relative, or HOME itself (xdg-user-dirs' way of saying the
/// folder is off).
String? xdgUserDirOf(String text, String name, String home) {
  final match = RegExp(
    '^\\s*XDG_${RegExp.escape(name)}_DIR\\s*=\\s*"(.*)"\\s*\$',
    multiLine: true,
  ).firstMatch(text);
  if (match == null) return null;
  // Backslashes only escape the next character there.
  var value = match
      .group(1)!
      .replaceAllMapped(RegExp(r'\\(.)'), (m) => m.group(1)!);
  if (value == r'$HOME') return null;
  if (value.startsWith(r'$HOME/')) {
    value = p.posix.join(home, value.substring(6));
  }
  if (!p.posix.isAbsolute(value)) return null;
  value = p.posix.normalize(value);
  return p.posix.equals(value, home) ? null : value;
}
