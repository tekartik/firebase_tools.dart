import 'firebase_manager_client.dart';
import 'firebase_usage_api.dart';
import 'usage_time.dart';

/// Cloud Monitoring metric type of the storage of a bucket in byte seconds
/// (`gcs_bucket` resource, labels `bucket_name` and `location`; metric
/// labels `storage_class` and `type`).
const _byteSecondsMetricType =
    'storage.googleapis.com/storage/v2/total_byte_seconds';

/// Number of requests per bucket, `method` and `response_code`.
const _requestCountMetricType = 'storage.googleapis.com/api/request_count';

/// Bytes sent per bucket, `method` and `response_code`.
const _sentBytesMetricType = 'storage.googleapis.com/network/sent_bytes_count';

/// Byte seconds of one GiB month, the conversion of the Catalog's `GiBy.mo`
/// unit (2^30 bytes for 2595600 seconds, 721 hours: a little over a 30 day
/// month).
const cloudStorageByteSecondsPerGibMonth = 2787004278374400;

const _secondsPerHour = 3600;

/// The class of a Cloud Storage operation for the pricing.
enum CloudStorageOperationClass {
  /// Class A: the dearer ones (writes, lists, composes, copies, rewrites,
  /// updates, policy sets).
  a,

  /// Class B: the reads and the gets.
  b,

  /// Not charged (the deletes).
  free,
}

/// The class of each method label of the `api/request_count` metric the
/// class is known for (the names Cloud Monitoring reports, which are the
/// gRPC ones).
const _operationClasses = <String, CloudStorageOperationClass>{
  // Class A.
  'WriteObject': CloudStorageOperationClass.a,
  'BidiWriteObject': CloudStorageOperationClass.a,
  'StartResumableWrite': CloudStorageOperationClass.a,
  'ListObjects': CloudStorageOperationClass.a,
  'ComposeObject': CloudStorageOperationClass.a,
  'RewriteObject': CloudStorageOperationClass.a,
  'CopyObject': CloudStorageOperationClass.a,
  'MoveObject': CloudStorageOperationClass.a,
  'RestoreObject': CloudStorageOperationClass.a,
  'UpdateObject': CloudStorageOperationClass.a,
  'PatchObject': CloudStorageOperationClass.a,
  'UpdateObjectMetadata': CloudStorageOperationClass.a,
  'SetIamPolicy': CloudStorageOperationClass.a,
  'ListBuckets': CloudStorageOperationClass.a,
  'CreateBucket': CloudStorageOperationClass.a,
  'InsertBucket': CloudStorageOperationClass.a,
  'UpdateBucket': CloudStorageOperationClass.a,
  'PatchBucket': CloudStorageOperationClass.a,
  'LockBucketRetentionPolicy': CloudStorageOperationClass.a,
  'CreateNotificationConfig': CloudStorageOperationClass.a,
  'DeleteNotificationConfig': CloudStorageOperationClass.a,
  'CreateHmacKey': CloudStorageOperationClass.a,
  'ListHmacKeys': CloudStorageOperationClass.a,
  'UpdateHmacKey': CloudStorageOperationClass.a,
  'ListFolders': CloudStorageOperationClass.a,
  'CreateFolder': CloudStorageOperationClass.a,
  'RenameFolder': CloudStorageOperationClass.a,
  // Class B.
  'ReadObject': CloudStorageOperationClass.b,
  'GetObject': CloudStorageOperationClass.b,
  'GetObjectMetadata': CloudStorageOperationClass.b,
  'GetBucket': CloudStorageOperationClass.b,
  'GetBucketMetadata': CloudStorageOperationClass.b,
  'GetBucketStorageLayout': CloudStorageOperationClass.b,
  'GetIamPolicy': CloudStorageOperationClass.b,
  'TestIamPermissions': CloudStorageOperationClass.b,
  'GetNotificationConfig': CloudStorageOperationClass.b,
  'ListNotificationConfigs': CloudStorageOperationClass.b,
  'GetHmacKey': CloudStorageOperationClass.b,
  'GetFolder': CloudStorageOperationClass.b,
  // Free.
  'DeleteObject': CloudStorageOperationClass.free,
  'DeleteBucket': CloudStorageOperationClass.free,
  'DeleteHmacKey': CloudStorageOperationClass.free,
  'DeleteFolder': CloudStorageOperationClass.free,
};

