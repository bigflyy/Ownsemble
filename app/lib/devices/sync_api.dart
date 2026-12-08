/// The sync server's API as the app calls it (plan 15 E1b): one method per
/// route of OracleServer's infra/services/ownsemble-sync/README.md
/// (protocol 1). Only transport lives here: what to send and what an answer
/// means for the library is the engine's job.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'device_list.dart';
import 'sync_seal.dart';
import 'sync_snapshot.dart' show syncProtocol;

/// The server the app syncs with unless told otherwise.
const defaultSyncServer = 'https://ownsemble.oraoraora.duckdns.org';

/// The server answered with an error: `{"error": code, "detail": text}` and,
/// for some codes, more fields ([extra]).
class SyncApiError implements Exception {
  const SyncApiError(
    this.status,
    this.code,
    this.detail, [
    this.extra = const {},
  ]);

  final int status;

  /// The server's error word: `pass`, `full`, `range`, `snapshot`, ...
  final String code;
  final String detail;
  final Map<String, Object?> extra;

  /// 409 `range`: how far the server holds this device's batches.
  int? get haveSeq => switch (extra['have']) {
    final int have => have,
    _ => null,
  };

  /// 409 `notNext`: the epoch of the list the server holds.
  int? get epoch => switch (extra['epoch']) {
    final int epoch => epoch,
    _ => null,
  };

  /// 429: seconds to wait.
  int? get retryAfter => switch (extra['retryAfter']) {
    final int seconds => seconds,
    _ => null,
  };

  bool get isNoGroup => status == 404 && code == 'group';

  @override
  String toString() => 'SyncApiError($status $code: $detail)';
}

/// The server could not be reached, or the line broke mid-answer: the
/// round is tried again later.
class SyncUnreachable implements Exception {
  const SyncUnreachable(this.reason);

  final String reason;

  @override
  String toString() => 'SyncUnreachable: $reason';
}

/// What `GET .../summary` says the server holds (protocol section 4).
class ServerSummary {
  const ServerSummary({
    required this.protocol,
    required this.have,
    required this.snapshot,
    required this.epoch,
    required this.recovery,
    required this.writeSnapshot,
  });

  final int protocol;

  /// Per device, the highest sequence the server can hand out unbroken.
  final Map<String, int> have;

  /// The committed snapshot: its number and what it covers; null if none.
  final ({int number, Map<String, int> covers})? snapshot;

  /// The epoch and recovery lookup id of the list the server holds.
  final int epoch;
  final String recovery;

  /// The server asks a device to write a snapshot.
  final bool writeSnapshot;
}

/// A snapshot as the server lists it, before its chunks are fetched.
class ServerSnapshot {
  const ServerSnapshot(this.number, this.header, this.signature, this.chunks);

  final int number;
  final String header;
  final Uint8List signature;
  final int chunks;
}

/// An open snapshot upload: its number, when the lease ends and which
/// chunks the server already has (a resumed upload).
class SnapshotUpload {
  const SnapshotUpload(this.number, this.expiresMs, this.have);

  final int number;
  final int expiresMs;
  final Set<int> have;
}

/// Who a request comes from: a device of a group and its token.
class SyncAuth {
  const SyncAuth({
    required this.group,
    required this.device,
    required this.token,
  });

  final String group;
  final String device;
  final DeviceToken token;
}

/// Calls the sync server at [server]. Requests that need a device carry
/// [auth]; group creation, recovery lookups, putting lists and the joining
/// side of pairing need none.
class SyncApi {
  SyncApi(
    String server, {
    this.auth,
    HttpClient? http,
    this.timeout = const Duration(seconds: 60),
    this.chunkTimeout = const Duration(minutes: 3),
    int Function()? localMs,
  }) : base = Uri.parse(server.endsWith('/') ? server : '$server/'),
       _http =
           http ??
           (HttpClient()..connectionTimeout = const Duration(seconds: 15)),
       _ownsHttp = http == null,
       _localMs = localMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Uri base;
  final SyncAuth? auth;

