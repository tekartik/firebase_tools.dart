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
echo "\$@" >> '$argsPath'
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
          // Concurrent calls, a single run (in a background isolate, which
          // found the stub through the environment of this one).
          expect(
            await Future.wait([
              provider.getAccessToken(),
              provider.getAccessToken(),
            ]),
            ['fresh', 'fresh'],
          );
          expect(File(argsPath).readAsLinesSync(), ['projects:list --json']);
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

  group(
    'GcloudAccessTokenProvider',
    skip: Platform.isWindows ? 'posix stub' : false,
    () {
      late Directory dir;
      late Map<String, String>? previousEnvironment;
      late String argsPath;
      late File stub;

      /// A gcloud stub answering [token] and its account, or failing.
      Future<void> writeStub({String token = 'gcloud-token', int exit = 0}) =>
          stub.writeAsString("""
#!/bin/sh
echo "\$@" >> '$argsPath'
if [ "$exit" != 0 ]; then echo 'Reauthentication failed' >&2; exit $exit; fi
case "\$@" in
  'config get-value account') echo 'me@example.com' ;;
  *) echo '$token' ;;
esac
""");

      setUp(() async {
        dir = await Directory.systemTemp.createTemp('gcloud_token_');
        var binDir = join(dir.path, 'bin');
        await Directory(binDir).create();
        argsPath = join(dir.path, 'args.txt');
        stub = File(join(binDir, 'gcloud'));
        await writeStub();
        await Shell(verbose: false).run('chmod +x ${shellArgument(stub.path)}');
        previousEnvironment = shellEnvironment;
        shellEnvironment = ShellEnvironment()..paths.prepend(binDir);
        expect(whichSync('gcloud'), stub.path);
      });
      tearDown(() async {
        shellEnvironment = previousEnvironment;
        await dir.delete(recursive: true);
      });

      test('one run for concurrent calls, then kept', () async {
        var provider = GcloudAccessTokenProvider();
        expect(
          await Future.wait([
            provider.getAccessToken(),
            provider.getAccessToken(),
          ]),
          ['gcloud-token', 'gcloud-token'],
        );
        expect(await provider.getAccessToken(), 'gcloud-token');
        expect(File(argsPath).readAsLinesSync(), ['auth print-access-token']);
        expect(await provider.getAccountDescription(), 'gcloud me@example.com');
      });

      test('the application default credentials', () async {
        var provider = GcloudAccessTokenProvider(applicationDefault: true);
        expect(await provider.getAccessToken(), 'gcloud-token');
        expect(File(argsPath).readAsLinesSync(), [
          'auth application-default print-access-token',
        ]);
      });

      test('a failure says to log in, the next call runs again', () async {
        await writeStub(exit: 1);
        var provider = GcloudAccessTokenProvider();
        await expectLater(
          provider.getAccessToken(),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('run `gcloud auth login`'),
                contains('Reauthentication failed'),
              ),
            ),
          ),
        );
        await writeStub();
        expect(await provider.getAccessToken(), 'gcloud-token');
      });
    },
  );
}
