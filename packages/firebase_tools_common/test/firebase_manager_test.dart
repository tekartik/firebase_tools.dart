import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';
import 'package:test/test.dart';

/// Fake hosting with site configs per `<projectId>/<siteId>`.
class _FakeHosting {
  final configs = <String, Map<String, Object?>>{};
  final patches = <String>[];

  late final client = FirebaseManagerClient(
    tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
    client: MockClient(_handle),
  );

  Future<http.Response> _handle(http.Request request) async {
    expect(request.headers['Authorization'], 'Bearer token');
    var path = request.url.path;
    http.Response json(Object body) => http.Response(jsonEncode(body), 200);
    if (request.url.host == 'monitoring.googleapis.com') {
      var filter = request.url.queryParameters['filter']!;
      if (filter.contains('storage/total_bytes')) {
        Map<String, Object?> point(String time, int value) => {
          'interval': {'endTime': time},
          'value': {'int64Value': '$value'},
        };
        return json({
          'timeSeries': [
            {
              'resource': {
                'labels': {'site_name': 'p1', 'domain_name': 'p1'},
              },
              'points': [
                point('2026-10-10T10:00:00Z', 3000),
                point('2026-10-10T02:00:00Z', 2000),
              ],
            },
            {
              'resource': {
                'labels': {'site_name': 'p1-b'},
              },
              'points': [point('2026-10-10T10:00:00Z', 1000)],
            },
          ],
        });
      }
      return json({});
    }
    if (path.endsWith('/versions')) {
      Map<String, Object?> version(String id, String status, int bytes) => {
        'name': 'projects/p1/sites/p1/versions/$id',
        'status': status,
        'createTime': '2026-10-0${id.substring(1)}T10:00:00Z',
        'finalizeTime': '2026-10-0${id.substring(1)}T10:00:05Z',
        'createUser': {'email': 'alex@example.com'},
        'fileCount': '3',
        'versionBytes': '$bytes',
      };
      if (request.url.queryParameters['pageToken'] == null) {
        return json({
          'versions': [version('v1', 'FINALIZED', 100)],
          'nextPageToken': 'next',
        });
      }
      return json({
        'versions': [
          version('v3', 'FINALIZED', 300),
          version('v2', 'DELETED', 200),
        ],
      });
    }
    if (path == '/v1beta1/projects') {
      // 2 pages
      if (request.url.queryParameters['pageToken'] == null) {
        return json({
          'results': [
            {
              'projectId': 'p2',
              'resources': {'hostingSite': 'p2'},
            },
          ],
          'nextPageToken': 'next',
        });
      }
      return json({
        'results': [
          {'projectId': 'p1', 'displayName': 'Project 1'},
        ],
      });
    }
    var segments = request.url.pathSegments;
    // v1beta1/projects/<projectId>/sites[/<siteId>/config]
    var projectId = segments[2];
    if (segments.length == 4) {
      if (projectId == 'error') {
        return http.Response(
          jsonEncode({
            'error': {'message': 'denied'},
          }),
          403,
        );
      }
      var sites = configs.keys
          .where((key) => key.startsWith('$projectId/'))
          .map((key) => key.split('/').last)
          .toList();
      return json({
        'sites': [
          for (var site in sites)
            {
              'name': 'projects/$projectId/sites/$site',
              'type': site == projectId ? 'DEFAULT_SITE' : 'USER_SITE',
            },
        ],
      });
    }
    var key = '$projectId/${segments[4]}';
    if (request.method == 'PATCH') {
      expect(request.url.queryParameters['updateMask'], 'maxVersions');
      var body = (jsonDecode(request.body) as Map).cast<String, Object?>();
      patches.add('$key ${body['maxVersions']}');
      configs[key] = {...configs[key]!, ...body};
    }
    return json(configs[key]!);
  }
}

