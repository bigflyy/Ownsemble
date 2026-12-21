/// Which service an upload key names (plan 24 B2b).
///
/// Upload keys are opaque strings in the library: a version choice's file,
/// a found version, a lyrics route. VK's are "ownerId_audioId" and never
/// hold a colon; every other service's carry a prefix, `sc:<track id>` for
/// SoundCloud. A key is parsed here once, so VK-only actions (adding to VK,
/// playlists, VK's lyrics and similar songs) can refuse other services
/// instead of sending VK a key it cannot read.
library;

/// The service an upload is on.
enum UploadProvider {
  vk,
  soundcloud,

  /// A prefix this build does not know (a newer build's service): never
  /// sent to VK, never played.
  unknown,
}

/// One upload key, read.
class UploadRef {
  const UploadRef._(this.provider, this.id);

  /// The SoundCloud song [trackId].
  UploadRef.soundCloud(int trackId)
    : this._(UploadProvider.soundcloud, '$trackId');

  /// Reads [key]: no colon is VK's "ownerId_audioId", "sc:" is SoundCloud.
  factory UploadRef.parse(String key) {
    final colon = key.indexOf(':');
    if (colon < 0) return UploadRef._(UploadProvider.vk, key);
    final id = key.substring(colon + 1);
    return switch (key.substring(0, colon)) {
      soundCloudPrefix => UploadRef._(UploadProvider.soundcloud, id),
      _ => UploadRef._(UploadProvider.unknown, key),
    };
  }

  static const soundCloudPrefix = 'sc';

  final UploadProvider provider;

  /// The service's own id: VK's "ownerId_audioId", SoundCloud's track id,
  /// or the whole key for an unknown service.
  final String id;

  bool get isVk => provider == UploadProvider.vk;

  /// SoundCloud's track id; null for other services or a malformed id.
  int? get soundCloudId =>
      provider == UploadProvider.soundcloud ? int.tryParse(id) : null;

  /// The key as the library stores it.
  String get key => switch (provider) {
    UploadProvider.vk || UploadProvider.unknown => id,
    UploadProvider.soundcloud => '$soundCloudPrefix:$id',
  };

  @override
  bool operator ==(Object other) =>
      other is UploadRef && other.provider == provider && other.id == id;

  @override
  int get hashCode => Object.hash(provider, id);

  @override
  String toString() => key;
}

/// Whether [key] is a VK upload, so VK may be asked about it.
bool isVkUploadKey(String key) => !key.contains(':');