  /// How long one answer may take; snapshot chunks, batch uploads (up to
  /// 1 MB) and pages of changes (up to some 5 MB) get [chunkTimeout], for a
  /// slow mobile line.
  final Duration timeout;
  final Duration chunkTimeout;

  final HttpClient _http;
  final bool _ownsHttp;
  final int Function() _localMs;

  /// The server's clock minus this device's at the last answer, from its
  /// `Ownsemble-Time` header; null until an answer came.
  int? clockOffsetMs;

  String get _group => _auth.group;

  SyncAuth get _auth =>
      auth ?? (throw StateError('this request needs a device of a group'));

  void close() {
    if (_ownsHttp) _http.close(force: true);
  }

  // ------------------------------------------------------------ the routes

  /// `GET /health`: whether the server is up.
  Future<bool> health() async {
    final answer = await _send('GET', 'health', authorized: false);
    return answer.status == 200 && utf8.decode(answer.body) == 'ok';
  }

  /// `POST /v1/groups`: makes the group with its epoch 1 [list]. Refusals:
  /// 403 `pass`, `closed`, `full`; 409 `exists`, `recovery`.
  Future<void> createGroup(String pass, SignedDeviceList list) async {
    await _json(
      'POST',
      'v1/groups',
      authorized: false,
      body: {'pass': pass, 'list': _listJson(list)},
    );
  }

  Future<ServerSummary> summary() async {
    final json = await _json('GET', 'v1/groups/$_group/summary');
    final snapshot = json['snapshot'];
    return ServerSummary(
      protocol: json['protocol'] as int,
      have: _seqMap(json['have']),
      snapshot: snapshot is Map<String, Object?>
          ? (
              number: snapshot['number'] as int,
              covers: _seqMap(snapshot['covers']),
            )
          : null,
      epoch: json['epoch'] as int,
      recovery: json['recovery'] as String,
      writeSnapshot: json['writeSnapshot'] == true,
    );
  }

  /// `POST .../batches`: returns how far the server now holds this device.
  /// 409 `range` (with [SyncApiError.haveSeq]) when it is not the next.
  Future<int> uploadBatch(SealedBatch batch) async {
    final json = await _json(
      'POST',
      'v1/groups/$_group/batches',
      body: {
        'header': batch.header,
        'body': b64url(batch.body),
        'signature': b64url(batch.signature),
      },
      wait: chunkTimeout,
    );
    return json['have'] as int;
  }

  /// `GET .../changes`: the stored batches above [have]; `more` when the
  /// answer was cut and the device should ask again. 410 `snapshot` when
  /// the server cannot give an unbroken run.
  Future<({List<SealedBatch> batches, bool more})> changes(
    Map<String, int> have,
  ) async {
    final query = [
      for (final MapEntry(:key, :value) in have.entries)
        if (value > 0) '$key:$value',
    ].join(',');
    final json = await _json(
      'GET',
      'v1/groups/$_group/changes',
      query: query.isEmpty ? null : {'have': query},
      wait: chunkTimeout,
    );
    return (
      batches: [
        for (final item in json['batches'] as List<Object?>)
          if (item case {
            'header': final String header,
            'body': final String body,
            'signature': final String signature,
          })
            SealedBatch(header, fromB64url(body), fromB64url(signature)),
      ],
      more: json['more'] == true,
    );
  }

  Future<void> ack(Map<String, int> have) async {
    await _json(
      'POST',
      'v1/groups/$_group/ack',
      body: {
        'protocol': syncProtocol,
        'group': _group,
        'device': _auth.device,
        'have': have,
      },
    );
  }

  /// The committed snapshot; null when there is none yet.
  Future<ServerSnapshot?> snapshot() async {
    try {
      final json = await _json('GET', 'v1/groups/$_group/snapshot');
      return ServerSnapshot(
        json['number'] as int,
        json['header'] as String,
        fromB64url(json['signature'] as String),
        json['chunks'] as int,
      );
    } on SyncApiError catch (error) {
      if (error.status == 404 && error.code == 'snapshot') return null;
      rethrow;
    }
  }

