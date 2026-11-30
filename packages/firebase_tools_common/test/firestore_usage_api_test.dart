import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';
import 'package:test/test.dart';

/// Recorded (project anonymised) answer of `databases.list`.
const _databasesAnswer = {
  'databases': [
    {
      'name': 'projects/my-project/databases/(default)',
      'uid': '00000000-0000-0000-0000-000000000000',
      'createTime': '2021-02-09T12:36:49.386Z',
      'updateTime': '2022-01-11T03:37:26.746299Z',
      'locationId': 'europe-west6',
      'type': 'FIRESTORE_NATIVE',
      'concurrencyMode': 'PESSIMISTIC',
      'versionRetentionPeriod': '3600s',
      'appEngineIntegrationMode': 'ENABLED',
      'pointInTimeRecoveryEnablement': 'POINT_IN_TIME_RECOVERY_DISABLED',
      'deleteProtectionState': 'DELETE_PROTECTION_DISABLED',
      'databaseEdition': 'STANDARD',
      'freeTier': true,
      'etag': 'etag',
    },
  ],
};

/// One day bucket: start, end (UTC) and the value.
typedef _Bucket = (DateTime, DateTime, int);

Map<String, Object?> _point(_Bucket bucket) => {
  'interval': {
    'startTime': bucket.$1.toIso8601String(),
    'endTime': bucket.$2.toIso8601String(),
  },
  'value': {'int64Value': '${bucket.$3}'},
};

/// A timeSeries answer the way Monitoring does for the `Database` resource
/// metrics (recorded, anonymised): newest first, no point on a day without
/// operations.
Map<String, Object?> _series(
  String metricType,
  String databaseId,
  List<_Bucket> buckets,
) => {
  'metric': {'type': metricType},
  'resource': {
    'type': 'firestore.googleapis.com/Database',
    'labels': {'project_id': 'my-project', 'database_id': databaseId},
  },
  'metricKind': 'DELTA',
  'valueType': 'INT64',
  'points': [for (var bucket in buckets.reversed) _point(bucket)],
};

/// A storage (gauge) series: the Database resource has a `location` label.
Map<String, Object?> _storageSeries(
  String metricType,
  String databaseId,
  String location,
  int value,
) => {
  'metric': {'type': metricType},
  'resource': {
    'type': 'firestore.googleapis.com/Database',
    'labels': {
      'database_id': databaseId,
      'location': location,
      'project_id': 'my-project',
    },
  },
  'metricKind': 'GAUGE',
  'valueType': 'INT64',
  'points': [
    {
      'interval': {
        'startTime': '2026-11-29T08:00:00Z',
        'endTime': '2026-11-29T08:00:00Z',
      },
      'value': {'int64Value': '$value'},
    },
  ],
};

class _Request {
  final String metric;
  final DateTime start;
  final DateTime end;
  final Map<String, String> parameters;
  _Request(this.metric, this.start, this.end, this.parameters);
}

_Bucket _day(int month, int day, int value, {bool summer = false}) {
  var hours = summer ? 7 : 8;
  return (
    DateTime.utc(2026, month, day, hours),
    DateTime.utc(2026, month, day + 1, hours),
    value,
  );
}