void main() {
  group('firebase_manager', () {
    test('config fromJson', () {
      expect(
        FirebaseHostingSiteConfig.fromJson({'maxVersions': '2'}).maxVersions,
        2,
      );
      expect(FirebaseHostingSiteConfig.fromJson({}).maxVersions, isNull);
      expect(
        FirebaseHostingSiteConfig.fromJson({'maxVersions': '0'}).maxVersions,
        isNull,
      );
    });
    test('target', () {
      expect(firebaseHostingMaxVersionsTarget(5), 5);
      expect(firebaseHostingMaxVersionsTarget(null, maxVersions: 2), 2);
      expect(firebaseHostingMaxVersionsTarget(1, maxVersions: 2), 2);
      expect(
        firebaseHostingMaxVersionsTarget(1, maxVersions: 2, limit: true),
        1,
      );
      expect(
        firebaseHostingMaxVersionsTarget(5, maxVersions: 2, limit: true),
        2,
      );
      expect(
        firebaseHostingMaxVersionsTarget(null, maxVersions: 2, limit: true),
        2,
      );
    });
    test('listProjects', () async {
      var hosting = _FakeHosting();
      var projects = await hosting.client.listProjects();
      expect(projects.map((project) => project.toString()), [
        'p1 (Project 1)',
        'p2',
      ]);
      expect(projects[1].hostingSite, 'p2');
    });
    test('getProject json', () {
      var project = FirebaseProjectInfo.fromJson({
        'projectId': 'p1',
        'projectNumber': '123',
        'displayName': 'Project 1',
        'resources': {'hostingSite': 'p1', 'storageBucket': 'p1.appspot.com'},
        'state': 'ACTIVE',
      });
      expect(project.storageBucket, 'p1.appspot.com');
      expect(
        FirebaseProjectInfo.fromJson(project.toJson()).toJson(),
        project.toJson(),
      );
    });
    test('listHostingVersions', () async {
      var hosting = _FakeHosting();
      var versions = await hosting.client.listHostingVersions(
        FirebaseHostingSiteInfo(projectId: 'p1', siteId: 'p1'),
      );
      expect(versions.map((version) => version.versionId), ['v3', 'v2', 'v1']);
      expect(versions.first.versionBytes, 300);
      expect(versions.first.createUserEmail, 'alex@example.com');
      var summary = FirebaseHostingVersionsSummary(versions);
      expect(summary.finalizedCount, 2);
      expect(summary.finalizedBytes, 400);
      expect(summary.lastFinalizeTime, DateTime.utc(2026, 10, 3, 10, 0, 5));
    });
    test('getHostingUsage', () async {
      var hosting = _FakeHosting();
      var usage = await hosting.client.getHostingUsage('p1');
      expect(usage.keys, ['p1', 'p1-b']);
      expect(usage['p1']!.storageBytes, 3000);
      expect(usage['p1']!.storageTime, DateTime.utc(2026, 10, 10, 10));
      expect(usage['p1']!.monthlySentBytes, isNull);
      expect(usage['p1-b']!.storageBytes, 1000);
    });
    test('limit, dry run and errors', () async {
      var hosting = _FakeHosting();
      hosting.configs.addAll({
        'p1/p1-b': {'maxVersions': '1'},
        'p1/p1': {},
        'p2/p2': {'maxVersions': '10', 'cloudLoggingEnabled': true},
      });
      var sites = await hosting.client.listHostingSites('p1');
      expect(sites.map((site) => site.siteId), ['p1', 'p1-b']);

      var lines = <String>[];
      var results = await firebaseHostingProjectsMaxVersionsLog(
        hosting.client,
        projectIds: ['p1', 'error', 'p2'],
        maxVersions: 2,
        limit: true,
        dryRun: true,
        log: lines.add,
      );
      expect(hosting.patches, isEmpty);
      expect(results.map((result) => result.name), [
        'p1/p1',
        'p1/p1-b',
        'error',
        'p2/p2',
      ]);
      expect(results.where((result) => result.changed).length, 2);
      expect(lines.first, startsWith('p1/p1 '));
      expect(lines.first, endsWith('unlimited -> 2 (dry run)'));
      expect(lines[2], contains('403'));
      expect(
        lines.last,
        '3 sites, errors 1, would change 2, '
        'before (1: 1, 10: 1, unlimited: 1), after (1: 1, 2: 2)',
      );

      results = await firebaseHostingProjectsMaxVersions(
        hosting.client,
        projectIds: ['p1', 'p2'],
        maxVersions: 2,
        limit: true,
      );
      expect(hosting.patches, ['p1/p1 2', 'p2/p2 2']);
      expect(results.where((result) => result.updated).length, 2);
      expect(hosting.configs['p2/p2']!['cloudLoggingEnabled'], isTrue);

      // Read only
      results = await firebaseHostingProjectsMaxVersions(
        hosting.client,
        projectIds: ['p1', 'p2'],
      );
      expect(results.map((result) => result.before), [2, 1, 2]);
      expect(results.where((result) => result.changed), isEmpty);
      expect(hosting.patches.length, 2);
    });
  });

  group('resource manager', () {
    FirebaseManagerClient newClient(
      Future<http.Response> Function(http.Request request) handle,
    ) => FirebaseManagerClient(
      tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
      client: MockClient(handle),
    );
    http.Response json(Object body) => http.Response(jsonEncode(body), 200);

    test('GoogleCloudProjectAccess', () {
      var access = GoogleCloudProjectAccess.fromPolicy({
        'bindings': [
          {
            'role': 'roles/owner',
            'members': [
              'user:Me@Example.com',
              'user:someone@client.example',
              'serviceAccount:p1@p1.iam.gserviceaccount.com',
              'deleted:user:old@client.example?uid=1',
            ],
          },
          {
            'role': 'roles/firebase.admin',
            'members': ['user:me@example.com'],
          },
          {
            'role': 'roles/editor',
            'members': ['group:team@example.com'],
          },
          {
            'role': 'roles/viewer',
            'members': ['user:me@example.com'],
            'condition': {'expression': 'request.time < timestamp("x")'},
          },
        ],
      }, account: 'me@example.com');
      expect(access.roles, ['firebase.admin', 'owner']);
      expect(access.isOwner, isTrue);
      expect(access.otherOwnerDomains('me@example.com'), [
        'client.example',
        'service account',
      ]);
      expect(access.otherOwnerDomains(null), [
        'client.example',
        'example.com',
        'service account',
      ]);
      var editor = GoogleCloudProjectAccess.fromPolicy({
        'bindings': [
          {
            'role': 'roles/editor',
            'members': ['user:me@example.com'],
          },
          {
            'role': 'roles/owner',
            'members': ['user:boss@gmail.com'],
          },
        ],
      }, account: 'me@example.com');
      expect(editor.roles, ['editor']);
      expect(editor.isOwner, isFalse);
      expect(editor.otherOwnerDomains('me@example.com'), ['gmail.com']);
      expect(
        GoogleCloudProjectAccess.fromPolicy(
          {},
          account: 'me@example.com',
        ).roles,
        isEmpty,
      );
    });

    test('listCloudProjects, searchOrganizations, getProjectAccess', () async {
      var client = newClient((request) async {
        var url = request.url;
        expect(url.host, 'cloudresourcemanager.googleapis.com');
        if (url.path == '/v1/projects') {
          expect(url.queryParameters['filter'], 'lifecycleState:ACTIVE');
          return json({
            'projects': [
              {
                'projectId': 'p1',
                'parent': {'type': 'organization', 'id': '123'},
              },
              {'projectId': 'p2'},
            ],
          });
        }
        if (url.path == '/v1/organizations:search') {
          expect(request.method, 'POST');
          return json({
            'organizations': [
              {'name': 'organizations/123', 'displayName': 'example.com'},
            ],
          });
        }
        expect(url.path, '/v1/projects/p1:getIamPolicy');
        expect(request.method, 'POST');
        return json({
          'bindings': [
            {
              'role': 'roles/owner',
              'members': ['user:me@example.com'],
            },
          ],
        });
      });
      var projects = await client.listCloudProjects();
      expect(projects.map((project) => project.parent), [
        'organization/123',
        null,
      ]);
      var organizations = await client.searchOrganizations();
      expect(organizations.single.id, '123');
      expect(organizations.single.displayName, 'example.com');
      var access = await client.getProjectAccess(
        'p1',
        account: 'me@example.com',
      );
      expect(access.isOwner, isTrue);
      expect(access.otherOwnerDomains('me@example.com'), isEmpty);
    });

    test('getAccountEmail', () async {
      var client = newClient((request) async {
        expect(request.url.host, 'oauth2.googleapis.com');
        expect(request.url.queryParameters['access_token'], 'token');
        return json({'email': 'me@example.com', 'scope': 'x'});
      });
      expect(await client.getAccountEmail(), 'me@example.com');
    });
  });

  group('storage usage', () {
    test('getStorageUsage', () async {
      var queries = <String>[];
      var client = FirebaseManagerClient(
        tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
        client: MockClient((request) async {
          var parameters = request.url.queryParameters;
          var filter = parameters['filter']!;
          queries.add(filter);
          expect(parameters['aggregation.alignmentPeriod'], '86400s');
          expect(parameters['aggregation.perSeriesAligner'], 'ALIGN_MAX');
          Map<String, Object?> series(List<Object> values) => {
            'points': [
              for (var value in values)
                {
                  'value': value is int
                      ? {'int64Value': '$value'}
                      : {'doubleValue': value},
                },
            ],
          };
          List<Map<String, Object?>> seriesList;
          if (filter.contains(cloudStorageStorageMetricType)) {
            // Newest first, doubles: 2 buckets.
            seriesList = [
              series([1000.4, 900.0]),
              series([500.0]),
            ];
          } else if (filter.contains(firebaseHostingStorageMetricType)) {
            seriesList = [
              series([300]),
              series([200, 100]),
            ];
          } else if (filter.contains('data_and_index_storage_bytes')) {
            seriesList = [
              series([50]),
            ];
          } else if (filter.contains('backups_storage_bytes')) {
            seriesList = [
              series([7]),
            ];
          } else if (filter.contains(artifactRegistryStorageMetricType)) {
            return http.Response(
              jsonEncode({
                'error': {'message': 'denied'},
              }),
              403,
            );
          } else {
            return http.Response('{}', 200);
          }
          return http.Response(jsonEncode({'timeSeries': seriesList}), 200);
        }),
      );
      var usage = await client.getStorageUsage('p1');
      expect(usage.cloudStorageBytes, 1500);
      expect(usage.hostingBytes, 500);
      expect(usage.firestoreBytes, 57);
      expect(usage.databaseBytes, isNull);
      expect(usage.artifactRegistryBytes, isNull);
      expect(usage.totalBytes, 2057);
      expect(queries.length, 7);

      // Every read failing: the error is thrown.
      var failing = FirebaseManagerClient(
        tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
        client: MockClient(
          (request) async => http.Response(
            jsonEncode({
              'error': {'message': 'Cloud Monitoring API has not been used'},
            }),
            403,
          ),
        ),
      );
      await expectLater(
        failing.getStorageUsage('p1'),
        throwsA(isA<FirebaseRestException>()),
      );
    });
  });

  group('access token client', () {
    test('authorizes each request, the quota project when known', () async {
      var requests = <http.BaseRequest>[];
      var inner = MockClient((request) async {
        requests.add(request);
        return http.Response('{}', 200);
      });
      var tokens = 0;
      var provider = GoogleAccessTokenProvider.function(
        () async => 'token${++tokens}',
      );
      var client = GoogleAccessTokenClient(provider, client: inner);
      await client.get(Uri.parse('https://example.com/a'));
      await client.get(Uri.parse('https://example.com/b'));
      expect(requests.map((r) => r.headers['Authorization']), [
        'Bearer token1',
        'Bearer token2',
      ]);
      expect(
        requests.first.headers.containsKey('x-goog-user-project'),
        isFalse,
      );

      requests.clear();
      client = GoogleAccessTokenClient(
        GoogleAccessTokenProvider.function(
          () async => 'token',
          quotaProjectId: 'adc-project',
        ),
        client: inner,
      );
      await client.get(Uri.parse('https://example.com'));
      expect(requests.single.headers['x-goog-user-project'], 'adc-project');

      requests.clear();
      client = GoogleAccessTokenClient(
        provider,
        client: inner,
        quotaProjectId: 'my-project',
      );
      await client.get(Uri.parse('https://example.com'));
      await client.get(
        Uri.parse('https://example.com'),
        headers: {'x-goog-user-project': 'other-project'},
      );
      expect(requests.map((r) => r.headers['x-goog-user-project']), [
        'my-project',
        'other-project',
      ]);
    });

    test('a token failure fails the request', () async {
      var client = GoogleAccessTokenClient(
        GoogleAccessTokenProvider.function(
          () async => throw StateError('run firebase login'),
        ),
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      expect(
        client.get(Uri.parse('https://example.com')),
        throwsA(isA<StateError>()),
      );
    });
  });
}
