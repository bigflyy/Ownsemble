import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// VK's own public web-client id and API version, as observed on vk.ru.
const webClientId = '6287487';
const apiVersion = '5.289';

/// The browser the app's VK requests claim to be; the Android login page
/// claims the same, so its session is made for this client.
const vkUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36 Edg/141.0.0.0';

/// One cookie of the saved browser session.
class SessionCookie {
  const SessionCookie(this.name, this.value, this.domain);
  final String name;
  final String value;
  final String domain;

  /// Standard cookie domain matching: ".vk.ru" matches "login.vk.ru".
  bool appliesTo(String host) {
    final bare = domain.startsWith('.') ? domain.substring(1) : domain;
    return host == bare || host.endsWith('.$bare');
  }

  /// Reads the session saved by the login helper (a JSON list of cookies).
  static List<SessionCookie> loadAll(File file) =>
      listFromJson(file.readAsStringSync(encoding: utf8));

  /// Reads a JSON list of cookies.
  static List<SessionCookie> listFromJson(String text) {
    final entries = jsonDecode(text) as List;
    return [
      for (final entry in entries.cast<Map<String, dynamic>>())
        SessionCookie(
          entry['name'] as String,
          entry['value'] as String,
          entry['domain'] as String,
        ),
    ];
  }

  /// Writes [cookies] as [listFromJson] reads them.
  static String listToJson(List<SessionCookie> cookies) => jsonEncode([
    for (final cookie in cookies)
      {'name': cookie.name, 'value': cookie.value, 'domain': cookie.domain},
  ]);
}

/// Raised when VK answers with an error. Never contains tokens or URLs.
class VkException implements Exception {
  VkException(this.message, {this.transient = false, this.code});
  final String message;

  /// VK's error code, when VK answered with one.
  final int? code;

  /// Whether VK refuses because of too many requests: error 14 (a captcha
  /// is wanted) or 9 (flood control). Sending more only makes it last.
  bool get slowDown => code == 14 || code == 9;

  /// Whether the same request may work when sent again: a stalled
  /// connection or an overloaded VK server, not a refusal.
  final bool transient;
  @override
  String toString() => 'VkException: $message';
}

/// What VK offers for one song. Never logged: [link] is a private link.
class VkStream {
  const VkStream({
    this.link,
    this.restricted = false,
    this.untilRelease = false,
    this.playlistLinks = 0,
    this.restrictedCode,
  });

  /// VK's `content_restricted` code when it gives no link, or null. Seen
  /// on real VK (plan 07, A3): 1 the musician's choice ([restricted]), 2 not
  /// in the account's region (VK adds that a VPN can cause it), 3 only with a
  /// subscription, 5 until the release ([untilRelease]), 7 once, unread.
  final int? restrictedCode;

  /// Fresh link to the audio; null when VK gives none.
  final Uri? link;

  /// How many HLS playlist links VK gave for this song on this request,
  /// counted in [VkClient.resolveStream]. 0 on almost every song.
  final int playlistLinks;

  /// VK's `content_restricted` is 1: `audio.getRestrictionPopup` says the
  /// musician or their representative decided the song is unavailable.
  /// Other codes were never seen, so nothing is claimed about them.
  final bool restricted;

  /// VK's `content_restricted` is 5 (first seen 2026-11-06): the popup says
  /// access opens after the song's official release.
  final bool untilRelease;
}

/// Calls one VK web API method and returns its `response` value.
typedef VkApiCall = Future<Object?> Function(
  String method,
  Map<String, String> params,
);

/// Called after every request of a [VkClient]: null when VK answered (also
/// with an error of its own), else the error the request failed with. The
/// app sets it to its connection watch (plan 20); null leaves requests
/// unwatched, as in tests and tools.
void Function(Object? error)? vkNetworkReport;

