import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';
import 'package:test/test.dart';

const _refusal =
    'Other cleanup policies are in dry run: setting this policy would start '
    'them. Change it in the console.';

/// A repository (recorded shape, names anonymised).
Map<String, Object?> _repository(
  String location,
  String id, {
  String? sizeBytes = '1782663178',
  Map<String, Object?>? cleanupPolicies,
  bool? cleanupPolicyDryRun,
  Map<String, Object?>? labels,
}) => {
  'name': 'projects/my-project/locations/$location/repositories/$id',
  'format': 'DOCKER',
  'description': 'A repository.',
  'labels': ?labels,
  'createTime': '2022-11-13T15:57:13.330908Z',
  'updateTime': '2026-06-04T10:24:43.607691Z',
  'mode': 'STANDARD_REPOSITORY',
  'sizeBytes': ?sizeBytes,
  'cleanupPolicies': ?cleanupPolicies,
  'cleanupPolicyDryRun': ?cleanupPolicyDryRun,
  'vulnerabilityScanningConfig': {
    'enablementState': 'SCANNING_DISABLED',
    'enablementStateReason':
        'API containerscanning.googleapis.com is not enabled.',
  },
  'satisfiesPzi': true,
};

Map<String, Object?> _location(String id) => {
  'name': 'projects/my-project/locations/$id',
  'labels': {'cloud.googleapis.com/region': id},
  'locationId': id,
};

Map<String, Object?> _policy(String id, String olderThan) => {
  'id': id,
  'action': 'DELETE',
  'condition': {'tagState': 'ANY', 'olderThan': olderThan},
};

http.Response _disabled() => http.Response(
  jsonEncode({
    'error': {
      'code': 403,
      'message':
          'Artifact Registry API has not been used in project 123 before or '
          'it is disabled.',
      'status': 'PERMISSION_DENIED',
      'details': [
        {'reason': 'SERVICE_DISABLED'},
      ],
    },
  }),
  403,
);