void main() {
  late List<_Request> requests;
  late List<String> paths;

  /// A client answering the databases and, per metric, the buckets of
  /// [data] for the `(default)` database and of [otherDatabases] (the ones
  /// ending inside the request interval), grouped by database like
  /// Monitoring does.
  FirebaseManagerClient client(
    Map<String, List<_Bucket>> data, {
    Object databases = _databasesAnswer,
    Map<String, Map<String, List<_Bucket>>> otherDatabases = const {},
    Map<String, int> storage = const {},
    Map<String, Map<String, int>> otherStorage = const {},
    bool storageDenied = false,
    bool monitoringDisabled = false,
  }) {
    requests = [];
    paths = [];
    return FirebaseManagerClient(
      tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
      client: MockClient((request) async {
        paths.add(request.url.path);
        if (request.url.path.endsWith('/databases')) {
          return http.Response(jsonEncode(databases), 200);
        }
        if (monitoringDisabled) {
          return http.Response(
            jsonEncode({
              'error': {
                'code': 403,
                'message':
                    'Cloud Monitoring API has not been used in project 123 '
                    'before or it is disabled.',
                'status': 'PERMISSION_DENIED',
                'details': [
                  {'reason': 'SERVICE_DISABLED'},
                ],
              },
            }),
            403,
          );
        }
        var parameters = request.url.queryParameters;
        var metric = parameters['filter']!.split('"')[1];
        var start = DateTime.parse(parameters['interval.startTime']!);
        var end = DateTime.parse(parameters['interval.endTime']!);
        if (metric.contains('/storage/')) {
          if (storageDenied) {
            return http.Response('{"error":{"message":"denied"}}', 403);
          }
          return http.Response(
            jsonEncode({
              'timeSeries': [
                if (storage[metric] != null)
                  _storageSeries(
                    metric,
                    '(default)',
                    'europe-west6',
                    storage[metric]!,
                  ),
                for (var entry in otherStorage.entries)
                  if (entry.value[metric] != null)
                    _storageSeries(
                      metric,
                      entry.key,
                      'eur3',
                      entry.value[metric]!,
                    ),
              ],
              'unit': 'By',
            }),
            200,
          );
        }
        requests.add(_Request(metric, start, end, parameters));
        List<_Bucket> inside(List<_Bucket>? buckets) => [
          for (var bucket in buckets ?? const <_Bucket>[])
            if (bucket.$2.isAfter(start) && !bucket.$2.isAfter(end)) bucket,
        ];
        var short = metric.split('/').last;
        var series = <Map<String, Object?>>[];
        var main = inside(data[short]);
        if (main.isNotEmpty) {
          series.add(_series(metric, '(default)', main));
        }
        for (var entry in otherDatabases.entries) {
          var other = inside(entry.value[short]);
          if (other.isNotEmpty) {
            series.add(_series(metric, entry.key, other));
          }
        }
        return http.Response(
          jsonEncode({
            if (series.isNotEmpty) 'timeSeries': series,
            'unit': '1',
          }),
          200,
        );
      }),
    );
  }

  group('firestore usage', () {
    // 2026-11-29 14:00 PST. The month starts on a 25 hour day (1 November).
    var now = DateTime.utc(2026, 11, 29, 22);

    test('no database', () async {
      var c = client({}, databases: <String, Object?>{});
      expect(await c.getFirestoreUsage('my-project', now: now), isNull);
      expect(requests, isEmpty);
    });

    test('API disabled', () async {
      var c = FirebaseManagerClient(
        tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
        client: MockClient(
          (request) async => http.Response(
            jsonEncode({
              'error': {
                'code': 403,
                'message':
                    'Cloud Firestore API has not been used in project 123 '
                    'before or it is disabled.',
                'status': 'PERMISSION_DENIED',
                'details': [
                  {'reason': 'SERVICE_DISABLED'},
                ],
              },
            }),
            403,
          ),
        ),
      );
      expect(await c.getFirestoreUsage('my-project', now: now), isNull);
    });

    test('another 403 is an error', () async {
      var c = FirebaseManagerClient(
        tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
        client: MockClient(
          (request) async => http.Response(
            jsonEncode({
              'error': {'message': 'Permission denied'},
            }),
            403,
          ),
        ),
      );
      await expectLater(
        c.getFirestoreUsage('my-project', now: now),
        throwsA(isA<FirebaseRestException>()),
      );
    });

    test('databases', () async {
      var c = client({
        'read_ops_count': [_day(11, 29, 110)],
      });
      var usage = (await c.getFirestoreUsage('my-project', now: now))!;
      expect(paths.first, '/v1/projects/my-project/databases');
      expect(usage.databases.length, 1);
      expect(usage.databases.single.id, '(default)');
      expect(usage.databases.single.locationId, 'europe-west6');
      expect(usage.databases.single.type, 'FIRESTORE_NATIVE');
    });

    test('request: Pacific days, summed, one run per day length', () async {
      var c = client({
        'read_ops_count': [_day(11, 29, 110)],
      });
      await c.getFirestoreUsage('my-project', now: now);
      // 3 metrics x 2 runs: 1 November (25 hours) then the 28 other days.
      expect(requests.length, 6);
      for (var metric in [
        'read_ops_count',
        'write_ops_count',
        'delete_ops_count',
      ]) {
        var list = requests.where((r) => r.metric.endsWith('/$metric'));
        expect(list.length, 2, reason: metric);
        var first = list.first;
        var second = list.last;
        expect(first.metric, 'firestore.googleapis.com/document/$metric');
        expect(first.start, DateTime.utc(2026, 11, 1, 7));
        expect(first.end, DateTime.utc(2026, 11, 2, 8));
        expect(first.parameters['aggregation.alignmentPeriod'], '90000s');
        expect(second.start, DateTime.utc(2026, 11, 2, 8));
        // The next Pacific midnight.
        expect(second.end, DateTime.utc(2026, 11, 30, 8));
        expect(second.parameters['aggregation.alignmentPeriod'], '86400s');
        for (var r in list) {
          expect(r.parameters['aggregation.perSeriesAligner'], 'ALIGN_SUM');
          expect(r.parameters['aggregation.crossSeriesReducer'], 'REDUCE_SUM');
          var period = int.parse(
            r.parameters['aggregation.alignmentPeriod']!.replaceAll('s', ''),
          );
          expect(r.end.difference(r.start).inSeconds % period, 0);
        }
      }
    });

    test('request: a summer month is one run', () async {
      var c = client({});
      await c.getFirestoreUsage(
        'my-project',
        now: DateTime.utc(2026, 7, 15, 2),
      );
      // 02:00Z is 19:00 PDT on the 14th.
      expect(requests.length, 3);
      for (var r in requests) {
        expect(r.start, DateTime.utc(2026, 7, 1, 7));
        expect(r.end, DateTime.utc(2026, 7, 15, 7));
        expect(r.parameters['aggregation.alignmentPeriod'], '86400s');
      }
    });

    test('days, today, peak, month totals', () async {
      var c = client({
        'read_ops_count': [
          _day(11, 2, 400),
          _day(11, 25, 1921),
          _day(11, 28, 1916),
          _day(11, 29, 110),
        ],
        'write_ops_count': [
          _day(11, 28, 909),
          _day(11, 29, 15),
          _day(11, 3, 1),
        ],
        'delete_ops_count': [_day(11, 26, 705)],
      });
      var usage = (await c.getFirestoreUsage('my-project', now: now))!;
      // 1 to 29 November, every day, oldest first, zeros filled in.
      expect(usage.days.length, 29);
      expect(usage.days.first.day, '2026-11-01');
      expect(usage.days.last.day, '2026-11-29');
      expect(
        usage.days.map((d) => d.day).toSet().length,
        29,
        reason: 'no day twice',
      );
      var nov2 = usage.days.firstWhere((d) => d.day == '2026-11-02');
      expect((nov2.reads, nov2.writes, nov2.deletes), (400, 0, 0));
      var today = usage.today!;
      expect(today.day, '2026-11-29');
      expect((today.reads, today.writes, today.deletes), (110, 15, 0));
      expect(usage.peak7Days, (reads: 1921, writes: 909, deletes: 705));
      expect(usage.monthTotals, (
        reads: 400 + 1921 + 1916 + 110,
        writes: 1 + 909 + 15,
        deletes: 705,
      ));
      expect(usage.storageBytes, isNull);
    });

    test('the 7 days are the last 7 Pacific days, today included', () async {
      var c = client({
        // 22 November is the 8th day back: out of the 7 days.
        'read_ops_count': [
          _day(11, 22, 9000),
          _day(11, 23, 10),
          _day(11, 29, 20),
        ],
      });
      var usage = (await c.getFirestoreUsage('my-project', now: now))!;
      expect(usage.peak7Days.reads, 20);
      expect(usage.monthTotals.reads, 9030);
    });

    test('a new month keeps the last days of the previous one', () async {
      // 2026-12-02 10:00Z is 02:00 PST on 2 December.
      var c = client({
        'read_ops_count': [
          _day(11, 28, 5000),
          _day(11, 30, 7),
          (DateTime.utc(2026, 12, 1, 8), DateTime.utc(2026, 12, 2, 8), 30),
          (DateTime.utc(2026, 12, 2, 8), DateTime.utc(2026, 12, 3, 8), 4),
        ],
      });
      var usage = (await c.getFirestoreUsage(
        'my-project',
        now: DateTime.utc(2026, 12, 2, 10),
      ))!;
      // 26 November (7 days back: today and 6 before) to 2 December.
      expect(usage.days.first.day, '2026-11-26');
      expect(usage.days.last.day, '2026-12-02');
      expect(usage.days.length, 7);
      expect(usage.today!.reads, 4);
      expect(usage.peak7Days.reads, 5000);
      expect(usage.monthTotals.reads, 34);
    });

    test('around the March daylight saving change', () async {
      // 2026-03-10 20:00Z, 13:00 PDT: 7 days back, 4 March, is in PST.
      var c = client({
        'read_ops_count': [
          _day(3, 4, 1),
          _day(3, 7, 2),
          // 8 March has 23 hours.
          (DateTime.utc(2026, 3, 8, 8), DateTime.utc(2026, 3, 9, 7), 3),
          _day(3, 9, 4, summer: true),
          _day(3, 10, 5, summer: true),
        ],
      });
      var usage = (await c.getFirestoreUsage(
        'my-project',
        now: DateTime.utc(2026, 3, 10, 20),
      ))!;
      var runs = requests.where((r) => r.metric.endsWith('read_ops_count'));
      expect(
        runs.map((r) => r.parameters['aggregation.alignmentPeriod']).toList(),
        ['86400s', '82800s', '86400s'],
      );
      expect(usage.days.map((d) => d.day), [
        for (var i = 1; i <= 10; i++) '2026-03-${i.toString().padLeft(2, '0')}',
      ]);
      expect(usage.monthTotals.reads, 1 + 2 + 3 + 4 + 5);
      var day8 = usage.days.firstWhere((d) => d.day == '2026-03-08');
      expect(day8.reads, 3);
      expect(usage.today!.reads, 5);
      expect(usage.days.firstWhere((d) => d.day == '2026-03-09').reads, 4);
    });

    test('the (default) database apart from the others', () async {
      var c = client(
        {
          'read_ops_count': [_day(11, 29, 110), _day(11, 28, 1916)],
          'write_ops_count': [_day(11, 29, 15)],
        },
        databases: {
          'databases': [
            ..._databasesAnswer['databases']!,
            {
              'name': 'projects/my-project/databases/my-other',
              'locationId': 'eur3',
              'type': 'FIRESTORE_NATIVE',
            },
            {
              'name': 'projects/my-project/databases/my-quiet',
              'locationId': 'nam5',
              'type': 'DATASTORE_MODE',
            },
          ],
        },
        otherDatabases: {
          'my-other': {
            'read_ops_count': [_day(11, 29, 99999), _day(11, 2, 7)],
            'delete_ops_count': [_day(11, 29, 3)],
          },
          // Reporting operations but not listed (deleted since).
          'my-gone': {
            'write_ops_count': [_day(11, 3, 11)],
          },
        },
      );
      var usage = (await c.getFirestoreUsage('my-project', now: now))!;
      // The (default) numbers only: the free quotas.
      expect(usage.today!.reads, 110);
      expect(usage.peak7Days.reads, 1916);
      expect(usage.monthTotals.reads, 110 + 1916);
      expect(usage.monthTotals.deletes, 0);
      expect(usage.databases.map((d) => d.id), [
        '(default)',
        'my-other',
        'my-quiet',
      ]);
      // The others, listed ones first then the one only seen in Monitoring.
      expect(usage.otherDatabases.map((d) => d.database.id), [
        'my-other',
        'my-quiet',
        'my-gone',
      ]);
      var other = usage.otherDatabases.first;
      expect(other.database.locationId, 'eur3');
      expect(other.days.length, usage.days.length);
      expect(other.days.last.day, '2026-11-29');
      expect(other.days.last.reads, 99999);
      expect(other.days.last.deletes, 3);
      expect(other.monthTotals, (reads: 99999 + 7, writes: 0, deletes: 3));
      var quiet = usage.otherDatabases[1];
      expect(quiet.database.locationId, 'nam5');
      expect(quiet.monthTotals, (reads: 0, writes: 0, deletes: 0));
      var gone = usage.otherDatabases.last;
      expect(gone.database.locationId, isNull);
      expect(gone.monthTotals.writes, 11);
      // Every request is grouped by database.
      for (var request in requests) {
        expect(
          request.parameters['aggregation.groupByFields'],
          'resource.label.database_id',
        );
      }
    });

    test('storage per database', () async {
      var c = client(
        {},
        databases: {
          'databases': [
            ..._databasesAnswer['databases']!,
            {'name': 'projects/my-project/databases/my-other'},
          ],
        },
        storage: {
          firestoreStorageMetricTypes[0]: 300000000,
          firestoreStorageMetricTypes[1]: 5,
        },
        otherStorage: {
          'my-other': {firestoreStorageMetricTypes[0]: 42},
        },
      );
      var usage = (await c.getFirestoreUsage('my-project', now: now))!;
      expect(usage.storageBytes, 300000005);
      expect(usage.otherDatabases.single.storageBytes, 42);
    });

    test('storage not readable', () async {
      var c = client({}, storageDenied: true);
      var usage = (await c.getFirestoreUsage('my-project', now: now))!;
      expect(usage.storageBytes, isNull);
      expect(usage.days.length, 29);
    });

    test('Cloud Monitoring API disabled is not "Firestore not used"', () async {
      var c = client({}, monitoringDisabled: true);
      await expectLater(
        c.getFirestoreUsage('my-project', now: now),
        throwsA(
          isA<StateError>()
              .having(
                (e) => e.message,
                'message',
                contains('Cloud Monitoring API not enabled'),
              )
              .having((e) => isGoogleServiceDisabled(e), 'matched', isFalse),
        ),
      );
    });

    test('free quotas', () {
      expect(firestoreFreeDailyReads, 50000);
      expect(firestoreFreeDailyWrites, 20000);
      expect(firestoreFreeDailyDeletes, 20000);
      expect(firestoreFreeStorageBytes, 1073741824);
    });

    test('json round trip', () async {
      var c = client(
        {
          'read_ops_count': [_day(11, 29, 110)],
          'write_ops_count': [_day(11, 28, 3)],
        },
        databases: {
          'databases': [
            ..._databasesAnswer['databases']!,
            {
              'name': 'projects/my-project/databases/my-other',
              'locationId': 'eur3',
            },
          ],
        },
        otherDatabases: {
          'my-other': {
            'read_ops_count': [_day(11, 27, 8)],
          },
        },
        storage: {firestoreStorageMetricTypes[0]: 42},
        otherStorage: {
          'my-other': {firestoreStorageMetricTypes[0]: 7},
        },
      );
      var usage = (await c.getFirestoreUsage('my-project', now: now))!;
      var json = jsonDecode(jsonEncode(usage.toJson())) as Map;
      var copy = FirestoreUsage.fromJson(json.cast<String, Object?>());
      expect(copy.toJson(), usage.toJson());
      expect(copy.databases.first.id, '(default)');
      expect(copy.days.length, usage.days.length);
      expect(copy.today!.reads, 110);
      expect(copy.monthTotals, usage.monthTotals);
      expect(copy.storageBytes, 42);
      expect(copy.otherDatabases.single.database.id, 'my-other');
      expect(copy.otherDatabases.single.database.locationId, 'eur3');
      expect(copy.otherDatabases.single.storageBytes, 7);
      expect(copy.otherDatabases.single.monthTotals.reads, 8);
      // Null fields are kept null.
      var bare = FirestoreUsage.fromJson(
        FirestoreUsage(
          databases: [FirestoreDatabaseInfo(id: '(default)')],
          days: [],
        ).toJson(),
      );
      expect(bare.databases.single.locationId, isNull);
      expect(bare.storageBytes, isNull);
      expect(bare.otherDatabases, isEmpty);
      expect(bare.today, isNull);
      expect(bare.peak7Days, (reads: 0, writes: 0, deletes: 0));
    });
  });

  group('isGoogleServiceDisabled', () {
    test('403 service disabled', () {
      expect(
        isGoogleServiceDisabled(
          FirebaseRestException(403, 'x SERVICE_DISABLED y'),
        ),
        isTrue,
      );
      expect(
        isGoogleServiceDisabled(
          FirebaseRestException(
            403,
            'Cloud Monitoring API has not been used in project 1 before',
          ),
        ),
        isTrue,
      );
    });
    test('others', () {
      expect(
        isGoogleServiceDisabled(FirebaseRestException(403, 'denied')),
        isFalse,
      );
      expect(
        isGoogleServiceDisabled(
          FirebaseRestException(500, 'has not been used in project'),
        ),
        isFalse,
      );
      expect(isGoogleServiceDisabled(StateError('SERVICE_DISABLED')), isFalse);
    });
  });
}