/// Minimal VK web API client working from a saved browser session.
///
/// Gets a short-lived web token from the session cookies and refreshes it
/// shortly before it expires.
class VkClient {
  /// [requestTimeout] is the longest wait for one whole request and
  /// [silenceTimeout] the longest wait with no bytes from VK. A click needs
  /// the short defaults; the background sync passes longer limits so a slow
  /// but working line can still deliver a big page.
  VkClient(
    this._cookies, {
    this.requestTimeout = const Duration(seconds: 15),
    this.silenceTimeout = const Duration(seconds: 15),
  }) : _http = HttpClient()
         ..userAgent = vkUserAgent
         ..connectionTimeout = const Duration(seconds: 10);

  /// Longest wait for one VK request; without it a stalled request would
  /// leave a click hanging forever.
  final Duration requestTimeout;

  /// Longest wait for the next bytes of a reply.
  final Duration silenceTimeout;

  final List<SessionCookie> _cookies;
  final HttpClient _http;
  String? _token;
  int _userId = 0;
  DateTime _tokenExpiry = DateTime.fromMillisecondsSinceEpoch(0);

  /// The logged-in user's id; valid after [ensureToken].
  int get userId => _userId;

  /// Makes sure a token valid for at least one more minute is at hand.
  Future<void> ensureToken() async {
    final soon = DateTime.now().add(const Duration(minutes: 1));
    if (_token != null && _tokenExpiry.isAfter(soon)) return;
    final reply = await _postForm(
      Uri.parse('https://login.vk.ru/?act=web_token'),
      {'version': '1', 'app_id': webClientId},
    );
    if (reply['type'] != 'okay') {
      throw VkException('web_token refused: type=${reply['type']}');
    }
    final data = reply['data'] as Map<String, dynamic>;
    _token = data['access_token'] as String;
    _userId = data['user_id'] as int;
    _tokenExpiry = DateTime.fromMillisecondsSinceEpoch(
      (data['expires'] as int) * 1000,
    );
  }

  /// Calls one web API method. Matches [VkApiCall].
  Future<Object?> call(String method, Map<String, String> params) async {
    await ensureToken();
    final reply = await _postForm(
      Uri.parse(
        'https://web.api.vk.ru/method/$method'
        '?v=$apiVersion&client_id=$webClientId',
      ),
      {...params, 'access_token': _token!},
    );
    final error = reply['error'];
    if (error is Map<String, dynamic>) {
      final code = error['error_code'];
      throw VkException(
        '$method error $code: ${error['error_msg']}',
        // 6: too many requests per second, 10: VK internal server error.
        transient: code == 6 || code == 10,
        code: code is int ? code : null,
      );
    }
    return reply['response'];
  }

  /// How many links are asked for before a playlist link is accepted.
  static const _linkTries = 4;

  /// How many times a song is asked for while VK gives neither a link nor
  /// a reason, and the wait before the last try.
  static const _missingTries = 3;
  static const _missingWait = Duration(milliseconds: 250);