  /// One sealed chunk of snapshot [number]; 410 `gone` once replaced.
  Future<Uint8List> snapshotChunk(int number, int index) async {
    final answer = await _send(
      'GET',
      'v1/groups/$_group/snapshot/$number/chunks/$index',
      wait: chunkTimeout,
    );
    _check(answer);
    return answer.body;
  }

  /// Opens or resumes this device's snapshot upload; 409 `busy` when
  /// another device holds the slot.
  Future<SnapshotUpload> openUpload() async {
    final json = await _json('POST', 'v1/groups/$_group/snapshot');
    return SnapshotUpload(json['number'] as int, json['expiresMs'] as int, {
      for (final index in json['have'] as List<Object?>) index as int,
    });
  }

  Future<void> putChunk(int number, int index, Uint8List chunk) async {
    final answer = await _send(
      'PUT',
      'v1/groups/$_group/snapshot/uploads/$number/chunks/$index',
      bytes: chunk,
      wait: chunkTimeout,
    );
    _check(answer);
  }

  /// Commits upload [number]; 409 `chunks` (some missing) or `covers` (it
  /// covers less than the snapshot there).
  Future<void> commitUpload(int number, String header, Uint8List signature) =>
      _json(
        'POST',
        'v1/groups/$_group/snapshot/uploads/$number/commit',
        body: {'header': header, 'signature': b64url(signature)},
      );

  /// Puts this device's now playing; 409 `older` when the slot holds a
  /// higher number.
  Future<void> putNow(SealedNow now) => _json(
    'PUT',
    'v1/groups/$_group/now/${_auth.device}',
    body: {
      'header': now.header,
      'body': b64url(now.body),
      'signature': b64url(now.signature),
    },
  );

  Future<List<SealedNow>> now() async {
    final json = await _json('GET', 'v1/groups/$_group/now');
    return [
      for (final item in json['now'] as List<Object?>)
        if (item case {
          'header': final String header,
          'body': final String body,
          'signature': final String signature,
        })
          SealedNow(header, fromB64url(body), fromB64url(signature)),
    ];
  }

  /// The device lists after epoch [after], in order (not checked here).
  Future<List<SignedDeviceList>> lists(int after) async {
    final json = await _json(
      'GET',
      'v1/groups/$_group/devices',
      query: {'after': '$after'},
    );
    return _readLists(json['lists']);
  }

  /// Puts next lists of [group] in order; their signatures authorize them,
  /// so no token. Returns the server's epoch; 409 `notNext` with
  /// [SyncApiError.epoch].
  Future<int> putLists(String group, List<SignedDeviceList> lists) async {
    final json = await _json(
      'PUT',
      'v1/groups/$group/devices',
      authorized: false,
      body: {
        'lists': [for (final list in lists) _listJson(list)],
      },
    );
    return json['epoch'] as int;
  }

  /// The group of a recovery code's lookup id and its whole chain of lists
  /// from epoch 1; 404 `recovery` when no group has it.
  Future<({String group, List<SignedDeviceList> lists})> recovery(
    String lookupId,
  ) async {
    final json = await _json('GET', 'v1/recovery/$lookupId', authorized: false);
    return (group: json['group'] as String, lists: _readLists(json['lists']));
  }

  /// Opens a pairing mailbox (the showing device): its 16-byte token as
  /// base64url and when it closes.
  Future<({String token, int expiresMs})> openMailbox() async {
    final json = await _json('POST', 'v1/groups/$_group/pair');
    return (
      token: json['token'] as String,
      expiresMs: json['expiresMs'] as int,
    );
  }

  /// Posts pairing message [number] (1 by the joiner, 2 by the shower).
  Future<void> postPairMessage(
    String token,
    int number,
    List<int> message,
  ) async {
    final answer = await _send(
      'POST',
      'v1/pair/$token/$number',
      bytes: message,
      authorized: number == 2,
    );
    _check(answer);
  }

  /// Reads pairing message [number], waiting up to 25 s on the server;
  /// null when it has not come yet.
  Future<Uint8List?> takePairMessage(String token, int number) async {
    final answer = await _send(
      'GET',
      'v1/pair/$token/$number',
      authorized: number == 1,
    );
    if (answer.status == 204) return null;
    _check(answer);
    return answer.body;
  }

