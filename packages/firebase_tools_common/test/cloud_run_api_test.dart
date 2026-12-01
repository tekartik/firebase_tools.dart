import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';
import 'package:test/test.dart';

/// A Cloud Run v2 service (recorded shape, names anonymised).
Map<String, Object?> _service(
  String location,
  String name, {
  Map<String, Object?>? limits,
  Object? cpuIdle,
  bool noResources = false,
  List<Map<String, Object?>>? volumes,
}) => {
  'name': 'projects/my-project/locations/$location/services/$name',
  'uid': '00000000-0000-0000-0000-000000000000',
  'generation': '2',
  'createTime': '2026-11-29T11:57:06.080576Z',
  'client': 'gcloud',
  'ingress': 'INGRESS_TRAFFIC_ALL',
  'launchStage': 'GA',
  'template': {
    'scaling': {'maxInstanceCount': 3},
    'timeout': '300s',
    'containers': [
      {
        'image': '$location-docker.pkg.dev/my-project/my-repo/$name:latest',
        if (!noResources)
          'resources': {
            'limits': ?limits,
            'cpuIdle': ?cpuIdle,
            'startupCpuBoost': true,
          },
        'ports': [
          {'name': 'http1', 'containerPort': 8080},
        ],
      },
    ],
    'volumes': ?volumes,
    'executionEnvironment': 'EXECUTION_ENVIRONMENT_GEN2',
    'maxInstanceRequestConcurrency': 1,
  },
  'traffic': [
    {'type': 'TRAFFIC_TARGET_ALLOCATION_TYPE_LATEST', 'percent': 100},
  ],
  'terminalCondition': {'type': 'Ready', 'state': 'CONDITION_SUCCEEDED'},
};

/// A series of `cloud_run_revision`, one point for the whole interval the
/// way Monitoring answers an alignment period as long as the interval.
Map<String, Object?> _series(
  String metricType,
  String location,
  String service,
  Map<String, Object?> value,
  DateTime start,
  DateTime end,
) => {
  'metric': {'type': metricType},
  'resource': {
    'type': 'cloud_run_revision',
    'labels': {
      'service_name': service,
      'location': location,
      'project_id': 'my-project',
    },
  },
  'metricKind': 'DELTA',
  'valueType': value.containsKey('doubleValue') ? 'DOUBLE' : 'INT64',
  'points': [
    {
      'interval': {
        'startTime': start.toIso8601String(),
        'endTime': end.toIso8601String(),
      },
      'value': value,
    },
  ],
};

http.Response _disabled(String api) => http.Response(
  jsonEncode({
    'error': {
      'code': 403,
      'message':
          '$api has not been used in project 123 before or it is disabled.',
      'status': 'PERMISSION_DENIED',
      'details': [
        {'reason': 'SERVICE_DISABLED'},
      ],
    },
  }),
  403,
);

