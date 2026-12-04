import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// The name of the library copy in the backup repository.
const backupFileName = 'library.db';

/// The private repository the user makes for backups (plan 13 D1).
const backupRepoName = 'ownsemble-backup';

/// Where the user makes the token (fine-grained, this one repository,
/// Contents: Read and write).
const backupTokenPage =
    'https://github.com/settings/personal-access-tokens/new';

/// A backup that could not be made; [reason] is a sentence fit for Settings
/// and never holds the token.
class BackupException implements Exception {
  BackupException(this.reason, {this.tokenRefused = false});

  final String reason;

  /// GitHub refused the token itself: expired, deleted or mistyped.
  final bool tokenRefused;

  @override
  String toString() => 'BackupException: $reason';
}

/// Where the library copies go.
abstract interface class BackupRemote {
  /// The repository as people read it, "owner/ownsemble-backup".
  String get place;

  /// When the token stops working, when GitHub says.
  DateTime? get tokenExpires;

  /// The git blob sha of the library copy stored now; null when none.
  Future<String?> storedSha();

  /// Stores [bytes] as the library copy in one commit with [message];
  /// [replacing] is the sha of the copy stored now, null when none.
  Future<void> store(
    Uint8List bytes, {
    required String message,
    String? replacing,
  });
}

/// The sha git gives a file with [bytes] (`git hash-object`), so a copy can
/// be compared with the stored one without downloading it.
String gitBlobSha(List<int> bytes) {
  final out = _Digest();
  sha1.startChunkedConversion(out)
    ..add(utf8.encode('blob ${bytes.length}\u0000'))
    ..add(bytes)
    ..close();
  return out.value.toString();
}

class _Digest implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// The date in GitHub's `github-authentication-token-expiration` header,
/// "2027-12-04 10:20:30 UTC" or with an offset such as "+0500"; null when it
/// does not read as one.
DateTime? parseTokenExpiration(String text) {
  final match = RegExp(
    r'^(\d{4})-(\d\d)-(\d\d)[ T](\d\d):(\d\d):(\d\d)\s*(UTC|Z|[+-]\d\d:?\d\d)?$',
  ).firstMatch(text.trim());
  if (match == null) return null;
  int at(int i) => int.parse(match.group(i)!);
  var time = DateTime.utc(at(1), at(2), at(3), at(4), at(5), at(6));
  final zone = match.group(7);
  if (zone != null && zone != 'UTC' && zone != 'Z') {
    final digits = zone.replaceAll(':', '');
    final minutes =
        int.parse(digits.substring(1, 3)) * 60 +
        int.parse(digits.substring(3, 5));
    final offset = Duration(minutes: minutes);
    time = digits.startsWith('+') ? time.subtract(offset) : time.add(offset);
  }
  return time;
}

/// The user's private repository on GitHub, reached with their token
/// through GitHub's REST API.
class GitHubRemote implements BackupRemote {
  GitHubRemote._(
    this._http,
    this._token,
    this._api,
    this.owner,
    this.repo,
    this.branch,
    this.tokenExpires,
  );

  /// Checks [token]: whose it is, that it reaches [repo] and that [repo] is
  /// private. [branch] is for checks only; the repository's main branch
  /// otherwise. [api] is GitHub's API unless a test gives its own.
  static Future<GitHubRemote> connect(
    String token, {
    String repo = backupRepoName,
    String? branch,
    Uri? api,
    HttpClient? http,
  }) async {
    final client =
        http ?? (HttpClient()..connectionTimeout = const Duration(seconds: 15));
    final base = api ?? Uri.parse('https://api.github.com');
    final probe = GitHubRemote._(client, token, base, '', repo, branch, null);
    final user = await probe._send('GET', '/user');
    if (user.status != 200) throw probe._failure(user, 'checking the token');
    final login = (user.json as Map?)?['login'];
    if (login is! String || login.isEmpty) {
      throw BackupException('GitHub did not say whose the token is.');
    }
    final found = await probe._send('GET', '/repos/$login/$repo');
    if (found.status == 404 || found.status == 403) {
      throw BackupException(
        'No private repository $login/$repo that this token can reach. Make '
        'it on github.com and give the token access to it.',
      );
    }
    if (found.status != 200) throw probe._failure(found, 'finding $repo');
    if ((found.json as Map?)?['private'] != true) {
      throw BackupException(
        'The repository $login/$repo is public. Backups go only to a private '
        'repository: make it private on github.com.',
      );
    }
    return GitHubRemote._(
      client,
      token,
      base,
      login,
      repo,
      branch,
      user.expires ?? found.expires,
    );
  }