void main() {
  group('artifact registry repositories', () {
    late List<Uri> urls;

    /// Answers the locations and the repositories of each location, in pages
    /// (one page per list entry).
    FirebaseManagerClient client({
      List<List<Map<String, Object?>>> locationPages = const [[]],
      Map<String, List<List<Map<String, Object?>>>> repositoryPages = const {},
      bool disabled = false,
      String? failingLocation,
    }) {
      urls = [];
      return FirebaseManagerClient(
        tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
        client: MockClient((request) async {
          urls.add(request.url);
          if (disabled) {
            return _disabled();
          }
          var token = request.url.queryParameters['pageToken'];
          var index = token == null ? 0 : int.parse(token);
          var segments = request.url.pathSegments;
          // /v1/projects/my-project/locations[/<location>/repositories]
          if (segments.length == 4) {
            return http.Response(
              jsonEncode({
                'locations': locationPages[index],
                if (index + 1 < locationPages.length)
                  'nextPageToken': '${index + 1}',
              }),
              200,
            );
          }
          var location = segments[4];
          if (location == failingLocation) {
            return http.Response('{"error":{"message":"denied"}}', 403);
          }
          var pages =
              repositoryPages[location] ?? const [<Map<String, Object?>>[]];
          return http.Response(
            jsonEncode({
              // An empty list is an empty object.
              if (pages[index].isNotEmpty) 'repositories': pages[index],
              if (index + 1 < pages.length) 'nextPageToken': '${index + 1}',
            }),
            200,
          );
        }),
      );
    }

    test('repositories of two locations with size and policies', () async {
      var c = client(
        locationPages: [
          [_location('europe-west1'), _location('us-central1')],
        ],
        repositoryPages: {
          'europe-west1': [
            [
              _repository(
                'europe-west1',
                'gcf-artifacts',
                labels: {'goog-managed-by': 'cloudfunctions'},
              ),
              _repository(
                'europe-west1',
                'my-repo',
                sizeBytes: '383990930',
                cleanupPolicies: {
                  'keep-recent': {
                    'id': 'keep-recent',
                    'action': 'KEEP',
                    'mostRecentVersions': {'keepCount': 3},
                  },
                  'firebase-functions-cleanup': _policy(
                    'firebase-functions-cleanup',
                    '259200s',
                  ),
                },
                cleanupPolicyDryRun: true,
              ),
            ],
          ],
          'us-central1': [
            [_repository('us-central1', 'gcf-artifacts', sizeBytes: null)],
          ],
        },
      );
      var repositories = (await c.getArtifactRegistryRepositories(
        'my-project',
      ))!;
      expect(
        urls.first.toString(),
        startsWith(
          'https://artifactregistry.googleapis.com/v1/projects/my-project/'
          'locations',
        ),
      );
      expect(
        repositories.map((r) => '${r.location}/${r.id}').toList()..sort(),
        [
          'europe-west1/gcf-artifacts',
          'europe-west1/my-repo',
          'us-central1/gcf-artifacts',
        ],
      );
      var gcf = repositories[0];
      expect(
        gcf.name,
        'projects/my-project/locations/europe-west1/repositories/'
        'gcf-artifacts',
      );
      expect(gcf.format, 'DOCKER');
      expect(gcf.sizeBytes, 1782663178);
      expect(gcf.cleanupPolicyIds, isEmpty);
      expect(gcf.cleanupPolicyDryRun, isFalse);
      expect(gcf.firebaseCleanupDays, isNull);
      expect(gcf.isFunctionsRepository, isTrue);
      var mine = repositories[1];
      expect(mine.isFunctionsRepository, isFalse);
      expect(mine.sizeBytes, 383990930);
      expect(mine.cleanupPolicyIds, [
        'keep-recent',
        'firebase-functions-cleanup',
      ]);
      expect(mine.cleanupPolicyDryRun, isTrue);
      expect(mine.firebaseCleanupDays, 3);
      // No sizeBytes reported: a new repository, 0.
      expect(repositories[2].sizeBytes, 0);
      expect(repositories[2].location, 'us-central1');
    });

    test('paginated locations and repositories are counted once', () async {
      var c = client(
        locationPages: [
          [_location('europe-west1')],
          [_location('us-central1')],
        ],
        repositoryPages: {
          'europe-west1': [
            [_repository('europe-west1', 'my-repo-a')],
            [_repository('europe-west1', 'my-repo-b')],
            [_repository('europe-west1', 'my-repo-c')],
          ],
          'us-central1': [
            [_repository('us-central1', 'my-repo-d')],
          ],
        },
      );
      var repositories = (await c.getArtifactRegistryRepositories(
        'my-project',
      ))!;
      expect(repositories.map((r) => r.id).toList()..sort(), [
        'my-repo-a',
        'my-repo-b',
        'my-repo-c',
        'my-repo-d',
      ]);
    });

    test('no repository: empty', () async {
      var c = client(
        locationPages: [
          [_location('europe-west1')],
        ],
      );
      expect(await c.getArtifactRegistryRepositories('my-project'), isEmpty);
    });

    test('Artifact Registry API disabled: null', () async {
      var c = client(disabled: true);
      expect(await c.getArtifactRegistryRepositories('my-project'), isNull);
    });

    test('another error is thrown', () async {
      var c = client(
        locationPages: [
          [_location('europe-west1'), _location('us-central1')],
        ],
        failingLocation: 'us-central1',
      );
      await expectLater(
        c.getArtifactRegistryRepositories('my-project'),
        throwsA(isA<FirebaseRestException>()),
      );
    });

    test('firebaseCleanupDays is read from olderThan', () {
      int? days(String olderThan) => ArtifactRegistryRepositoryInfo.fromJson(
        _repository(
          'europe-west1',
          'gcf-artifacts',
          cleanupPolicies: {
            'firebase-functions-cleanup': _policy(
              'firebase-functions-cleanup',
              olderThan,
            ),
          },
        ),
      ).firebaseCleanupDays;
      expect(days('86400s'), 1);
      expect(days('604800s'), 7);
      // The CLI floors to whole days.
      expect(days('129600s'), 1);
      expect(days('1.5s'), isNull);
      expect(days('2d'), isNull);
      // Another policy id is not the CLI's.
      expect(
        ArtifactRegistryRepositoryInfo.fromJson(
          _repository(
            'europe-west1',
            'gcf-artifacts',
            cleanupPolicies: {'mine': _policy('mine', '86400s')},
          ),
        ).firebaseCleanupDays,
        isNull,
      );
    });

    test('json round trip', () {
      var repository = ArtifactRegistryRepositoryInfo(
        name: 'projects/my-project/locations/europe-west1/repositories/my-repo',
        id: 'my-repo',
        location: 'europe-west1',
        format: 'DOCKER',
        sizeBytes: 1782663178,
        cleanupPolicyIds: ['keep-recent', 'firebase-functions-cleanup'],
        cleanupPolicyDryRun: true,
        firebaseCleanupDays: 3,
      );
      var json =
          jsonDecode(jsonEncode(repository.toJson())) as Map<String, Object?>;
      var back = ArtifactRegistryRepositoryInfo.fromJson(json);
      expect(back.toJson(), repository.toJson());
      expect(back.id, 'my-repo');
      expect(back.location, 'europe-west1');
      expect(back.sizeBytes, 1782663178);
      expect(back.cleanupPolicyIds, [
        'keep-recent',
        'firebase-functions-cleanup',
      ]);
      expect(back.cleanupPolicyDryRun, isTrue);
      expect(back.firebaseCleanupDays, 3);
      var minimal = ArtifactRegistryRepositoryInfo(
        name: 'projects/my-project/locations/europe-west1/repositories/my-repo',
        id: 'my-repo',
        location: 'europe-west1',
      );
      var minimalBack = ArtifactRegistryRepositoryInfo.fromJson(
        jsonDecode(jsonEncode(minimal.toJson())) as Map<String, Object?>,
      );
      expect(minimalBack.toJson(), minimal.toJson());
      expect(minimalBack.cleanupPolicyIds, isEmpty);
      expect(minimalBack.format, isNull);
      expect(minimalBack.firebaseCleanupDays, isNull);
    });
  });

  group('firebase cleanup policy', () {
    ArtifactRegistryRepositoryInfo info(Map<String, Object?> json) =>
        ArtifactRegistryRepositoryInfo.fromJson(json);

    test('the policy id of the Firebase CLI', () {
      expect(firebaseCleanupPolicyId, 'firebase-functions-cleanup');
      var json = _repository(
        'europe-west1',
        'gcf-artifacts',
        cleanupPolicies: {
          firebaseCleanupPolicyId: _policy(firebaseCleanupPolicyId, '86400s'),
        },
      );
      var repository = info(json);
      expect(repository.cleanupPolicyIds, [firebaseCleanupPolicyId]);
      expect(repository.firebaseCleanupDays, 1);
      // The body sets that id.
      var body = firebaseCleanupPolicyPatchBody(json, days: 2);
      expect((body['cleanupPolicies'] as Map).keys, [firebaseCleanupPolicyId]);
    });

    test('refusal: dry run with another policy', () {
      expect(
        firebaseCleanupPolicyRefusal(
          info(
            _repository(
              'europe-west1',
              'my-repo',
              cleanupPolicies: {'keep-recent': _policy('keep-recent', '1s')},
              cleanupPolicyDryRun: true,
            ),
          ),
        ),
        _refusal,
      );
      // The CLI policy next to another one.
      expect(
        firebaseCleanupPolicyRefusal(
          info(
            _repository(
              'europe-west1',
              'my-repo',
              cleanupPolicies: {
                'firebase-functions-cleanup': _policy(
                  'firebase-functions-cleanup',
                  '86400s',
                ),
                'keep-recent': _policy('keep-recent', '1s'),
              },
              cleanupPolicyDryRun: true,
            ),
          ),
        ),
        _refusal,
      );
    });

    test('no refusal otherwise', () {
      // Another policy, not in dry run.
      expect(
        firebaseCleanupPolicyRefusal(
          info(
            _repository(
              'europe-west1',
              'my-repo',
              cleanupPolicies: {'keep-recent': _policy('keep-recent', '1s')},
              cleanupPolicyDryRun: false,
            ),
          ),
        ),
        isNull,
      );
      // Dry run, but only the CLI policy: nothing else to start.
      expect(
        firebaseCleanupPolicyRefusal(
          info(
            _repository(
              'europe-west1',
              'my-repo',
              cleanupPolicies: {
                'firebase-functions-cleanup': _policy(
                  'firebase-functions-cleanup',
                  '86400s',
                ),
              },
              cleanupPolicyDryRun: true,
            ),
          ),
        ),
        isNull,
      );
      // Dry run without any policy.
      expect(
        firebaseCleanupPolicyRefusal(
          info(
            _repository('europe-west1', 'my-repo', cleanupPolicyDryRun: true),
          ),
        ),
        isNull,
      );
      // Nothing set.
      expect(
        firebaseCleanupPolicyRefusal(
          info(_repository('europe-west1', 'my-repo')),
        ),
        isNull,
      );
    });

    group('patch body', () {
      test('no policy: the CLI policy, 1 day by default', () {
        var body = firebaseCleanupPolicyPatchBody(
          _repository('europe-west1', 'gcf-artifacts'),
        );
        expect(body, {
          'name':
              'projects/my-project/locations/europe-west1/repositories/'
              'gcf-artifacts',
          'cleanupPolicies': {
            'firebase-functions-cleanup': {
              'id': 'firebase-functions-cleanup',
              'condition': {'tagState': 'ANY', 'olderThan': '86400s'},
              'action': 'DELETE',
            },
          },
          'cleanupPolicyDryRun': false,
          'labels': <String, Object?>{},
        });
      });

      test('another policy is kept', () {
        var keep = {
          'id': 'keep-recent',
          'action': 'KEEP',
          'mostRecentVersions': {'keepCount': 3},
        };
        var body = firebaseCleanupPolicyPatchBody(
          _repository(
            'europe-west1',
            'my-repo',
            cleanupPolicies: {'keep-recent': keep},
            cleanupPolicyDryRun: false,
          ),
        );
        var policies = body['cleanupPolicies'] as Map<String, Object?>;
        expect(policies.keys, ['keep-recent', 'firebase-functions-cleanup']);
        expect(policies['keep-recent'], keep);
        expect(body['cleanupPolicyDryRun'], isFalse);
      });

      test('an existing CLI policy is replaced, days 3', () {
        var body = firebaseCleanupPolicyPatchBody(
          _repository(
            'europe-west1',
            'my-repo',
            cleanupPolicies: {
              'firebase-functions-cleanup': {
                'id': 'firebase-functions-cleanup',
                'action': 'DELETE',
                'condition': {
                  'tagState': 'TAGGED',
                  'olderThan': '86400s',
                  'packageNamePrefixes': ['x'],
                },
              },
              'keep-recent': _policy('keep-recent', '1s'),
            },
          ),
          days: 3,
        );
        var policies = body['cleanupPolicies'] as Map<String, Object?>;
        expect(policies.keys, ['firebase-functions-cleanup', 'keep-recent']);
        expect(policies['firebase-functions-cleanup'], {
          'id': 'firebase-functions-cleanup',
          'condition': {'tagState': 'ANY', 'olderThan': '259200s'},
          'action': 'DELETE',
        });
      });

      test('the opt out label is removed, the others kept', () {
        var repository = _repository(
          'europe-west1',
          'gcf-artifacts',
          labels: {
            'goog-managed-by': 'cloudfunctions',
            'firebase-functions-cleanup-opted-out': 'true',
          },
        );
        var body = firebaseCleanupPolicyPatchBody(repository);
        expect(body['labels'], {'goog-managed-by': 'cloudfunctions'});
        // The input is not modified.
        expect(
          (repository['labels'] as Map).keys,
          contains('firebase-functions-cleanup-opted-out'),
        );
      });

      test('dry run is turned off', () {
        var body = firebaseCleanupPolicyPatchBody(
          _repository(
            'europe-west1',
            'gcf-artifacts',
            cleanupPolicyDryRun: true,
          ),
        );
        expect(body['cleanupPolicyDryRun'], isFalse);
      });

      test('days below 1 are refused', () {
        for (var days in [0, -1]) {
          expect(
            () => firebaseCleanupPolicyPatchBody(
              _repository('europe-west1', 'gcf-artifacts'),
              days: days,
            ),
            throwsArgumentError,
          );
        }
      });
    });

    group('setFirebaseCleanupPolicy', () {
      const name =
          'projects/my-project/locations/europe-west1/repositories/'
          'gcf-artifacts';
      late List<http.Request> requests;

      FirebaseManagerClient client(
        Map<String, Object?> repository, {
        int patchStatus = 200,
      }) {
        requests = [];
        return FirebaseManagerClient(
          tokenProvider: GoogleAccessTokenProvider.function(
            () async => 'token',
          ),
          client: MockClient((request) async {
            requests.add(request);
            if (request.method == 'GET') {
              return http.Response(jsonEncode(repository), 200);
            }
            return http.Response(
              patchStatus == 200
                  ? jsonEncode(repository)
                  : '{"error":{"message":"denied"}}',
              patchStatus,
            );
          }),
        );
      }

      test('GET then one PATCH with the body and the update mask', () async {
        var repository = _repository(
          'europe-west1',
          'gcf-artifacts',
          cleanupPolicies: {'keep-recent': _policy('keep-recent', '1s')},
          labels: {
            'goog-managed-by': 'cloudfunctions',
            'firebase-functions-cleanup-opted-out': 'true',
          },
        );
        var c = client(repository);
        await c.setFirebaseCleanupPolicy(name, days: 3);
        expect(requests.map((r) => r.method).toList(), ['GET', 'PATCH']);
        var get = requests[0];
        expect(
          get.url.toString(),
          'https://artifactregistry.googleapis.com/v1/$name',
        );
        var patch = requests[1];
        expect(patch.url.origin, 'https://artifactregistry.googleapis.com');
        expect(patch.url.path, '/v1/$name');
        expect(
          patch.url.queryParameters['updateMask'],
          'cleanupPolicies,cleanupPolicyDryRun,labels',
        );
        expect(patch.url.queryParameters.keys, ['updateMask']);
        expect(patch.headers['Authorization'], 'Bearer token');
        // The literal body, 3 days = 3 * 86400 = 259200 seconds.
        expect(jsonDecode(patch.body), {
          'name': name,
          'cleanupPolicies': {
            'keep-recent': {
              'id': 'keep-recent',
              'action': 'DELETE',
              'condition': {'tagState': 'ANY', 'olderThan': '1s'},
            },
            'firebase-functions-cleanup': {
              'id': 'firebase-functions-cleanup',
              'condition': {'tagState': 'ANY', 'olderThan': '259200s'},
              'action': 'DELETE',
            },
          },
          'cleanupPolicyDryRun': false,
          'labels': {'goog-managed-by': 'cloudfunctions'},
        });
      });

      test('refused in dry run with another policy: no PATCH sent', () async {
        var c = client(
          _repository(
            'europe-west1',
            'gcf-artifacts',
            cleanupPolicies: {'keep-recent': _policy('keep-recent', '1s')},
            cleanupPolicyDryRun: true,
          ),
        );
        await expectLater(
          c.setFirebaseCleanupPolicy(name),
          throwsA(
            isA<StateError>().having((e) => e.message, 'message', _refusal),
          ),
        );
        expect(requests.map((r) => r.method).toList(), ['GET']);
      });

      test('a repository that is not gcf-artifacts: nothing sent', () async {
        var c = client(_repository('europe-west1', 'my-repo'));
        const prefix =
            'projects/my-project/locations/europe-west1/repositories/';
        for (var id in [
          'my-repo',
          'my-gcf-artifacts',
          'gcf-artifacts-old',
          'GCF-ARTIFACTS',
        ]) {
          var other = '$prefix$id';
          await expectLater(
            c.setFirebaseCleanupPolicy(other),
            throwsA(
              isA<ArgumentError>().having(
                (e) => e.toString(),
                'message',
                contains('only set on a gcf-artifacts repository'),
              ),
            ),
          );
        }
        // No GET either.
        expect(requests, isEmpty);
        // Every location of gcf-artifacts is accepted.
        await c.setFirebaseCleanupPolicy(
          'projects/my-project/locations/us-central1/repositories/'
          'gcf-artifacts',
        );
        expect(requests.map((r) => r.method).toList(), ['GET', 'PATCH']);
      });

      test('days below 1 and a bad name send nothing', () async {
        var c = client(_repository('europe-west1', 'gcf-artifacts'));
        await expectLater(
          c.setFirebaseCleanupPolicy(name, days: 0),
          throwsArgumentError,
        );
        for (var bad in [
          'gcf-artifacts',
          'projects/my-project/locations/europe-west1',
          'projects/my-project/locations/europe-west1/repositories/a/b',
          '../projects/my-project/locations/europe-west1/repositories/a',
        ]) {
          await expectLater(
            c.setFirebaseCleanupPolicy(bad),
            throwsArgumentError,
          );
        }
        expect(requests, isEmpty);
      });

      test('a refused PATCH is thrown', () async {
        var c = client(
          _repository('europe-west1', 'gcf-artifacts'),
          patchStatus: 403,
        );
        await expectLater(
          c.setFirebaseCleanupPolicy(name),
          throwsA(isA<FirebaseRestException>()),
        );
        expect(requests.map((r) => r.method).toList(), ['GET', 'PATCH']);
      });
    });
  });
}