/// The class of the operation [method] (the `method` label of the
/// `storage.googleapis.com/api/request_count` metric: `WriteObject`,
/// `ReadObject`, `DeleteObject`...) for the Cloud Storage pricing; an unknown
/// method is [CloudStorageOperationClass.a], the dearer one.
///
/// What Google's "Cloud Storage operations" table (the pricing page,
/// `cloud.google.com/storage/pricing`, read 2026-11-30) says, JSON API and
/// gRPC rows (the XML API one maps the same way: `PUT`, `POST`, `GET
/// Service` and `GET Bucket` when listing are class A, `GET Bucket` for a
/// configuration, `GET Object` and `HEAD` class B, `DELETE` free):
///
/// * class A: `storage.*.insert`, `storage.*.patch`, `storage.*.update`,
///   `storage.*.setIamPolicy`, `storage.buckets.list`,
///   `storage.objects.copy`, `storage.objects.list`, `storage.objects.move`,
///   `storage.objects.compose`, `storage.objects.restore`,
///   `storage.objects.rewrite`, `storage.objects.watchAll`,
///   `storage.buckets.lockRetentionPolicy`, `storage.notifications.delete`,
///   `storage.projects.hmacKeys.create` and `.list`,
///   `storage.*AccessControls.delete`, `storage.folders.list` and
///   `.rename`;
/// * class B: `storage.*.get`, `storage.*.getIamPolicy`,
///   `storage.*.testIamPermissions`, `storage.*AccessControls.list`,
///   `storage.notifications.list`, each object change notification and
///   `storage.buckets.getStorageLayout`;
/// * free: `storage.channels.stop`, `storage.buckets.delete`,
///   `storage.objects.delete`, `storage.projects.hmacKeys.delete` and
///   `storage.folders.delete`.
///
/// A rewrite or a resumable upload of one object is billed as a single class
/// A operation even when it takes several requests. The methods of the
/// metric are the gRPC names (`WriteObject` is `objects.insert`,
/// `GetObjectMetadata` is `objects.get`, `ReadObject` is the download):
/// those the table maps with certainty are listed here, the others
/// (`QueryWriteStatus`, `CancelResumableWrite`, `GetServiceAccount`...) are
/// unknown, so class A and named in
/// [CloudStorageBucketUsage.unknownMethods].
///
/// Failed requests: "Generally, you are not charged for operations that
/// return 307, 4xx, or 5xx responses", the exception being the 404 answers of
/// a bucket with a website configuration whose `NotFoundPage` is a public
/// object. [FirebaseManagerClientCloudStorageExt.getCloudStorageUsage]
/// therefore counts the operations of the `OK` response code only (the
/// label holds gRPC canonical code names: `OK`, `NOT_FOUND`, `OUT_OF_RANGE`,
/// `UNAUTHENTICATED`, `INVALID_ARGUMENT`...); the rare charged 404 of a
/// website bucket is not counted.
CloudStorageOperationClass cloudStorageOperationClass(String method) =>
    _operationClasses[method] ?? CloudStorageOperationClass.a;

/// True when [bucketName] is a bucket Google creates and uses for the
/// products of [projectId] (the sources and uploads of the Cloud Functions,
/// the sources of the Cloud Run source deploys, the Container Registry
/// images, Cloud Build, App Engine staging): its data goes to Google
/// services, inside Google, so its data sent is not priced as downloads.
///
/// The names matched: `gcf-sources-`, `gcf-uploads-`, `gcf-v2-sources-`,
/// `gcf-v2-uploads-`, `firebase-functions-src-` and `run-sources-` at the
/// start, `artifacts.<projectId>.appspot.com` at the end (any region
/// prefix), `_cloudbuild` and `-cloudbuild-logs` at the end, and
/// `staging.<projectId>.appspot.com`.
///
/// [bucketName] is a bucket id (`gcf-sources-123-europe-west1`), [projectId]
/// the project id (`my-project`).
bool isGoogleManagedBucket(String bucketName, String projectId) {
  var project = RegExp.escape(projectId);
  return RegExp(r'^gcf-(v2-)?(sources|uploads)-').hasMatch(bucketName) ||
      bucketName.startsWith('firebase-functions-src-') ||
      // The sources of `gcloud run deploy --source`.
      bucketName.startsWith('run-sources-') ||
      RegExp('artifacts\\.$project\\.appspot\\.com\$').hasMatch(bucketName) ||
      bucketName.endsWith('_cloudbuild') ||
      bucketName.endsWith('-cloudbuild-logs') ||
      bucketName == 'staging.$projectId.appspot.com';
}

