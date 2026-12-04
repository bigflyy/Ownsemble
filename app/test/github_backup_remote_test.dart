import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/backup/backup_remote.dart';

/// Plan 13 D2: how the app talks to GitHub, against a fake GitHub on this
/// computer: who the token belongs to, that the repository is private, the
/// stored copy's sha, one commit per backup, and errors in words.

const _token = 'github_pat_TESTSECRET';

class _FakeGitHub {
  late HttpServer server;
  final requests = <String>[];
  final bodies = <Map<String, Object?>>[];
  var repoPrivate = true;
  var repoFound = true;
  var tokenGood = true;
  var canWrite = true;
  String? storedSha;
  var emptyRepo = false;
  String? expiration = '2027-12-04 10:20:30 UTC';

  Uri get api => Uri.parse('http://127.0.0.1:${server.port}');

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_answer);
  }

  Future<void> _answer(HttpRequest request) async {
    final path = request.uri.path;
    requests.add('${request.method} ${request.uri}');
    final body = await utf8.decodeStream(request);
    if (body.isNotEmpty) {
      bodies.add(jsonDecode(body) as Map<String, Object?>);
    }
    final response = request.response;
    expect(request.headers.value('authorization'), 'Bearer $_token');
    expect(request.headers.value('user-agent'), isNotNull);
    final exp = expiration;
    if (exp != null) {
      response.headers.set('github-authentication-token-expiration', exp);
    }
    void send(int status, Object json) {
      response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(json));
    }

    if (!tokenGood) {
      send(401, {'message': 'Bad credentials'});
    } else if (path == '/user') {
      send(200, {'login': 'tester'});
    } else if (path == '/repos/tester/ownsemble-backup') {
      repoFound
          ? send(200, {'private': repoPrivate, 'default_branch': 'main'})
          : send(404, {'message': 'Not Found'});
    } else if (path == '/repos/tester/ownsemble-backup/contents/' &&
        request.method == 'GET') {
      if (emptyRepo) {
        send(404, {'message': 'This repository is empty.'});
      } else {
        send(200, [
          {'name': 'README.md', 'type': 'file', 'sha': 'aaa'},
          if (storedSha != null)
            {'name': 'library.db', 'type': 'file', 'sha': storedSha},
        ]);
      }
    } else if (path == '/repos/tester/ownsemble-backup/contents/library.db' &&
        request.method == 'PUT') {
      if (!canWrite) {
        send(403, {
          'message': 'Resource not accessible by personal access token',
        });
      } else {
        final sent = bodies.last;
        storedSha = gitBlobSha(base64Decode(sent['content']! as String));
        send(storedSha == null ? 201 : 200, {
          'content': {'sha': storedSha},
        });
      }
    } else {
      send(404, {'message': 'Not Found'});
    }
    await response.close();
  }
}

void main() {
  late _FakeGitHub github;

  setUp(() async {
    github = _FakeGitHub();
    await github.start();
  });

  tearDown(() => github.server.close(force: true));

  Future<BackupRemote> connect({String? branch}) =>
      GitHubRemote.connect(_token, api: github.api, branch: branch);

  test(
    'connects: the token\'s owner, a private repository, the expiry',
    () async {
      final remote = await connect();
      expect(remote.place, 'tester/ownsemble-backup');
      expect(remote.tokenExpires, DateTime.utc(2027, 12, 4, 10, 20, 30));
      expect(github.requests, [
        'GET /user',
        'GET /repos/tester/ownsemble-backup',
      ]);
    },
  );

  test('a public repository is refused', () async {
    github.repoPrivate = false;
    await expectLater(
      connect(),
      throwsA(
        isA<BackupException>().having(
          (e) => e.reason,
          'reason',
          contains('public'),
        ),
      ),
    );
  });

  test('no such repository: says which one to make', () async {
    github.repoFound = false;
    await expectLater(
      connect(),
      throwsA(
        isA<BackupException>().having(
          (e) => e.reason,
          'reason',
          contains('ownsemble-backup'),
        ),
      ),
    );
  });

  test('a refused token is marked as such', () async {
    github.tokenGood = false;
    await expectLater(
      connect(),
      throwsA(
        isA<BackupException>()
            .having((e) => e.tokenRefused, 'tokenRefused', isTrue)
            .having((e) => e.reason, 'reason', isNot(contains(_token))),
      ),
    );
  });

  test('no connection: an error in words', () async {
    final api = github.api;
    await github.server.close(force: true);
    await expectLater(
      GitHubRemote.connect(_token, api: api),
      throwsA(isA<BackupException>()),
    );
  });

  test('stores a copy, then replaces it, one commit each', () async {
    final remote = await connect();
    expect(await remote.storedSha(), isNull);
    final first = Uint8List.fromList(utf8.encode('first copy'));
    await remote.store(first, message: 'Back up the library');
    expect(github.bodies.last['message'], 'Back up the library');
    expect(github.bodies.last.containsKey('sha'), isFalse);
    expect(github.bodies.last.containsKey('branch'), isFalse);
    expect(await remote.storedSha(), gitBlobSha(first));

    final second = Uint8List.fromList(utf8.encode('second copy'));
    await remote.store(second, message: 'again', replacing: gitBlobSha(first));
    expect(github.bodies.last['sha'], gitBlobSha(first));
    expect(base64Decode(github.bodies.last['content']! as String), second);
  });

  test('an empty repository has no stored copy', () async {
    github.emptyRepo = true;
    final remote = await connect();
    expect(await remote.storedSha(), isNull);
  });

  test('a branch, for checks, is named in every request', () async {
    final remote = await connect(branch: 'agent-check');
    await remote.storedSha();
    await remote.store(Uint8List.fromList([1, 2, 3]), message: 'm');
    expect(github.requests[2], contains('ref=agent-check'));
    expect(github.bodies.last['branch'], 'agent-check');
  });

  test('a branch that does not exist says so (review 4)', () async {
    github.emptyRepo = true; // the listing answers 404, as for no branch
    final remote = await connect(branch: 'no-such-branch');
    await expectLater(
      remote.storedSha(),
      throwsA(
        isA<BackupException>().having(
          (e) => e.reason,
          'reason',
          contains('no-such-branch'),
        ),
      ),
    );
  });

  test('a token that cannot write says what to give it', () async {
    github.canWrite = false;
    final remote = await connect();
    await expectLater(
      remote.store(Uint8List.fromList([1]), message: 'm'),
      throwsA(
        isA<BackupException>().having(
          (e) => e.reason,
          'reason',
          contains('Contents'),
        ),
      ),
    );
  });

  test('no expiry header: no expiry', () async {
    github.expiration = null;
    final remote = await connect();
    expect(remote.tokenExpires, isNull);
  });

  test('expiry dates in the forms GitHub sends', () {
    expect(
      parseTokenExpiration('2027-12-04 10:20:30 UTC'),
      DateTime.utc(2027, 12, 4, 10, 20, 30),
    );
    expect(
      parseTokenExpiration('2027-12-04 10:20:30 +0500'),
      DateTime.utc(2027, 12, 4, 5, 20, 30),
    );
    expect(parseTokenExpiration('soon'), isNull);
  });
}
