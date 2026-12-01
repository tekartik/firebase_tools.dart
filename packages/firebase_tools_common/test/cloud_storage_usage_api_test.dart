import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';
import 'package:test/test.dart';

const _byteSecondsMetric =
    'storage.googleapis.com/storage/v2/total_byte_seconds';
const _requestCountMetric = 'storage.googleapis.com/api/request_count';
const _sentBytesMetric = 'storage.googleapis.com/network/sent_bytes_count';
const _totalBytesMetric = 'storage.googleapis.com/storage/total_bytes';

const _gib = 1024 * 1024 * 1024;

/// A series of the `gcs_bucket` resource (recorded shape, anonymised).
Map<String, Object?> _series(
  String metricType,
  String bucket,
  String location,
  Map<String, String> metricLabels,
  List<Map<String, Object?>> points, {
  String valueType = 'INT64',
}) => {
  'metric': {'type': metricType, 'labels': metricLabels},
  'resource': {
    'type': 'gcs_bucket',
    'labels': {
      'bucket_name': bucket,
      'location': location,
      'project_id': 'my-project',
    },
  },
  'metricKind': 'GAUGE',
  'valueType': valueType,
  'points': points,
};

Map<String, Object?> _intPoint(
  int value, {
  String end = '2026-11-02T19:00:00Z',
}) => {
  'interval': {'startTime': end, 'endTime': end},
  'value': {'int64Value': '$value'},
};

Map<String, Object?> _doublePoint(num value, String end) => {
  'interval': {'startTime': end, 'endTime': end},
  'value': {'doubleValue': value},
};

/// 36 hourly means (newest first, as Monitoring answers) of a constant
/// [bytes] size: each point is the value of a day, [bytes] x 86400.
List<Map<String, Object?>> _hourlyMeans(num bytes, {int count = 36}) => [
  for (var i = count; i > 0; i--)
    _doublePoint(
      bytes * 86400,
      DateTime.utc(2026, 11, 1, 7).add(Duration(hours: i)).toIso8601String(),
    ),
];

Map<String, Object?> _byteSeconds(
  String bucket,
  String location,
  String storageClass,
  String type,
  num bytes,
) => _series(
  _byteSecondsMetric,
  bucket,
  location,
  {'storage_class': storageClass, 'type': type},
  _hourlyMeans(bytes),
  valueType: 'DOUBLE',
);

Map<String, Object?> _requests(
  String bucket,
  String method,
  String responseCode,
  List<int> counts, {
  String location = 'eu',
}) => _series(
  _requestCountMetric,
  bucket,
  location,
  {'method': method, 'response_code': responseCode},
  [for (var count in counts) _intPoint(count)],
);

Map<String, Object?> _sent(
  String bucket,
  String method,
  int bytes, {
  String location = 'eu',
  String responseCode = 'OK',
}) => _series(
  _sentBytesMetric,
  bucket,
  location,
  {'method': method, 'response_code': responseCode},
  [_intPoint(bytes)],
);

Map<String, Object?> _size(
  String bucket,
  String storageClass,
  List<int> newestFirst, {
  String location = 'eu',
}) => _series(
  _totalBytesMetric,
  bucket,
  location,
  {'storage_class': storageClass},
  [for (var value in newestFirst) _intPoint(value)],
);

class _Request {
  final String metric;
  final Map<String, String> parameters;
  _Request(this.metric, this.parameters);
  DateTime get start => DateTime.parse(parameters['interval.startTime']!);
  DateTime get end => DateTime.parse(parameters['interval.endTime']!);
}

