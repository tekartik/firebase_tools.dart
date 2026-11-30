import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';
import 'package:test/test.dart';

/// A Cloud Scheduler job (recorded shape, names anonymised).
Map<String, Object?> _job(
  String location,
  String id, {
  String state = 'ENABLED',
  Map<String, Object?>? status,
  String? lastAttemptTime,
  Map<String, Object?>? target,
}) => {
  'name': 'projects/my-project/locations/$location/jobs/$id',
  ...(target ??
      {
        'httpTarget': {
          'uri': 'https://my-service-abcdefghij-ew.a.run.app/',
          'httpMethod': 'POST',
          'headers': {'User-Agent': 'Google-Cloud-Scheduler'},
          'oidcToken': {
            'serviceAccountEmail': 'my-account@my-project.iam.example',
            'audience': 'https://my-service-abcdefghij-ew.a.run.app',
          },
        },
      }),
  'userUpdateTime': '2025-01-27T17:11:45Z',
  'state': state,
  'status': ?status,
  'scheduleTime': '2026-11-30T22:00:04.496490Z',
  'lastAttemptTime': ?lastAttemptTime,
  'schedule': '0 23 * * *',
  'timeZone': 'Europe/Paris',
  'attemptDeadline': '180s',
};

Map<String, Object?> _location(String id) => {
  'name': 'projects/my-project/locations/$id',
  'labels': {'cloud.googleapis.com/region': id},
  'locationId': id,
};

http.Response _disabled() => http.Response(
  jsonEncode({
    'error': {
      'code': 403,
      'message':
          'Cloud Scheduler API has not been used in project 123 before or it '
          'is disabled.',
      'status': 'PERMISSION_DENIED',
      'details': [
        {'reason': 'SERVICE_DISABLED'},
      ],
    },
  }),
  403,
);