  // ------------------------------------------------------------ transport

  Future<Map<String, Object?>> _json(
    String method,
    String path, {
    Map<String, Object?>? body,
    Map<String, String>? query,
    bool authorized = true,
    Duration? wait,
  }) async {
    final answer = await _send(
      method,
      path,
      json: body,
      query: query,
      authorized: authorized,
      wait: wait,
    );
    _check(answer);
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(answer.body));
    } on FormatException {
      throw SyncApiError(answer.status, 'answer', 'not JSON');
    }
    if (decoded is! Map<String, Object?>) {
      throw SyncApiError(answer.status, 'answer', 'not a JSON object');
    }
    return decoded;
  }

  void _check(_Answer answer) {
    if (answer.status >= 200 && answer.status < 300) return;
    Map<String, Object?> json = const {};
    try {
      final decoded = jsonDecode(utf8.decode(answer.body));
      if (decoded is Map<String, Object?>) json = decoded;
    } on FormatException {
      // A proxy's page (Caddy's 502 while the service restarts).
    }
    final code = json['error'];
    throw SyncApiError(
      answer.status,
      code is String ? code : 'http',
      json['detail'] is String
          ? json['detail'] as String
          : 'HTTP ${answer.status}',
      {
        for (final MapEntry(:key, :value) in json.entries)
          if (key != 'error' && key != 'detail') key: value,
      },
    );
  }

  Future<_Answer> _send(
    String method,
    String path, {
    Map<String, Object?>? json,
    List<int>? bytes,
    Map<String, String>? query,
    bool authorized = true,
    Duration? wait,
  }) async {
    final uri = base.resolve(path).replace(queryParameters: query);
    try {
      return await _exchange(
        method,
        uri,
        json,
        bytes,
        authorized,
      ).timeout(wait ?? timeout);
    } on TimeoutException {
      throw const SyncUnreachable('no answer in time');
    } on SocketException catch (error) {
      throw SyncUnreachable(error.message);
    } on HandshakeException catch (error) {
      throw SyncUnreachable('TLS: ${error.message}');
    } on HttpException catch (error) {
      throw SyncUnreachable(error.message);
    }
  }

  Future<_Answer> _exchange(
    String method,
    Uri uri,
    Map<String, Object?>? json,
    List<int>? bytes,
    bool authorized,
  ) async {
    final request = await _http.openUrl(method, uri);
    if (authorized) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        _auth.token.authorization(_auth.device),
      );
    }
    if (json != null) {
      final data = utf8.encode(jsonEncode(json));
      request.headers.contentType = ContentType.json;
      request.contentLength = data.length;
      request.add(data);
    } else if (bytes != null) {
      request.headers.contentType = ContentType.binary;
      request.contentLength = bytes.length;
      request.add(bytes);
    } else {
      request.contentLength = 0;
    }
    final response = await request.close();
    final body = BytesBuilder(copy: false);
    await response.forEach(body.add);
    final serverMs = int.tryParse(
      response.headers.value('ownsemble-time') ?? '',
    );
    if (serverMs != null) clockOffsetMs = serverMs - _localMs();
    return _Answer(response.statusCode, body.takeBytes());
  }

  static Map<String, Object?> _listJson(SignedDeviceList list) => {
    'text': list.text,
    'signature': b64url(list.signature),
  };

  static List<SignedDeviceList> _readLists(Object? json) => [
    for (final item in json as List<Object?>)
      if (item case {'text': final String text, 'signature': final String sig})
        SignedDeviceList.read(text, fromB64url(sig))
      else
        throw const SyncApiError(200, 'answer', 'a list without text'),
  ];

  static Map<String, int> _seqMap(Object? json) => {
    for (final MapEntry(:key, :value) in (json as Map<String, Object?>).entries)
      key: value as int,
  };
}

class _Answer {
  const _Answer(this.status, this.body);

  final int status;
  final Uint8List body;
}