/// True when [bucketName] is the default Firebase Storage bucket of
/// [projectId]: `<projectId>.appspot.com` or `<projectId>.firebasestorage.app`.
bool isFirebaseStorageBucket(String bucketName, String projectId) =>
    bucketName == '$projectId.appspot.com' ||
    bucketName == '$projectId.firebasestorage.app';

/// The type of a Cloud Storage bucket location, which picks its prices.
enum CloudStorageLocationType {
  /// A single region (`europe-west6`, `us-central1`).
  region,

  /// A predefined dual-region (`eur4`, `nam4`, `asia1`).
  dualRegion,

  /// A multi-region (`eu`, `us`, `asia`).
  multiRegion,
}

/// The multi-region bucket locations.
const _multiRegionLocations = {'eu', 'us', 'asia'};

/// The type of the bucket location [location] (lower case, as
/// [CloudStorageBucketUsage.location]): a single region holds a `-`
/// (`europe-west6`), the multi-regions are `eu`, `us` and `asia`, any other
/// is a predefined dual-region (`eur4`, `nam4`).
///
/// Null for an empty location (not reported): no price can be picked.
CloudStorageLocationType? cloudStorageLocationType(String location) {
  if (location.isEmpty) {
    return null;
  }
  if (location.contains('-')) {
    return CloudStorageLocationType.region;
  }
  return _multiRegionLocations.contains(location)
      ? CloudStorageLocationType.multiRegion
      : CloudStorageLocationType.dualRegion;
}

/// The usage of a Cloud Storage bucket this Pacific month to date.
class CloudStorageBucketUsage {
  /// Bucket id (`my-project.appspot.com`).
  final String name;

  /// Location of the bucket in lower case (`eu`, `us`, `asia`, `europe-west6`,
  /// `eur4`), empty when not reported.
  final String location;

  /// GiB months used so far this month (the byte seconds over a 30 day
  /// month of GiB), by storage class: `STANDARD`, `NEARLINE`, `COLDLINE`,
  /// `ARCHIVE` (the `REGIONAL` and `MULTI_REGIONAL` legacy classes are
  /// `STANDARD`). The live, noncurrent and soft deleted objects are all
  /// billed and all counted. A class without storage is absent.
  final Map<String, double> gibMonths;

  /// Class A operations (writes, lists...) this month, the unknown methods
  /// included; only the requests answered `OK` (failed ones are generally not
  /// charged).
  final int classAOperations;

  /// Class B operations (reads, gets...) this month, only the requests
  /// answered `OK`.
  final int classBOperations;

  /// The methods counted as class A for lack of knowing their class, sorted,
  /// whatever the response code they were seen with.
  final List<String> unknownMethods;

  /// Bytes sent this month, wherever they went (the metric does not tell).
  final int sentBytes;

  /// Latest size of the bucket in bytes (all its storage classes), null when
  /// not reported.
  final int? sizeBytes;

  /// A bucket usage.
  CloudStorageBucketUsage({
    required this.name,
    required this.location,
    Map<String, double>? gibMonths,
    this.classAOperations = 0,
    this.classBOperations = 0,
    List<String>? unknownMethods,
    this.sentBytes = 0,
    this.sizeBytes,
  }) : gibMonths = gibMonths ?? const {},
       unknownMethods = unknownMethods ?? const [];

  /// From [toJson].
  factory CloudStorageBucketUsage.fromJson(Map<String, Object?> json) =>
      CloudStorageBucketUsage(
        name: json['name'] as String,
        location: json['location'] as String? ?? '',
        gibMonths: {
          for (var entry in ((json['gibMonths'] as Map?) ?? const {}).entries)
            entry.key as String: (entry.value as num).toDouble(),
        },
        classAOperations: (json['classAOperations'] as num?)?.toInt() ?? 0,
        classBOperations: (json['classBOperations'] as num?)?.toInt() ?? 0,
        unknownMethods: [
          for (var method in (json['unknownMethods'] as List?) ?? const [])
            method as String,
        ],
        sentBytes: (json['sentBytes'] as num?)?.toInt() ?? 0,
        sizeBytes: (json['sizeBytes'] as num?)?.toInt(),
      );

  /// A json map, to cache the usage.
  Map<String, Object?> toJson() => {
    'name': name,
    'location': location,
    'gibMonths': gibMonths,
    'classAOperations': classAOperations,
    'classBOperations': classBOperations,
    'unknownMethods': unknownMethods,
    'sentBytes': sentBytes,
    'sizeBytes': ?sizeBytes,
  };

  @override
  String toString() =>
      '$name ($location) $gibMonths GiB months, '
      'A $classAOperations, B $classBOperations, sent $sentBytes';
}