void main() {
  // 2026-11-29 14:00 PST: the month started on 1 November 00:00 PDT.
  var now = DateTime.utc(2026, 11, 29, 22);
  var monthStart = DateTime.utc(2026, 11, 1, 7);

  late List<Uri> urls;
  late List<Map<String, String>> metricRequests;

  /// Answers the services (pages of [pages] when several), the requests and
  /// the billable time of [requests] / [billable] keyed `location/service`.
  FirebaseManagerClient client({
    List<List<Map<String, Object?>>> pages = const [[]],
    Map<String, int> requests = const {},
    Map<String, double> billable = const {},
    bool runDisabled = false,
    bool monitoringDisabled = false,
    int? runStatus,
  }) {
    urls = [];
    metricRequests = [];
    return FirebaseManagerClient(
      tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
      client: MockClient((request) async {
        urls.add(request.url);
        if (request.url.host == 'run.googleapis.com') {
          if (runDisabled) {
            return _disabled('Cloud Run Admin API');
          }
          if (runStatus != null) {
            return http.Response('{"error":{"message":"denied"}}', runStatus);
          }
          var token = request.url.queryParameters['pageToken'];
          var index = token == null ? 0 : int.parse(token);
          return http.Response(
            jsonEncode({
              'services': pages[index],
              if (index + 1 < pages.length) 'nextPageToken': '${index + 1}',
            }),
            200,
          );
        }
        if (monitoringDisabled) {
          return _disabled('Cloud Monitoring API');
        }
        var parameters = request.url.queryParameters;
        metricRequests.add(parameters);
        var metricType = parameters['filter']!.split('"')[1];
        var start = DateTime.parse(parameters['interval.startTime']!);
        var end = DateTime.parse(parameters['interval.endTime']!);
        var isRequests = metricType.endsWith('/request_count');
        var values = isRequests ? requests : billable;
        return http.Response(
          jsonEncode({
            'timeSeries': [
              for (var entry in values.entries)
                _series(
                  metricType,
                  entry.key.split('/').first,
                  entry.key.split('/').last,
                  isRequests
                      ? {'int64Value': '${entry.value}'}
                      : {'doubleValue': entry.value},
                  start,
                  end,
                ),
            ],
            'unit': isRequests ? '1' : 's',
          }),
          200,
        );
      }),
    );
  }

  group('cloud run usage', () {
    test('services and their limits', () async {
      var c = client(
        pages: [
          [
            _service(
              'europe-west1',
              'my-service-a',
              limits: {'cpu': '1', 'memory': '512Mi'},
              cpuIdle: true,
            ),
            _service(
              'us-central1',
              'my-service-b',
              limits: {'cpu': '0.5', 'memory': '1Gi'},
              cpuIdle: false,
            ),
            _service(
              'europe-west1',
              'my-service-c',
              limits: {'cpu': '1000m', 'memory': '2G'},
            ),
            _service('europe-west1', 'my-service-d', noResources: true),
          ],
        ],
      );
      var list = (await c.getCloudRunUsage('my-project', now: now))!;
      expect(
        urls.first.toString(),
        startsWith(
          'https://run.googleapis.com/v2/projects/my-project/locations/-/'
          'services',
        ),
      );
      expect(list.map((s) => s.name), [
        'my-service-a',
        'my-service-b',
        'my-service-c',
        'my-service-d',
      ]);
      var a = list[0];
      expect(a.location, 'europe-west1');
      expect(a.cpuLimit, 1.0);
      expect(a.memoryBytes, 512 * 1024 * 1024);
      expect(a.requestBased, isTrue);
      var b = list[1];
      expect(b.location, 'us-central1');
      expect(b.cpuLimit, 0.5);
      expect(b.memoryBytes, 1024 * 1024 * 1024);
      expect(b.requestBased, isFalse);
      var cService = list[2];
      expect(cService.cpuLimit, 1.0);
      expect(cService.memoryBytes, 2000000000);
      // `resources` set without `cpuIdle`: the REST answer omits a false
      // proto3 bool, the CPU is always allocated.
      expect(
        cService.requestBased,
        isFalse,
        reason: 'resources without cpuIdle',
      );
      var d = list[3];
      // Cloud Run defaults: 1 vCPU, 512 MiB, request based.
      expect(d.cpuLimit, 1.0);
      expect(d.memoryBytes, 512 * 1024 * 1024);
      expect(d.requestBased, isTrue, reason: 'no resources');
    });

    test('a template without container is request based', () {
      var service = CloudRunServiceUsage.fromServiceJson({
        'name':
            'projects/my-project/locations/europe-west1/services/my-service',
        'template': <String, Object?>{},
      });
      expect(service.cpuLimit, 1.0);
      expect(service.memoryBytes, 512 * 1024 * 1024);
      expect(service.requestBased, isTrue);
    });

    test('the buckets mounted as volumes', () async {
      var c = client(
        pages: [
          [
            _service(
              'europe-west1',
              'my-service-a',
              volumes: [
                {
                  'name': 'data',
                  'gcs': {'bucket': 'my-bucket', 'readOnly': true},
                },
                // Not a bucket.
                {
                  'name': 'secrets',
                  'secret': {'secret': 'my-secret'},
                },
                {'name': 'cache', 'emptyDir': <String, Object?>{}},
                {
                  'name': 'exports',
                  'gcs': {
                    'bucket': 'my-other-bucket',
                    'mountOptions': ['implicit-dirs'],
                  },
                },
              ],
            ),
            _service('europe-west1', 'my-service-b'),
          ],
        ],
        requests: {'europe-west1/my-service-a': 3},
      );
      var list = (await c.getCloudRunUsage('my-project', now: now))!;
      // Kept with the usage of the month.
      expect(list.first.requests, 3);
      expect(list.first.mountedBuckets, ['my-bucket', 'my-other-bucket']);
      expect(list.last.mountedBuckets, isEmpty);
      expect(list.last.toJson().containsKey('mountedBuckets'), isFalse);
    });

    test('month to date, grouped per service', () async {
      var c = client(
        pages: [
          [
            _service(
              'europe-west1',
              'my-service-a',
              limits: {'cpu': '1', 'memory': '512Mi'},
              cpuIdle: true,
            ),
            _service(
              'us-central1',
              'my-service-b',
              limits: {'cpu': '0.5', 'memory': '1Gi'},
            ),
            _service('europe-west1', 'my-service-idle', limits: {'cpu': '2'}),
          ],
        ],
        requests: {
          'europe-west1/my-service-a': 120,
          'us-central1/my-service-b': 7,
        },
        billable: {
          'europe-west1/my-service-a': 600.5,
          'us-central1/my-service-b': 40,
        },
      );
      var list = (await c.getCloudRunUsage('my-project', now: now))!;
      var a = list[0];
      expect(a.requests, 120);
      expect(a.billableSeconds, 600.5);
      expect(a.cpuSeconds, 600.5);
      expect(a.gibSeconds, 300.25);
      var b = list[1];
      expect(b.requests, 7);
      expect(b.billableSeconds, 40);
      expect(b.cpuSeconds, 20);
      expect(b.gibSeconds, 40);
      var idle = list[2];
      expect(idle.requests, 0);
      expect(idle.billableSeconds, 0);
      expect(idle.cpuSeconds, 0);
      expect(idle.gibSeconds, 0);
    });

    test('the same service name in two locations is not mixed', () async {
      var c = client(
        pages: [
          [
            _service('europe-west1', 'my-service-a'),
            _service('us-central1', 'my-service-a'),
          ],
        ],
        requests: {
          'europe-west1/my-service-a': 5,
          'us-central1/my-service-a': 9,
        },
        billable: {
          'europe-west1/my-service-a': 1,
          'us-central1/my-service-a': 2,
        },
      );
      var list = (await c.getCloudRunUsage('my-project', now: now))!;
      expect(list.map((s) => (s.location, s.requests, s.billableSeconds)), [
        ('europe-west1', 5, 1.0),
        ('us-central1', 9, 2.0),
      ]);
    });

    test('a service seen only in the metrics is a deleted one', () async {
      var c = client(
        pages: [
          [_service('europe-west1', 'my-service-a')],
        ],
        requests: {
          'europe-west1/my-service-a': 3,
          'europe-west1/my-service-gone': 50,
          'us-central1/my-service-gone': 7,
        },
        billable: {'europe-west1/my-service-gone': 12.5},
      );
      var list = (await c.getCloudRunUsage('my-project', now: now))!;
      expect(list.length, 3);
      expect(list.first.name, 'my-service-a');
      expect(list.first.deleted, isFalse);
      expect(list.first.requests, 3);
      var gone = list[1];
      expect(gone.name, 'my-service-gone');
      expect(gone.location, 'europe-west1');
      expect(gone.deleted, isTrue);
      expect(gone.requests, 50);
      expect(gone.billableSeconds, 12.5);
      expect(gone.cpuLimit, isNull);
      expect(gone.memoryBytes, isNull);
      expect(gone.cpuSeconds, isNull);
      expect(gone.gibSeconds, isNull);
      expect(gone.requestBased, isTrue);
      // Same name in another location: its own entry, counted once.
      var other = list[2];
      expect(
        (other.location, other.requests, other.billableSeconds),
        ('us-central1', 7, 0.0),
      );
      expect(other.deleted, isTrue);
    });

    test('request: the Pacific month to now, one point', () async {
      var c = client(
        pages: [
          [_service('europe-west1', 'my-service-a')],
        ],
      );
      await c.getCloudRunUsage('my-project', now: now);
      expect(metricRequests.length, 2);
      expect(metricRequests.map((r) => r['filter']!.split('"')[1]).toSet(), {
        'run.googleapis.com/request_count',
        'run.googleapis.com/container/billable_instance_time',
      });
      for (var r in metricRequests) {
        expect(DateTime.parse(r['interval.startTime']!), monthStart);
        expect(DateTime.parse(r['interval.endTime']!), now);
        // The month holds the November 1 change: one point, no split.
        var seconds = now.difference(monthStart).inSeconds;
        expect(r['aggregation.alignmentPeriod'], '${seconds}s');
        expect(r['aggregation.perSeriesAligner'], 'ALIGN_SUM');
        expect(r['aggregation.crossSeriesReducer'], 'REDUCE_SUM');
      }
      // The group by is on the two labels, the service and its location.
      expect(
        Uri(
          query: urls.last.query,
        ).queryParametersAll['aggregation.groupByFields'],
        ['resource.label.service_name', 'resource.label.location'],
      );
    });

    test('request: a summer month starts at 07:00 UTC', () async {
      var c = client(
        pages: [
          [_service('europe-west1', 'my-service-a')],
        ],
      );
      await c.getCloudRunUsage('my-project', now: DateTime.utc(2026, 7, 15, 2));
      for (var r in metricRequests) {
        expect(
          DateTime.parse(r['interval.startTime']!),
          DateTime.utc(2026, 7, 1, 7),
        );
      }
    });

    test('request: the first minute of the month', () async {
      var c = client(
        pages: [
          [_service('europe-west1', 'my-service-a')],
        ],
      );
      await c.getCloudRunUsage('my-project', now: monthStart);
      for (var r in metricRequests) {
        var start = DateTime.parse(r['interval.startTime']!);
        var end = DateTime.parse(r['interval.endTime']!);
        expect(start, monthStart);
        // At least the 60 seconds Monitoring wants for an alignment period.
        expect(end.difference(start).inSeconds, 60);
        expect(r['aggregation.alignmentPeriod'], '60s');
      }
    });

    test('paginated services are counted once', () async {
      var c = client(
        pages: [
          [_service('europe-west1', 'my-service-a')],
          [_service('us-central1', 'my-service-b')],
        ],
        requests: {
          'europe-west1/my-service-a': 3,
          'us-central1/my-service-b': 4,
        },
      );
      var list = (await c.getCloudRunUsage('my-project', now: now))!;
      expect(list.map((s) => s.name), ['my-service-a', 'my-service-b']);
      expect(list.fold<int>(0, (sum, s) => sum + s.requests), 7);
    });

    test('no service and no usage: empty', () async {
      var c = client();
      expect(await c.getCloudRunUsage('my-project', now: now), isEmpty);
    });

    test('no listed service, only deleted ones', () async {
      var c = client(requests: {'europe-west1/my-service-gone': 4});
      var list = (await c.getCloudRunUsage('my-project', now: now))!;
      expect(list.length, 1);
      expect(list.single.deleted, isTrue);
      expect(list.single.requests, 4);
    });

    test('Cloud Run API disabled: null', () async {
      var c = client(runDisabled: true);
      expect(await c.getCloudRunUsage('my-project', now: now), isNull);
    });

    test('another error of the Cloud Run API is thrown', () async {
      var c = client(runStatus: 403);
      await expectLater(
        c.getCloudRunUsage('my-project', now: now),
        throwsA(isA<FirebaseRestException>()),
      );
    });

    test('Monitoring API disabled: a StateError, not null', () async {
      var c = client(
        pages: [
          [_service('europe-west1', 'my-service-a')],
        ],
        monitoringDisabled: true,
      );
      await expectLater(
        c.getCloudRunUsage('my-project', now: now),
        throwsA(isA<StateError>()),
      );
    });

    test('json round trip', () {
      var usage = CloudRunServiceUsage(
        name: 'my-service-a',
        location: 'europe-west1',
        cpuLimit: 0.5,
        memoryBytes: 1 << 30,
        requestBased: false,
        requests: 12,
        billableSeconds: 3.25,
      );
      var json = jsonDecode(jsonEncode(usage.toJson())) as Map<String, Object?>;
      var back = CloudRunServiceUsage.fromJson(json);
      expect(back.toJson(), usage.toJson());
      expect(back.name, 'my-service-a');
      expect(back.location, 'europe-west1');
      expect(back.cpuLimit, 0.5);
      expect(back.memoryBytes, 1 << 30);
      expect(back.requestBased, isFalse);
      expect(back.requests, 12);
      expect(back.billableSeconds, 3.25);
      expect(back.cpuSeconds, 1.625);
      expect(back.gibSeconds, 3.25);
      expect(back.deleted, isFalse);
      expect(back.mountedBuckets, isEmpty);
    });

    test('json round trip of the mounted buckets', () {
      var usage = CloudRunServiceUsage(
        name: 'my-service-a',
        location: 'europe-west1',
        cpuLimit: 1,
        memoryBytes: 1 << 29,
        mountedBuckets: ['my-bucket', 'my-other-bucket'],
      );
      var json = jsonDecode(jsonEncode(usage.toJson())) as Map<String, Object?>;
      expect(json['mountedBuckets'], ['my-bucket', 'my-other-bucket']);
      var back = CloudRunServiceUsage.fromJson(json);
      expect(back.toJson(), usage.toJson());
      expect(back.mountedBuckets, ['my-bucket', 'my-other-bucket']);
      // A usage cached before the field: none.
      var old = Map.of(json)..remove('mountedBuckets');
      expect(CloudRunServiceUsage.fromJson(old).mountedBuckets, isEmpty);
    });

    test('json round trip of a deleted service', () {
      var usage = CloudRunServiceUsage(
        name: 'my-service-gone',
        location: 'us-central1',
        cpuLimit: null,
        memoryBytes: null,
        requests: 50,
        billableSeconds: 12.5,
        deleted: true,
      );
      var json = jsonDecode(jsonEncode(usage.toJson())) as Map<String, Object?>;
      var back = CloudRunServiceUsage.fromJson(json);
      expect(back.toJson(), usage.toJson());
      expect(back.deleted, isTrue);
      expect(back.cpuLimit, isNull);
      expect(back.memoryBytes, isNull);
      expect(back.cpuSeconds, isNull);
      expect(back.gibSeconds, isNull);
      expect(back.requestBased, isTrue);
      expect(back.requests, 50);
      expect(back.billableSeconds, 12.5);
    });
  });
}