void main() {
  late List<Uri> urls;

  /// Answers the [locations] and the jobs of each location, in pages of
  /// [jobPages] (one page per list entry).
  FirebaseManagerClient client({
    List<List<Map<String, Object?>>> locationPages = const [[]],
    Map<String, List<List<Map<String, Object?>>>> jobPages = const {},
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
        // /v1/projects/my-project/locations[/<location>/jobs]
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
        var pages = jobPages[location] ?? const [<Map<String, Object?>>[]];
        return http.Response(
          jsonEncode({
            // An empty list is an empty object.
            if (pages[index].isNotEmpty) 'jobs': pages[index],
            if (index + 1 < pages.length) 'nextPageToken': '${index + 1}',
          }),
          200,
        );
      }),
    );
  }

  group('cloud scheduler jobs', () {
    test('jobs of every location', () async {
      var c = client(
        locationPages: [
          [
            _location('europe-west1'),
            _location('us-central1'),
            _location('asia-east1'),
          ],
        ],
        jobPages: {
          'europe-west1': [
            [_job('europe-west1', 'my-job-a')],
          ],
          'us-central1': [
            [_job('us-central1', 'my-job-b'), _job('us-central1', 'my-job-c')],
          ],
        },
      );
      var jobs = (await c.getCloudSchedulerJobs('my-project'))!;
      expect(
        urls.first.toString(),
        startsWith(
          'https://cloudscheduler.googleapis.com/v1/projects/my-project/'
          'locations',
        ),
      );
      expect(
        jobs.map((j) => (j.location, j.name)).toList()
          ..sort((a, b) => '${a.$1}/${a.$2}'.compareTo('${b.$1}/${b.$2}')),
        [
          ('europe-west1', 'my-job-a'),
          ('us-central1', 'my-job-b'),
          ('us-central1', 'my-job-c'),
        ],
      );
      var a = jobs.firstWhere((j) => j.name == 'my-job-a');
      expect(a.schedule, '0 23 * * *');
      expect(a.timeZone, 'Europe/Paris');
      expect(a.state, 'ENABLED');
      expect(a.target, 'https://my-service-abcdefghij-ew.a.run.app/');
      expect(a.lastAttemptTime, isNull);
      expect(a.statusCode, isNull);
      expect(a.failed, isFalse);
      expect(a.statusCodeName, isNull);
    });

    test('paginated locations and jobs are counted once', () async {
      var c = client(
        locationPages: [
          [_location('europe-west1')],
          [_location('us-central1')],
        ],
        jobPages: {
          'europe-west1': [
            [_job('europe-west1', 'my-job-a')],
            [_job('europe-west1', 'my-job-b')],
            [_job('europe-west1', 'my-job-c')],
          ],
          'us-central1': [
            [_job('us-central1', 'my-job-d')],
          ],
        },
      );
      var jobs = (await c.getCloudSchedulerJobs('my-project'))!;
      expect(jobs.map((j) => j.name).toList()..sort(), [
        'my-job-a',
        'my-job-b',
        'my-job-c',
        'my-job-d',
      ]);
    });

    test('a failed job: code 5 is NOT_FOUND', () async {
      var c = client(
        locationPages: [
          [_location('europe-west1')],
        ],
        jobPages: {
          'europe-west1': [
            [
              _job(
                'europe-west1',
                'my-job-a',
                status: {'code': 5},
                lastAttemptTime: '2026-11-29T22:00:05.291270Z',
              ),
              _job(
                'europe-west1',
                'my-job-b',
                status: {'code': 7, 'message': 'denied'},
              ),
              // A run that succeeded: the status has no code.
              _job('europe-west1', 'my-job-c', status: {}),
            ],
          ],
        },
      );
      var jobs = (await c.getCloudSchedulerJobs('my-project'))!;
      var a = jobs[0];
      expect(a.statusCode, 5);
      expect(a.failed, isTrue);
      expect(a.statusCodeName, 'NOT_FOUND');
      expect(a.lastAttemptTime, DateTime.utc(2026, 11, 29, 22, 0, 5, 291, 270));
      var b = jobs[1];
      expect(b.statusCodeName, 'PERMISSION_DENIED');
      expect(b.statusMessage, 'denied');
      var ok = jobs[2];
      expect(ok.statusCode, 0);
      expect(ok.failed, isFalse);
      expect(ok.statusCodeName, 'OK');
    });

    test('a paused job, other targets', () async {
      var c = client(
        locationPages: [
          [_location('europe-west1')],
        ],
        jobPages: {
          'europe-west1': [
            [
              _job('europe-west1', 'my-job-a', state: 'PAUSED'),
              _job(
                'europe-west1',
                'my-job-b',
                target: {
                  'pubsubTarget': {'topicName': 'projects/my-project/topics/t'},
                },
              ),
              _job(
                'europe-west1',
                'my-job-c',
                target: {
                  'appEngineHttpTarget': {'relativeUri': '/tasks/cron'},
                },
              ),
            ],
          ],
        },
      );
      var jobs = (await c.getCloudSchedulerJobs('my-project'))!;
      expect(jobs[0].state, 'PAUSED');
      expect(jobs[0].failed, isFalse);
      expect(jobs[1].target, 'projects/my-project/topics/t');
      expect(jobs[2].target, '/tasks/cron');
    });

    test('no job: empty', () async {
      var c = client(
        locationPages: [
          [_location('europe-west1')],
        ],
      );
      expect(await c.getCloudSchedulerJobs('my-project'), isEmpty);
    });

    test('Cloud Scheduler API disabled: null', () async {
      var c = client(disabled: true);
      expect(await c.getCloudSchedulerJobs('my-project'), isNull);
    });

    test('another error is thrown', () async {
      var c = client(
        locationPages: [
          [_location('europe-west1'), _location('us-central1')],
        ],
        failingLocation: 'us-central1',
      );
      await expectLater(
        c.getCloudSchedulerJobs('my-project'),
        throwsA(isA<FirebaseRestException>()),
      );
    });

    test('status code names', () {
      String? name(int? code) => CloudSchedulerJobInfo(
        name: 'my-job',
        location: 'europe-west1',
        state: 'ENABLED',
        statusCode: code,
      ).statusCodeName;
      expect(name(null), isNull);
      expect(name(0), 'OK');
      expect(name(4), 'DEADLINE_EXCEEDED');
      expect(name(13), 'INTERNAL');
      expect(name(16), 'UNAUTHENTICATED');
      expect(name(99), 'CODE_99');
    });

    test('json round trip', () {
      var job = CloudSchedulerJobInfo(
        name: 'my-job',
        location: 'europe-west1',
        schedule: '0 23 * * *',
        timeZone: 'Europe/Paris',
        state: 'PAUSED',
        lastAttemptTime: DateTime.utc(2026, 11, 29, 22, 0, 5),
        statusCode: 5,
        statusMessage: 'not found',
        target: 'https://my-service.example/',
      );
      var json = jsonDecode(jsonEncode(job.toJson())) as Map<String, Object?>;
      var back = CloudSchedulerJobInfo.fromJson(json);
      expect(back.toJson(), job.toJson());
      expect(back.name, 'my-job');
      expect(back.location, 'europe-west1');
      expect(back.lastAttemptTime, DateTime.utc(2026, 11, 29, 22, 0, 5));
      expect(back.failed, isTrue);
      var minimal = CloudSchedulerJobInfo(
        name: 'my-job',
        location: 'europe-west1',
        state: 'ENABLED',
      );
      expect(
        CloudSchedulerJobInfo.fromJson(minimal.toJson()).toJson(),
        minimal.toJson(),
      );
    });
  });
}