  /// What VK offers for one song right now, with a fresh link.
  ///
  /// Now and then (3 of 492 links, on songs that gave the MP3 before and
  /// after) VK gives a link to an HLS playlist instead: an encrypted form of
  /// the song that the proxy can neither pass to mpv nor save as one file. A
  /// new link brought the MP3 15 times of 15, so a playlist link is asked
  /// for again. If VK insists, the link is handed over and the proxy reports
  /// it as not audio.
  ///
  /// VK also leaves the link out with no restriction code for a few songs
  /// of each pass (session 97, 2026-12-08: 5-10 of 126, a different few
  /// each time); asked again, 22 of 23 got one at the next request and all
  /// 23 within two, so such a song
  /// is asked for again at once, then once more after [_missingWait],
  /// before the player says VK does not offer it.
  Future<VkStream> resolveStream(String sourceKey, String? accessKey) async {
    final id = accessKey == null ? sourceKey : '${sourceKey}_$accessKey';
    var playlistLinks = 0;
    var missing = 0;
    while (true) {
      final reply = await call('audio.getById', {'audios': id}) as List;
      if (reply.isEmpty) return VkStream(playlistLinks: playlistLinks);
      final audio = reply.first as Map<String, dynamic>;
      final url = audio['url'] as String?;
      final link = (url == null || url.isEmpty) ? null : Uri.parse(url);
      final isPlaylist = link != null && _isPlaylistLink(link);
      if (isPlaylist) playlistLinks++;
      if (isPlaylist && playlistLinks < _linkTries) continue;
      if (link == null && audio['content_restricted'] == null) {
        missing++;
        if (missing < _missingTries) {
          if (missing == _missingTries - 1) {
            await Future<void>.delayed(_missingWait);
          }
          continue;
        }
      }
      return VkStream(
        link: link,
        restricted: audio['content_restricted'] == 1,
        untilRelease: audio['content_restricted'] == 5,
        playlistLinks: playlistLinks,
        restrictedCode: link == null && audio['content_restricted'] is int
            ? audio['content_restricted'] as int
            : null,
      );
    }
  }

  /// A link to VK's official release of the song [sourceKey], or null when VK
  /// names none. Only for the check of saved songs (stored_check.dart), to
  /// recognize files the old switch saved from the release: never played or
  /// saved, since the release can be another recording.
  Future<Uri?> releaseLinkForCheck(String sourceKey, String? accessKey) async {
    final id = accessKey == null ? sourceKey : '${sourceKey}_$accessKey';
    final reply = await call('audio.getById', {'audios': id}) as List;
    if (reply.isEmpty) return null;
    final audio = reply.first as Map<String, dynamic>;
    final releaseKey = audio['release_audio_id'] as String?;
    if (releaseKey == null || releaseKey.isEmpty) return null;
    return (await resolveStream(releaseKey, null)).link;
  }

  /// Whether [link] leads to an HLS playlist; its path says so, with no need
  /// to ask the audio server.
  static bool _isPlaylistLink(Uri link) =>
      link.path.toLowerCase().endsWith('.m3u8');

  /// POSTs a form with the session cookies and decodes the JSON reply.
  /// Tells [vkNetworkReport] whether VK answered.
  Future<Map<String, dynamic>> _postForm(
    Uri uri,
    Map<String, String> form,
  ) async {
    final cookieHeader = _cookies
        .where((cookie) => cookie.appliesTo(uri.host))
        .map((cookie) => '${cookie.name}=${cookie.value}')
        .join('; ');
    try {
      final reply = await postVkForm(
        _http,
        uri,
        form: form,
        cookieHeader: cookieHeader,
        silence: silenceTimeout,
        total: requestTimeout,
      );
      vkNetworkReport?.call(null);
      return reply;
    } catch (error) {
      vkNetworkReport?.call(error);
      rethrow;
    }
  }

  void close() => _http.close(force: true);
}

/// POSTs [form] to [uri] the way vk.ru does and decodes the JSON reply.
///
/// Fails with a transient [VkException] when VK sends nothing for [silence]
/// or the whole reply takes longer than [total], and when VK answers with a
/// server error page (5xx) instead of JSON. A stalled request is aborted, so
/// its connection does not linger.
Future<Map<String, dynamic>> postVkForm(
  HttpClient http,
  Uri uri, {
  required Map<String, String> form,
  required String cookieHeader,
  required Duration silence,
  required Duration total,
}) async {
  HttpClientRequest? request;
  Future<Map<String, dynamic>> send() async {
    request = await http.postUrl(uri);
    request!.headers
      ..set(HttpHeaders.contentTypeHeader, 'application/x-www-form-urlencoded')
      ..set('Origin', 'https://vk.ru')
      ..set(HttpHeaders.refererHeader, 'https://vk.ru/')
      ..set(HttpHeaders.cookieHeader, cookieHeader);
    request!.write(Uri(queryParameters: form).query);
    final response = await request!.close().timeout(silence);
    if (response.statusCode >= 500) {
      throw VkException(
        'VK server error ${response.statusCode}',
        transient: true,
      );
    }
    final bytes = <int>[];
    await for (final chunk in response.timeout(silence)) {
      bytes.addAll(chunk);
    }
    return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  }

  try {
    return await send().timeout(total);
  } on TimeoutException {
    request?.abort();
    throw VkException(
      'VK did not answer in time (no reply within ${total.inSeconds} s '
      'or silent for ${silence.inSeconds} s)',
      transient: true,
    );
  } on VkException {
    request?.abort();
    rethrow;
  }
}

