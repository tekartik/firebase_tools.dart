import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';
import 'package:test/test.dart';

const _adminSdk = 'firebase-adminsdk-fbsvc@my-project.iam.gserviceaccount.com';
const _oldAdminSdk =
    'firebase-adminsdk-abcde@my-project.iam.gserviceaccount.com';
const _other = 'my-account@my-project.iam.gserviceaccount.com';

Map<String, Object?> _account(String email, {String? displayName}) => {
  'name': 'projects/my-project/serviceAccounts/$email',
  'projectId': 'my-project',
  'uniqueId': '123456789012345678901',
  'email': email,
  'displayName': ?displayName,
  'etag': 'MDEwMjE5MjA=',
  'oauth2ClientId': '123456789012345678901',
};

Map<String, Object?> _key(String email, String id, String validAfterTime) => {
  'name': 'projects/my-project/serviceAccounts/$email/keys/$id',
  'validAfterTime': validAfterTime,
  'validBeforeTime': '9999-12-31T23:59:59Z',
  'keyAlgorithm': 'KEY_ALG_RSA_2048',
  'keyOrigin': 'GOOGLE_PROVIDED',
  'keyType': 'USER_MANAGED',
};

/// The json of the credentials of a key (fake values).
Map<String, Object?> _credentials(String email) => {
  'type': 'service_account',
  'project_id': 'my-project',
  'private_key_id': 'key3',
  'private_key':
      '-----BEGIN PRIVATE KEY-----\nfake\n-----END PRIVATE KEY-----\n',
  'client_email': email,
  'client_id': '123456789012345678901',
  'auth_uri': 'https://accounts.google.com/o/oauth2/auth',
  'token_uri': 'https://oauth2.googleapis.com/token',
  'universe_domain': 'googleapis.com',
};