void main() {
  late List<_Request> requests;

  /// A client answering the series of [series] per metric type, [pageSize]
  /// series per page when given, the [failure] answer for every request when given.
  FirebaseManagerClient client(
    Map<String, List<Map<String, Object?>>> series, {
    int? pageSize,
    http.Response? failure,
  }) {
    requests = [];
    return FirebaseManagerClient(
      tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
      client: MockClient((request) async {
        if (failure != null) {
          return failure;
        }
        var parameters = request.url.queryParameters;
        var metric = parameters['filter']!.split('"')[1];
        requests.add(_Request(metric, parameters));
        var all = series[metric] ?? const <Map<String, Object?>>[];
        var offset = int.tryParse(parameters['pageToken'] ?? '') ?? 0;
        var end = pageSize == null
            ? all.length
            : (offset + pageSize).clamp(0, all.length);
        return http.Response(
          jsonEncode({
            if (all.isNotEmpty) 'timeSeries': all.sublist(offset, end),
            if (end < all.length) 'nextPageToken': '$end',
            'unit': '1',
          }),
          200,
        );
      }),
    );
  }

  group('cloudStorageOperationClass', () {
    test('class A', () {
      for (var method in [
        'WriteObject',
        'ListObjects',
        'ComposeObject',
        'SetIamPolicy',
      ]) {
        expect(
          cloudStorageOperationClass(method),
          CloudStorageOperationClass.a,
          reason: method,
        );
      }
    });
    test('class B', () {
      for (var method in [
        'ReadObject',
        'GetObjectMetadata',
        'GetIamPolicy',
        'GetBucketMetadata',
        'GetBucketStorageLayout',
      ]) {
        expect(
          cloudStorageOperationClass(method),
          CloudStorageOperationClass.b,
          reason: method,
        );
      }
    });
    test('free', () {
      expect(
        cloudStorageOperationClass('DeleteObject'),
        CloudStorageOperationClass.free,
      );
    });
    test('unknown is class A', () {
      expect(
        cloudStorageOperationClass('SomethingNew'),
        CloudStorageOperationClass.a,
      );
    });
  });

  group('bucket names', () {
    test('Google managed', () {
      for (var name in [
        'gcf-sources-123-europe-west1',
        'gcf-v2-sources-123-europe-west1',
        'gcf-v2-uploads-123-europe-west1',
        'firebase-functions-src-123',
        'eu.artifacts.my-project.appspot.com',
        'us.artifacts.my-project.appspot.com',
        'artifacts.my-project.appspot.com',
        'my-project_cloudbuild',
        '123-global-cloudbuild-logs',
        'staging.my-project.appspot.com',
        'run-sources-my-project-europe-west1',
      ]) {
        expect(isGoogleManagedBucket(name, 'my-project'), isTrue, reason: name);
      }
      for (var name in [
        'my-bucket',
        'my-project.appspot.com',
        'my-project.firebasestorage.app',
        // Another project's.
        'eu.artifacts.other-project.appspot.com',
        'staging.other-project.appspot.com',
        'my-gcf-sources-123',
        'my-run-sources-123',
      ]) {
        expect(
          isGoogleManagedBucket(name, 'my-project'),
          isFalse,
          reason: name,
        );
      }
    });
    test('the sources of the Cloud Run source deploys', () {
      // `gcloud run deploy --source` uploads to `run-sources-<project>-<region>`.
      expect(
        isGoogleManagedBucket(
          'run-sources-my-project-us-central1',
          'my-project',
        ),
        isTrue,
      );
      // Only at the start.
      expect(
        isGoogleManagedBucket('backup-run-sources-my-project', 'my-project'),
        isFalse,
      );
    });
    test('the project id is not a pattern', () {
      expect(
        isGoogleManagedBucket('artifacts.myxproject.appspot.com', 'my.project'),
        isFalse,
      );
    });
    test('Firebase Storage', () {
      expect(
        isFirebaseStorageBucket('my-project.appspot.com', 'my-project'),
        isTrue,
      );
      expect(
        isFirebaseStorageBucket('my-project.firebasestorage.app', 'my-project'),
        isTrue,
      );
      expect(isFirebaseStorageBucket('my-bucket', 'my-project'), isFalse);
      expect(
        isFirebaseStorageBucket('staging.my-project.appspot.com', 'my-project'),
        isFalse,
      );
      expect(
        isFirebaseStorageBucket('other-project.appspot.com', 'my-project'),
        isFalse,
      );
    });
  });

  group('getCloudStorageUsage', () {
    // 2026-11-02 12:30 PDT: 36 hours and 30 minutes into the Pacific month,
    // which starts on 2026-11-01 00:00 PDT (07:00 UTC).
    var now = DateTime.utc(2026, 11, 2, 19, 30);
    var monthStart = DateTime.utc(2026, 11, 1, 7);

    test('no series', () async {
      var c = client({});
      expect(await c.getCloudStorageUsage('my-project', now: now), isEmpty);
    });

    test('Monitoring API disabled: a StateError, not an empty list', () async {
      var c = client(
        {},
        failure: http.Response(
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
        ),
      );
      // The usage cannot be read, which is not "not used": the message of
      // the Firestore and Cloud Run readers.
      await expectLater(
        c.getCloudStorageUsage('my-project', now: now),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            allOf(
              startsWith('Cloud Monitoring API not enabled: '),
              contains('Cloud Monitoring API has not been used'),
            ),
          ),
        ),
      );
    });

    test('another 403 is an error', () async {
      var c = client(
        {},
        failure: http.Response(
          '{"error":{"message":"Permission denied"}}',
          403,
        ),
      );
      await expectLater(
        c.getCloudStorageUsage('my-project', now: now),
        throwsA(isA<FirebaseRestException>()),
      );
    });

    test('storage: hourly means / 24, never the raw points', () async {
      var c = client({
        _byteSecondsMetric: [
          _byteSeconds(
            'my-bucket',
            'eu',
            'MULTI_REGIONAL',
            'live-object',
            _gib,
          ),
          _byteSeconds(
            'my-bucket',
            'eu',
            'MULTI_REGIONAL',
            'noncurrent-object',
            2 * _gib,
          ),
          _byteSeconds(
            'my-bucket',
            'eu',
            'STANDARD',
            'soft-deleted-object',
            _gib / 2,
          ),
          _byteSeconds('my-bucket', 'eu', 'NEARLINE', 'live-object', _gib),
        ],
      });
      var buckets = await c.getCloudStorageUsage('my-project', now: now);
      expect(buckets, hasLength(1));
      var bucket = buckets.single;
      expect(bucket.name, 'my-bucket');
      expect(bucket.location, 'eu');
      // A constant 1 GiB over 36 hours is 1.5 GiB days (1.5 * 86400 GiB
      // seconds) of the 2787004278374400 byte seconds of a GiB month (about
      // 1.5 / 30); the multi-regional class and the three types are standard
      // storage.
      var gibMonth = 1.5 * 86400 * _gib / 2787004278374400;
      expect(gibMonth, closeTo(1.5 / 30, 1e-3));
      expect(bucket.gibMonths.keys.toSet(), {'STANDARD', 'NEARLINE'});
      expect(bucket.gibMonths['STANDARD'], closeTo(3.5 * gibMonth, 1e-9));
      expect(bucket.gibMonths['NEARLINE'], closeTo(gibMonth, 1e-9));
      expect(bucket.classAOperations, 0);
      expect(bucket.classBOperations, 0);
      expect(bucket.sentBytes, 0);
      expect(bucket.sizeBytes, isNull);

      var request = requests.firstWhere((r) => r.metric == _byteSecondsMetric);
      expect(request.parameters['aggregation.alignmentPeriod'], '3600s');
      expect(request.parameters['aggregation.perSeriesAligner'], 'ALIGN_MEAN');
      expect(request.start, monthStart);
      // The buckets are aligned on the end: a whole number of hours.
      expect(request.end, monthStart.add(const Duration(hours: 36)));
    });

    test('a bucket emptied mid-month keeps its GiB months', () async {
      // The 36 hours read: one bucket holds 1 GiB all along, the other one
      // held 2 GiB for the first 18 hours, then was emptied (its series
      // stops halfway, no point after).
      var c = client({
        _byteSecondsMetric: [
          _byteSeconds('my-bucket', 'eu', 'STANDARD', 'live-object', _gib),
          _series(
            _byteSecondsMetric,
            'my-emptied-bucket',
            'eu',
            {'storage_class': 'STANDARD', 'type': 'live-object'},
            _hourlyMeans(2 * _gib, count: 18),
            valueType: 'DOUBLE',
          ),
        ],
      });
      var buckets = await c.getCloudStorageUsage('my-project', now: now);
      expect(buckets.map((bucket) => bucket.name), [
        'my-bucket',
        'my-emptied-bucket',
      ]);
      // 1 GiB over 36 hours: 1.5 GiB days; 2 GiB over 18 hours: the same,
      // the hours it held data, not spread over the 36 hours.
      var gibMonths = 1.5 * 86400 * _gib / 2787004278374400;
      expect(buckets.first.gibMonths['STANDARD'], closeTo(gibMonths, 1e-9));
      expect(buckets.last.gibMonths['STANDARD'], closeTo(gibMonths, 1e-9));
      expect(buckets.last.sizeBytes, isNull);
    });

    test('storage: the first hour of the month has no hourly mean', () async {
      var c = client({
        _totalBytesMetric: [
          _size('my-bucket', 'STANDARD', [1000]),
        ],
      });
      var buckets = await c.getCloudStorageUsage(
        'my-project',
        now: monthStart.add(const Duration(minutes: 30)),
      );
      expect(buckets.single.gibMonths, isEmpty);
      expect(buckets.single.sizeBytes, 1000);
      expect(requests.where((r) => r.metric == _byteSecondsMetric), isEmpty);
    });

    test('operations summed over the series, only the OK ones', () async {
      var c = client({
        _requestCountMetric: [
          _requests('my-bucket', 'WriteObject', 'OK', [10]),
          // Failed requests are not charged.
          _requests('my-bucket', 'WriteObject', 'NOT_FOUND', [2]),
          _requests('my-bucket', 'WriteObject', 'INVALID_ARGUMENT', [4]),
          _requests('my-bucket', 'WriteObject', 'OK', [1], location: 'eu'),
          // Several points: summed too.
          _requests('my-bucket', 'ListObjects', 'OK', [3, 2]),
          _requests('my-bucket', 'ReadObject', 'OK', [100]),
          _requests('my-bucket', 'GetObjectMetadata', 'OK', [20]),
          _requests('my-bucket', 'DeleteObject', 'OK', [7]),
          _requests('my-bucket', 'SomethingNew', 'OK', [3]),
          _requests('my-bucket', 'SomethingNew', 'NOT_FOUND', [1]),
          // An unknown method is listed whatever its code.
          _requests('my-bucket', 'OtherNew', 'NOT_FOUND', [9]),
        ],
      });
      var bucket = (await c.getCloudStorageUsage(
        'my-project',
        now: now,
      )).single;
      expect(bucket.classAOperations, 10 + 1 + 5 + 3);
      expect(bucket.classBOperations, 120);
      expect(bucket.unknownMethods, ['OtherNew', 'SomethingNew']);

      var request = requests.firstWhere((r) => r.metric == _requestCountMetric);
      expect(request.parameters['aggregation.perSeriesAligner'], 'ALIGN_SUM');
      expect(request.start, monthStart);
      expect(request.end, now);
      expect(
        request.parameters['aggregation.alignmentPeriod'],
        '${now.difference(monthStart).inSeconds}s',
      );
    });

    test('failed requests: not counted, their sent bytes are', () async {
      var c = client({
        _requestCountMetric: [
          _requests('my-bucket', 'GetObjectMetadata', 'NOT_FOUND', [30]),
          _requests('my-bucket', 'ReadObject', 'OUT_OF_RANGE', [40]),
        ],
        _sentBytesMetric: [
          _sent(
            'my-bucket',
            'GetObjectMetadata',
            300,
            responseCode: 'NOT_FOUND',
          ),
          _sent('my-bucket', 'ReadObject', 4000, responseCode: 'OUT_OF_RANGE'),
          _sent('my-bucket', 'ReadObject', 50000),
        ],
      });
      var bucket = (await c.getCloudStorageUsage(
        'my-project',
        now: now,
      )).single;
      expect(bucket.classAOperations, 0);
      expect(bucket.classBOperations, 0);
      expect(bucket.unknownMethods, isEmpty);
      expect(bucket.sentBytes, 54300);
    });

    test('sent bytes and size', () async {
      var c = client({
        _sentBytesMetric: [
          _sent('my-bucket', 'ReadObject', 5000000000),
          _sent('my-bucket', 'GetObjectMetadata', 234),
        ],
        _totalBytesMetric: [
          // Newest point first.
          _size('my-bucket', 'STANDARD', [1000, 900]),
          _size('my-bucket', 'NEARLINE', [500]),
        ],
      });
      var bucket = (await c.getCloudStorageUsage(
        'my-project',
        now: now,
      )).single;
      expect(bucket.sentBytes, 5000000234);
      expect(bucket.sizeBytes, 1500);
      var request = requests.firstWhere((r) => r.metric == _sentBytesMetric);
      expect(request.parameters['aggregation.perSeriesAligner'], 'ALIGN_SUM');
      expect(request.start, monthStart);
      expect(request.end, now);
      expect(
        requests
            .firstWhere((r) => r.metric == _totalBytesMetric)
            .parameters['aggregation.perSeriesAligner'],
        'ALIGN_MAX',
      );
    });

    test('a bucket only in request_count, sorted by name', () async {
      var c = client({
        _byteSecondsMetric: [
          _byteSeconds('my-bucket', 'EU', 'STANDARD', 'live-object', _gib),
        ],
        _requestCountMetric: [
          _requests('gcf-sources-123-europe-west1', 'WriteObject', 'OK', [
            1,
          ], location: 'europe-west1'),
        ],
      });
      var buckets = await c.getCloudStorageUsage('my-project', now: now);
      expect(buckets.map((b) => b.name), [
        'gcf-sources-123-europe-west1',
        'my-bucket',
      ]);
      var only = buckets.first;
      expect(only.location, 'europe-west1');
      expect(only.gibMonths, isEmpty);
      expect(only.classAOperations, 1);
      expect(only.sizeBytes, isNull);
      // Lower case.
      expect(buckets.last.location, 'eu');
    });

    test('buckets of every metric, several pages', () async {
      var c = client({
        _requestCountMetric: [
          for (var i = 0; i < 5; i++)
            _requests('bucket-$i', 'ReadObject', 'OK', [i + 1]),
        ],
      }, pageSize: 2);
      var buckets = await c.getCloudStorageUsage('my-project', now: now);
      expect(buckets.map((b) => b.name), [
        for (var i = 0; i < 5; i++) 'bucket-$i',
      ]);
      expect(buckets.map((b) => b.classBOperations), [1, 2, 3, 4, 5]);
    });
  });

  group('CloudStorageBucketUsage', () {
    test('json round trip', () {
      var usage = CloudStorageBucketUsage(
        name: 'my-bucket',
        location: 'eu',
        gibMonths: {'STANDARD': 0.175, 'NEARLINE': 0.05},
        classAOperations: 20,
        classBOperations: 120,
        unknownMethods: ['SomethingNew'],
        sentBytes: 5000000234,
        sizeBytes: 1500,
      );
      var json = jsonDecode(jsonEncode(usage.toJson())) as Map<String, Object?>;
      var copy = CloudStorageBucketUsage.fromJson(json);
      expect(copy.toJson(), usage.toJson());
      expect(copy.name, 'my-bucket');
      expect(copy.location, 'eu');
      expect(copy.gibMonths, {'STANDARD': 0.175, 'NEARLINE': 0.05});
      expect(copy.classAOperations, 20);
      expect(copy.classBOperations, 120);
      expect(copy.unknownMethods, ['SomethingNew']);
      expect(copy.sentBytes, 5000000234);
      expect(copy.sizeBytes, 1500);
    });

    test('json round trip, defaults', () {
      var usage = CloudStorageBucketUsage(name: 'my-bucket', location: '');
      var copy = CloudStorageBucketUsage.fromJson(
        jsonDecode(jsonEncode(usage.toJson())) as Map<String, Object?>,
      );
      expect(copy.gibMonths, isEmpty);
      expect(copy.classAOperations, 0);
      expect(copy.unknownMethods, isEmpty);
      expect(copy.sentBytes, 0);
      expect(copy.sizeBytes, isNull);
    });
  });
}