  final HttpClient _http;
  final String _token;
  final Uri _api;
  final String owner;
  final String repo;
  final String? branch;

  @override
  final DateTime? tokenExpires;

  @override
  String get place => '$owner/$repo';

  String get _contents => '/repos/$owner/$repo/contents/';

  @override
  Future<String?> storedSha() async {
    // The folder listing gives each file's sha whatever its size; asking for
    // the file itself fails past 1 MB.
    final list = await _send('GET', _contents, query: {'ref': ?branch});
    if (list.status == 404) {
      // A check's branch that is missing reads like an empty repository
      // (review 4).
      if (branch case final name?) {
        throw BackupException('No branch $name in $place.');
      }
      return null; // an empty repository
    }
    if (list.status != 200) throw _failure(list, 'reading the backup');
    for (final entry in (list.json as List? ?? const [])) {
      if (entry is Map && entry['name'] == backupFileName) {
        return entry['sha'] as String?;
      }
    }
    return null;
  }

  @override
  Future<void> store(
    Uint8List bytes, {
    required String message,
    String? replacing,
  }) async {
    final put = await _send(
      'PUT',
      '$_contents$backupFileName',
      body: {
        'message': message,
        'content': base64Encode(bytes),
        'sha': ?replacing,
        'branch': ?branch,
      },
    );
    if (put.status == 200 || put.status == 201) return;
    if (put.status == 403 || put.status == 404) {
      throw BackupException(
        'The token cannot write to $place: give it the permission Contents: '
        'Read and write.',
      );
    }
    if (put.status == 409) {
      throw BackupException(
        'The backup on GitHub changed meanwhile; the next try replaces it.',
      );
    }
    throw _failure(put, 'storing the backup');
  }

  BackupException _failure(_Reply reply, String doing) {
    if (reply.status == 401) {
      return BackupException(
        'GitHub did not accept the token: it may have expired or been '
        'deleted. Paste a new one.',
        tokenRefused: true,
      );
    }
    return BackupException('GitHub answered ${reply.status} while $doing.');
  }

  Future<_Reply> _send(
    String method,
    String path, {
    Map<String, String> query = const {},
    Map<String, Object?>? body,
  }) async {
    final uri = _api.replace(
      path: path,
      queryParameters: query.isEmpty ? null : query,
    );
    try {
      final request = await _http.openUrl(method, uri);
      request.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $_token')
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
        ..set('X-GitHub-Api-Version', '2022-11-28')
        ..set(HttpHeaders.userAgentHeader, 'Ownsemble');
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(
        const Duration(minutes: 3),
      );
      final text = await utf8
          .decodeStream(response)
          .timeout(const Duration(minutes: 1));
      Object? json;
      try {
        json = text.isEmpty ? null : jsonDecode(text);
      } on FormatException {
        json = null;
      }
      final expires = response.headers.value(
        'github-authentication-token-expiration',
      );
      return _Reply(
        response.statusCode,
        json,
        expires == null ? null : parseTokenExpiration(expires),
      );
    } on SocketException {
      throw BackupException('No connection to GitHub; tries again later.');
    } on TimeoutException {
      throw BackupException(
        'GitHub did not answer in time; tries again later.',
      );
    } on HttpException {
      throw BackupException(
        'The connection to GitHub broke; tries again later.',
      );
    } on FormatException {
      // A header value GitHub cannot take: never show the value, it may be
      // the token (review 9).
      throw BackupException(
        'The token has characters GitHub does not take: paste it again.',
      );
    } on HandshakeException {
      throw BackupException('A secure connection to GitHub failed.');
    }
  }
}

class _Reply {
  _Reply(this.status, this.json, this.expires);

  final int status;
  final Object? json;
  final DateTime? expires;
}
