@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart';
import 'package:process_run/shell.dart';
import 'package:tekartik_firebase_tools_common/firebase_manager_io.dart';
import 'package:test/test.dart';

/// The Firebase CLI configuration holding an access token expiring at
/// [expiresAt].
String _config(String accessToken, DateTime expiresAt) => jsonEncode({
  'user': {'email': 'me@example.com'},
  'tokens': {
    'access_token': accessToken,
    'refresh_token': 'refresh',
    'expires_at': expiresAt.millisecondsSinceEpoch,
  },
});

void main() {
  var env = Platform.environment;
  // The OAuth client or a ci token of the machine would be used instead.
  var skip =
      env.containsKey('FIREBASE_CLIENT_ID') ||
          env.containsKey('FIREBASE_CLIENT_SECRET') ||
          env.containsKey('FIREBASE_TOKEN')
      ? 'FIREBASE_CLIENT_ID, FIREBASE_CLIENT_SECRET or FIREBASE_TOKEN set'
      : false;

  group('FirebaseCliAccessTokenProvider', skip: skip, () {
    late Directory dir;
    late String configPath;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('firebase_cli_token_');
      configPath = join(dir.path, 'firebase-tools.json');
    });
    tearDown(() async {
      await dir.delete(recursive: true);
    });

    test('the token the CLI cached, while valid', () async {
      File(configPath).writeAsStringSync(
        _config('cached', DateTime.now().add(const Duration(minutes: 30))),
      );
      var provider = FirebaseCliAccessTokenProvider(configPath: configPath);
      expect(await provider.getAccessToken(), 'cached');
      expect(
        await provider.getAccountDescription(),
        'firebase cli me@example.com',
      );
    });

    test('expired, without the OAuth client', () async {
      File(configPath).writeAsStringSync(
        _config('expired', DateTime.now().subtract(const Duration(hours: 1))),
      );
      var provider = FirebaseCliAccessTokenProvider(configPath: configPath);
      await expectLater(provider.getAccessToken(), throwsStateError);
    });

    group(
      'refreshWithCli',
      skip: Platform.isWindows ? 'posix stub' : false,
      () {
        late Map<String, String>? previousEnvironment;
        late String argsPath;
        setUp(() async {
          // A firebase stub writing a fresh token in the configuration.
          var binDir = join(dir.path, 'bin');
          await Directory(binDir).create();
          argsPath = join(dir.path, 'args.txt');
          var expiresAt = DateTime.now()
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch;
          var stub = File(join(binDir, 'firebase'));
          stub.writeAsStringSync('''
#!/bin/sh
echo "\$@" > '$argsPath'
cat > '$configPath' <<'JSON'
{"tokens": {"access_token": "fresh", "refresh_token": "refresh", "expires_at": $expiresAt}}
JSON
''');
          await Shell(
            verbose: false,
          ).run('chmod +x ${shellArgument(stub.path)}');
          previousEnvironment = shellEnvironment;
          shellEnvironment = ShellEnvironment()..paths.prepend(binDir);
          expect(whichSync('firebase'), stub.path);
        });
        tearDown(() {
          shellEnvironment = previousEnvironment;
        });

        test('the CLI refreshes an expired token', () async {
          File(configPath).writeAsStringSync(
            _config(
              'expired',
              DateTime.now().subtract(const Duration(hours: 1)),
            ),
          );
          var provider = FirebaseCliAccessTokenProvider(
            configPath: configPath,
            refreshWithCli: true,
          );
          expect(await provider.getAccessToken(), 'fresh');
          expect(
            File(argsPath).readAsStringSync().trim(),
            'projects:list --json',
          );
          // Kept: the CLI is not run again.
          File(argsPath).deleteSync();
          expect(await provider.getAccessToken(), 'fresh');
          expect(File(argsPath).existsSync(), isFalse);
        });

        test('not run while the cached token is valid', () async {
          File(configPath).writeAsStringSync(
            _config('cached', DateTime.now().add(const Duration(minutes: 30))),
          );
          var provider = googleAccessTokenProviderFromName(
            'firebase',
            firebaseCliRefresh: true,
          );
          expect(
            provider,
            isA<FirebaseCliAccessTokenProvider>().having(
              (provider) => provider.refreshWithCli,
              'refreshWithCli',
              isTrue,
            ),
          );
          provider = FirebaseCliAccessTokenProvider(
            configPath: configPath,
            refreshWithCli: true,
          );
          expect(await provider.getAccessToken(), 'cached');
          expect(File(argsPath).existsSync(), isFalse);
        });
      },
    );
  });
}