/// The usage of a bucket being read.
class _BucketAccumulator {
  String location = '';
  final byteSeconds = <String, double>{};
  var classA = 0;
  var classB = 0;
  final unknownMethods = <String>{};
  var sent = 0;
  int? size;

  CloudStorageBucketUsage toUsage(String name) {
    return CloudStorageBucketUsage(
      name: name,
      location: location,
      gibMonths: {
        // The points are the hourly means of a day's value: / 24.
        for (var entry in byteSeconds.entries)
          entry.key: entry.value / 24 / cloudStorageByteSecondsPerGibMonth,
      },
      classAOperations: classA,
      classBOperations: classB,
      unknownMethods: unknownMethods.toList()..sort(),
      sentBytes: sent,
      sizeBytes: size,
    );
  }
}

/// The class used for the price: the legacy ones are the standard one.
String _storageClassOf(String? label) {
  var storageClass = (label ?? '').toUpperCase();
  switch (storageClass) {
    case '':
    case 'REGIONAL':
    case 'MULTI_REGIONAL':
      return 'STANDARD';
    default:
      return storageClass;
  }
}

/// Numbers of the points of a series (int64 or double values), newest first
/// as Monitoring answers.
List<num> _pointValues(Map<String, Object?> series) {
  var values = <num>[];
  for (var point in (series['points'] as List?) ?? const []) {
    var number = metricPointNumber(point as Map);
    if (number != null) {
      values.add(number);
    }
  }
  return values;
}

/// Cloud Storage usage (Cloud Monitoring).
extension FirebaseManagerClientCloudStorageExt on FirebaseManagerClient {
  /// Every page of the series of [metricType].
  Future<List<Map<String, Object?>>> _readStorageSeries(
    String projectId,
    String metricType, {
    required DateTime start,
    required DateTime end,
    required String alignmentPeriod,
    required String perSeriesAligner,
  }) async {
    var series = <Map<String, Object?>>[];
    String? pageToken;
    do {
      var answer = await getMetricTimeSeries(
        projectId,
        metricType,
        start: start,
        end: end,
        alignmentPeriod: alignmentPeriod,
        perSeriesAligner: perSeriesAligner,
        pageToken: pageToken,
      );
      for (var item in (answer['timeSeries'] as List?) ?? const []) {
        series.add((item as Map).cast<String, Object?>());
      }
      pageToken = answer['nextPageToken'] as String?;
    } while (pageToken != null && pageToken.isNotEmpty);
    return series;
  }

