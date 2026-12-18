/// Free space on the drive of a folder, before a big download.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// The bytes free for this user on the drive that holds [folder]; null when
/// it cannot be told (not Windows or Linux, or the call failed).
int? freeBytesAt(String folder) {
  if (Platform.isLinux) return _linuxFreeBytes(folder);
  if (!Platform.isWindows) return null;
  final kernel = DynamicLibrary.open('kernel32.dll');
  final getFree = kernel
      .lookupFunction<
        Int32 Function(
          Pointer<Utf16>,
          Pointer<Uint64>,
          Pointer<Uint64>,
          Pointer<Uint64>,
        ),
        int Function(
          Pointer<Utf16>,
          Pointer<Uint64>,
          Pointer<Uint64>,
          Pointer<Uint64>,
        )
      >('GetDiskFreeSpaceExW');
  return using((arena) {
    final path = folder.toNativeUtf16(allocator: arena);
    final free = arena<Uint64>();
    final total = arena<Uint64>();
    final allFree = arena<Uint64>();
    if (getFree(path, free, total, allFree) == 0) return null;
    return free.value;
  });
}

/// struct statvfs of 64-bit glibc (sys/statvfs.h; x86_64 and aarch64 have
/// the same layout, fsblkcnt_t and fsfilcnt_t are 64 bits there).
final class _StatVfs extends Struct {
  @UnsignedLong()
  external int bsize;
  @UnsignedLong()
  external int frsize;
  @Uint64()
  external int blocks;
  @Uint64()
  external int bfree;
  @Uint64()
  external int bavail;
  @Uint64()
  external int files;
  @Uint64()
  external int ffree;
  @Uint64()
  external int favail;
  @UnsignedLong()
  external int fsid;
  @UnsignedLong()
  external int flag;
  @UnsignedLong()
  external int namemax;
  @Array(6)
  external Array<Int32> spare;
}

int Function(Pointer<Utf8>, Pointer<_StatVfs>)? _statvfs;

/// statvfs: the blocks free to a user without root rights (f_bavail, what
/// `df` shows as Avail) times the fragment size they are counted in.
int? _linuxFreeBytes(String folder) {
  // A 32-bit glibc has another layout; no such build exists.
  if (sizeOf<IntPtr>() != 8) return null;
  try {
    _statvfs ??= DynamicLibrary.process()
        .lookupFunction<
          Int32 Function(Pointer<Utf8>, Pointer<_StatVfs>),
          int Function(Pointer<Utf8>, Pointer<_StatVfs>)
        >('statvfs');
  } on ArgumentError {
    return null;
  }
  return using((arena) {
    final path = folder.toNativeUtf8(allocator: arena);
    final out = arena<_StatVfs>();
    if (_statvfs!(path, out) != 0) return null;
    return out.ref.bavail * out.ref.frsize;
  });
}