/// Whether [error] is a network failure or VK overload that may pass when
/// the same request is sent again.
bool isTransientVkError(Object error) => switch (error) {
  VkException(:final transient) => transient,
  SocketException() ||
  HandshakeException() ||
  HttpException() ||
  TimeoutException() => true,
  _ => false,
};

/// Runs [action] again after a transient failure ([isTransientVkError]), up
/// to [attempts] times in all, waiting [firstDelay] and then twice as long
/// before each new try. Other failures and the last one are rethrown.
Future<T> retryTransient<T>(
  Future<T> Function() action, {
  int attempts = 4,
  Duration firstDelay = const Duration(seconds: 1),
}) async {
  var delay = firstDelay;
  for (var attempt = 1; ; attempt++) {
    try {
      return await action();
    } catch (error) {
      if (attempt >= attempts || !isTransientVkError(error)) rethrow;
      await Future<void>.delayed(delay);
      delay *= 2;
    }
  }
}

/// Runs [action] for a reply a person waits for: when it has not answered
/// after [after], a second copy is sent while the first keeps waiting, and
/// so on up to [attempts] copies; the first answer wins. A transient
/// failure ([isTransientVkError]) sends the next copy after [pause]; any
/// other failure ends it at once. With no answer within [deadline] it fails
/// with a transient [VkException]. Only for requests that read: sending one
/// twice is safe.
///
/// Real VK 2026-11-06: audio.search answered in 0.2-4 s, but about 1
/// request in 40 sent nothing at all until the client's 15 s limit, while
/// the same request sent again answered in about a second.
Future<T> hedgedVkRequest<T>(
  Future<T> Function() action, {
  int attempts = 3,
  Duration after = const Duration(seconds: 4),
  Duration pause = const Duration(seconds: 1),
  Duration deadline = const Duration(seconds: 15),
  void Function(int tries)? onDone,
}) {
  final done = Completer<T>();
  var started = 0;
  var failed = 0;
  Timer? next;
  late final Timer giveUp;

  void finish() {
    next?.cancel();
    giveUp.cancel();
    onDone?.call(started);
  }

  void start() {
    if (done.isCompleted || started >= attempts) return;
    started++;
    next = Timer(after, start);
    action().then(
      (answer) {
        if (done.isCompleted) return;
        finish();
        done.complete(answer);
      },
      onError: (Object error, StackTrace stack) {
        if (done.isCompleted) return;
        failed++;
        final last = failed >= started && started >= attempts;
        if (!isTransientVkError(error) || last) {
          finish();
          done.completeError(error, stack);
        } else if (started < attempts) {
          // Sooner than the hedge timer: this copy has failed for sure.
          next?.cancel();
          next = Timer(pause, start);
        }
      },
    );
  }

  giveUp = Timer(deadline, () {
    if (done.isCompleted) return;
    finish();
    done.completeError(
      VkException(
        'VK did not answer in ${deadline.inSeconds} s '
        '($started requests sent)',
        transient: true,
      ),
    );
  });
  start();
  return done.future;
}

/// [call] with every request sent again after a transient failure (see
/// [retryTransient]). Only for calls that read: sending one twice is safe.
VkApiCall retryingVkCall(VkApiCall call) =>
    (method, params) => retryTransient(() => call(method, params));