void main() {
  late List<http.Request> requests;

  FirebaseManagerClient client({
    List<List<Map<String, Object?>>> accountPages = const [[]],
    List<Map<String, Object?>> keys = const [],
  }) {
    requests = [];
    return FirebaseManagerClient(
      tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
      client: MockClient((request) async {
        requests.add(request);
        var segments = request.url.pathSegments;
        // /v1/projects/my-project/serviceAccounts[/<email>/keys[/<id>]]
        if (segments.length == 4) {
          var token = request.url.queryParameters['pageToken'];
          var index = token == null ? 0 : int.parse(token);
          return http.Response(
            jsonEncode({
              if (accountPages[index].isNotEmpty)
                'accounts': accountPages[index],
              if (index + 1 < accountPages.length)
                'nextPageToken': '${index + 1}',
            }),
            200,
          );
        }
        var email = segments[4];
        if (request.method == 'POST') {
          return http.Response(
            jsonEncode({
              'name': 'projects/my-project/serviceAccounts/$email/keys/key3',
              'privateKeyType': 'TYPE_GOOGLE_CREDENTIALS_FILE',
              'privateKeyData': base64.encode(
                utf8.encode(jsonEncode(_credentials(email))),
              ),
              'validAfterTime': '2026-12-08T10:00:00Z',
              'validBeforeTime': '9999-12-31T23:59:59Z',
              'keyAlgorithm': 'KEY_ALG_RSA_2048',
              'keyOrigin': 'GOOGLE_PROVIDED',
              'keyType': 'USER_MANAGED',
            }),
            200,
          );
        }
        if (request.method == 'DELETE') {
          return http.Response('{}', 200);
        }
        return http.Response(
          jsonEncode({if (keys.isNotEmpty) 'keys': keys}),
          200,
        );
      }),
    );
  }

  group('iam', () {
    test('service accounts, every page, sorted', () async {
      var c = client(
        accountPages: [
          [_account(_other, displayName: 'Mine')],
          [_account(_adminSdk, displayName: 'firebase-adminsdk')],
        ],
      );
      var accounts = await c.listServiceAccounts('my-project');
      expect(requests.first.url.toString(), startsWith('$googleIamUrl/'));
      expect(requests, hasLength(2));
      expect(accounts.map((a) => a.email), [_adminSdk, _other]);
      expect(accounts.map((a) => a.isFirebaseAdminSdk), [true, false]);
      expect(accounts.last.toString(), '$_other (Mine)');
      var json = accounts.first.toJson();
      expect(GoogleServiceAccountInfo.fromJson(json).toJson(), json);
    });

    test('firebase admin sdk account, the fbsvc one first', () async {
      var c = client(
        accountPages: [
          [_account(_oldAdminSdk), _account(_adminSdk), _account(_other)],
        ],
      );
      expect(
        (await c.getFirebaseAdminSdkServiceAccount('my-project'))!.email,
        _adminSdk,
      );
      c = client(
        accountPages: [
          [_account(_other), _account(_oldAdminSdk)],
        ],
      );
      expect(
        (await c.getFirebaseAdminSdkServiceAccount('my-project'))!.email,
        _oldAdminSdk,
      );
      c = client(
        accountPages: [
          [_account(_other)],
        ],
      );
      expect(await c.getFirebaseAdminSdkServiceAccount('my-project'), isNull);
    });

    test('keys, user managed, oldest first', () async {
      var c = client(
        keys: [
          _key(_adminSdk, 'key2', '2026-02-01T00:00:00Z'),
          _key(_adminSdk, 'key1', '2025-01-01T00:00:00Z'),
        ],
      );
      var keys = await c.listServiceAccountKeys('my-project', _adminSdk);
      expect(
        requests.single.url.toString(),
        '$googleIamUrl/projects/my-project/serviceAccounts/'
        'firebase-adminsdk-fbsvc%40my-project.iam.gserviceaccount.com/keys'
        '?keyTypes=USER_MANAGED',
      );
      expect(keys.map((k) => k.id), ['key1', 'key2']);
      expect(keys.first.email, _adminSdk);
      expect(keys.first.isUserManaged, isTrue);
      expect(
        keys.first.toString(),
        'key1 USER_MANAGED since 2025-01-01T00:00:00.000Z',
      );
      var json = keys.first.toJson();
      var read = GoogleServiceAccountKeyInfo.fromJson(json);
      expect(read.toJson(), json);
      expect(read.id, 'key1');
      expect(read.email, _adminSdk);
      expect(
        (await c.listServiceAccountKeys(
          'my-project',
          _adminSdk,
          userManagedOnly: false,
        )),
        hasLength(2),
      );
      expect(requests.last.url.query, isEmpty);
    });

    test('no keys', () async {
      var c = client();
      expect(await c.listServiceAccountKeys('my-project', _adminSdk), isEmpty);
    });

    test('create a key, the json of its credentials', () async {
      var c = client();
      var credentials = await c.createServiceAccountKey(
        'my-project',
        _adminSdk,
      );
      var request = requests.single;
      expect(request.method, 'POST');
      expect(request.url.path, endsWith('/keys'));
      expect(jsonDecode(request.body), {
        'privateKeyType': 'TYPE_GOOGLE_CREDENTIALS_FILE',
        'keyAlgorithm': 'KEY_ALG_RSA_2048',
      });
      expect(credentials, _credentials(_adminSdk));
    });

    test('delete a key', () async {
      var c = client();
      await c.deleteServiceAccountKey('my-project', _adminSdk, 'key1');
      var request = requests.single;
      expect(request.method, 'DELETE');
      expect(request.url.path, endsWith('/keys/key1'));
    });

    test('console urls', () {
      var account = GoogleServiceAccountInfo.fromJson(_account(_adminSdk));
      expect(
        account.keysConsoleUrl,
        'https://console.cloud.google.com/iam-admin/serviceaccounts/details/'
        '123456789012345678901/keys?project=my-project',
      );
      expect(
        GoogleServiceAccountInfo(
          email: _adminSdk,
          projectId: 'my-project',
        ).keysConsoleUrl,
        googleServiceAccountsConsoleUrl('my-project'),
      );
      expect(
        googleServiceAccountsConsoleUrl('my-project'),
        'https://console.cloud.google.com/iam-admin/serviceaccounts'
        '?project=my-project',
      );
    });
  });
}