  /// The usage of every bucket of [projectId] seen by Cloud Monitoring in the
  /// Pacific month to [now] (UTC, now by default), sorted by name; empty when
  /// there is none. A Cloud Monitoring API not enabled (see
  /// [isGoogleServiceDisabled]) throws a [StateError]
  /// (`Cloud Monitoring API not enabled: <message>`), as `getFirestoreUsage`
  /// and `getCloudRunUsage` do: the usage is unreadable, not "not used".
  /// Other errors are thrown.
  ///
  /// A bucket is listed when any of the metrics reports it: its storage
  /// (`storage/v2/total_byte_seconds`), its operations (`api/request_count`),
  /// the bytes sent (`network/sent_bytes_count`) or its size
  /// (`storage/total_bytes`).
  ///
  /// The storage is a gauge sampled every 5 minutes, each point being the
  /// size times 86400 (a day's worth): the raw points are never summed (a day
  /// would count 288 times). It is read as hourly means (an alignment period
  /// of 3600 s, `ALIGN_MEAN`) from the Pacific month start up to the last
  /// whole hour before [now] (the buckets are aligned on the end of the
  /// interval; the hour in progress is left out), each point is divided by 24
  /// and the sum is the byte seconds. A bucket emptied or deleted this month
  /// keeps the GiB months it used.
  ///
  /// The operations and the bytes sent are one point over the whole month to
  /// [now], summed over the series. The operations count only the requests
  /// whose `response_code` is `OK`: Google generally does not charge the
  /// 307, 4xx and 5xx ones (see [cloudStorageOperationClass]); an unknown
  /// method is listed in [CloudStorageBucketUsage.unknownMethods] whatever
  /// its code. The bytes sent count every code, that data was transferred.
  Future<List<CloudStorageBucketUsage>> getCloudStorageUsage(
    String projectId, {
    DateTime? now,
  }) async {
    var instant = (now ?? DateTime.now()).toUtc();
    var start = pacificMonthStart(instant);
    // Monitoring wants an alignment period of at least 60 seconds.
    var minEnd = start.add(const Duration(seconds: 60));
    var end = instant.isBefore(minEnd) ? minEnd : instant;
    var monthPeriod = '${end.difference(start).inSeconds}s';
    var hours = instant.difference(start).inHours;
    var hourlyEnd = start.add(Duration(hours: hours));

    List<List<Map<String, Object?>>> results;
    try {
      results = await Future.wait([
        if (hours > 0)
          _readStorageSeries(
            projectId,
            _byteSecondsMetricType,
            start: start,
            end: hourlyEnd,
            alignmentPeriod: '${_secondsPerHour}s',
            perSeriesAligner: 'ALIGN_MEAN',
          )
        else
          Future.value(const <Map<String, Object?>>[]),
        _readStorageSeries(
          projectId,
          _requestCountMetricType,
          start: start,
          end: end,
          alignmentPeriod: monthPeriod,
          perSeriesAligner: 'ALIGN_SUM',
        ),
        _readStorageSeries(
          projectId,
          _sentBytesMetricType,
          start: start,
          end: end,
          alignmentPeriod: monthPeriod,
          perSeriesAligner: 'ALIGN_SUM',
        ),
        // The size is measured a few times a day: its latest value of the
        // last 3 days.
        _readStorageSeries(
          projectId,
          cloudStorageStorageMetricType,
          start: instant.subtract(const Duration(days: 3)),
          end: instant,
          alignmentPeriod: '86400s',
          perSeriesAligner: 'ALIGN_MAX',
        ),
      ]);
    } on FirebaseRestException catch (e, st) {
      if (isGoogleServiceDisabled(e)) {
        // Not "Cloud Storage not used": the usage cannot be read.
        Error.throwWithStackTrace(
          StateError('Cloud Monitoring API not enabled: ${e.message}'),
          st,
        );
      }
      rethrow;
    }

    var buckets = <String, _BucketAccumulator>{};
    // The accumulator of the bucket of [series], null without bucket name.
    _BucketAccumulator? bucketOf(Map<String, Object?> series) {
      var labels = ((series['resource'] as Map?)?['labels'] as Map?)
          ?.cast<String, Object?>();
      var name = labels?['bucket_name'] as String?;
      if (name == null || name.isEmpty) {
        return null;
      }
      var bucket = buckets.putIfAbsent(name, _BucketAccumulator.new);
      if (bucket.location.isEmpty) {
        bucket.location = ((labels?['location'] as String?) ?? '')
            .toLowerCase();
      }
      return bucket;
    }

    Map<String, Object?> metricLabels(Map<String, Object?> series) =>
        ((series['metric'] as Map?)?['labels'] as Map?)
            ?.cast<String, Object?>() ??
        const {};

    for (var series in results[0]) {
      var bucket = bucketOf(series);
      if (bucket == null) {
        continue;
      }
      var storageClass = _storageClassOf(
        metricLabels(series)['storage_class'] as String?,
      );
      var sum = _pointValues(series).fold<double>(0, (a, b) => a + b);
      bucket.byteSeconds[storageClass] =
          (bucket.byteSeconds[storageClass] ?? 0) + sum;
    }
    for (var series in results[1]) {
      var bucket = bucketOf(series);
      var method = metricLabels(series)['method'] as String?;
      if (bucket == null || method == null) {
        continue;
      }
      if (!_operationClasses.containsKey(method)) {
        // Listed whatever its response code.
        bucket.unknownMethods.add(method);
      }
      // Failed requests are generally not charged: only the OK ones count.
      if (metricLabels(series)['response_code'] != 'OK') {
        continue;
      }
      var count = _pointValues(series).fold<num>(0, (a, b) => a + b).round();
      switch (cloudStorageOperationClass(method)) {
        case CloudStorageOperationClass.a:
          bucket.classA += count;
        case CloudStorageOperationClass.b:
          bucket.classB += count;
        case CloudStorageOperationClass.free:
          break;
      }
    }
    for (var series in results[2]) {
      var bucket = bucketOf(series);
      if (bucket == null) {
        continue;
      }
      bucket.sent += _pointValues(series).fold<num>(0, (a, b) => a + b).round();
    }
    for (var series in results[3]) {
      var bucket = bucketOf(series);
      var values = _pointValues(series);
      if (bucket == null || values.isEmpty) {
        continue;
      }
      bucket.size = (bucket.size ?? 0) + values.first.round();
    }
    return [
      for (var name in buckets.keys.toList()..sort())
        buckets[name]!.toUsage(name),
    ];
  }
}
