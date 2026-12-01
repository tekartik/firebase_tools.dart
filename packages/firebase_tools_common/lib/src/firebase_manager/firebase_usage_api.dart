import 'firebase_manager_client.dart';

/// Hosting usage of a site, from cloud monitoring.
class FirebaseHostingSiteUsage {
  /// Site id.
  final String siteId;

  /// Storage used (all the versions kept), null if not reported.
  final int? storageBytes;

  /// Time of [storageBytes] (measured a few times a day).
  final DateTime? storageTime;

  /// Bytes sent this month, null if not reported.
  final int? monthlySentBytes;

  /// Hosting usage of a site.
  FirebaseHostingSiteUsage({
    required this.siteId,
    this.storageBytes,
    this.storageTime,
    this.monthlySentBytes,
  });

  FirebaseHostingSiteUsage _copyWith({
    int? storageBytes,
    DateTime? storageTime,
    int? monthlySentBytes,
  }) => FirebaseHostingSiteUsage(
    siteId: siteId,
    storageBytes: storageBytes ?? this.storageBytes,
    storageTime: storageTime ?? this.storageTime,
    monthlySentBytes: monthlySentBytes ?? this.monthlySentBytes,
  );
}

/// Latest value per site of a time series list (points are newest first).
Map<String, ({int value, DateTime? time})> _latestPerSite(
  Map<String, Object?> json,
) {
  var values = <String, ({int value, DateTime? time})>{};
  for (var series in (json['timeSeries'] as List?) ?? const []) {
    var map = (series as Map).cast<String, Object?>();
    var labels = ((map['resource'] as Map?)?['labels'] as Map?)
        ?.cast<String, Object?>();
    var siteId = (labels?['site_name'] ?? labels?['domain_name']) as String?;
    var points = (map['points'] as List?) ?? const [];
    if (siteId == null || points.isEmpty) {
      continue;
    }
    var point = (points.first as Map).cast<String, Object?>();
    var value = int.tryParse(
      (point['value'] as Map?)?['int64Value']?.toString() ?? '',
    );
    if (value == null) {
      continue;
    }
    var time = DateTime.tryParse(
      (point['interval'] as Map?)?['endTime']?.toString() ?? '',
    );
    var existing = values[siteId];
    if (existing == null ||
        (time != null &&
            (existing.time == null || time.isAfter(existing.time!)))) {
      values[siteId] = (value: value, time: time);
    }
  }
  return values;
}

/// Storage used by a project, from Cloud Monitoring: the latest measure of
/// each kind (summed over its sites, buckets, databases, repositories), null
/// when not reported (unused, or the api not enabled).
///
/// An estimate: each service measures at its own pace (hourly to daily).
class FirebaseProjectStorageUsage {
  /// Hosting (the releases kept of every site).
  final int? hostingBytes;

  /// Cloud Storage buckets (the Firebase Storage one, the functions sources
  /// and container images...).
  final int? cloudStorageBytes;

  /// Firestore databases (data and indexes, backups, point in time
  /// recovery).
  final int? firestoreBytes;

  /// Realtime Database instances.
  final int? databaseBytes;

  /// Artifact Registry repositories (the images of the functions).
  final int? artifactRegistryBytes;

  /// A storage usage.
  FirebaseProjectStorageUsage({
    this.hostingBytes,
    this.cloudStorageBytes,
    this.firestoreBytes,
    this.databaseBytes,
    this.artifactRegistryBytes,
  });

  /// Total of the kinds reported, 0 when none.
  int get totalBytes => [
    hostingBytes,
    cloudStorageBytes,
    firestoreBytes,
    databaseBytes,
    artifactRegistryBytes,
  ].fold(0, (sum, bytes) => sum + (bytes ?? 0));

  @override
  String toString() =>
      'total $totalBytes (hosting $hostingBytes, storage $cloudStorageBytes, '
      'firestore $firestoreBytes, database $databaseBytes, '
      'artifact registry $artifactRegistryBytes)';
}

/// Cloud Monitoring metric types of [FirebaseProjectStorageUsage].
const firebaseHostingStorageMetricType =
    'firebasehosting.googleapis.com/storage/total_bytes';

/// Cloud Storage bytes, per bucket and storage class.
const cloudStorageStorageMetricType =
    'storage.googleapis.com/storage/total_bytes';

/// Firestore storage metric types, per database.
const firestoreStorageMetricTypes = [
  'firestore.googleapis.com/storage/data_and_index_storage_bytes',
  'firestore.googleapis.com/storage/backups_storage_bytes',
  'firestore.googleapis.com/storage/pitr_storage_bytes',
];

/// Realtime Database bytes, per instance.
const firebaseDatabaseStorageMetricType =
    'firebasedatabase.googleapis.com/storage/total_bytes';

/// Artifact Registry bytes, per repository.
const artifactRegistryStorageMetricType =
    'artifactregistry.googleapis.com/repository/size';

/// The number of a point of a time series (an int64 or a double value), null
/// when it holds none.
///
/// Shared by the readers of the usage extensions, not exported.
num? metricPointNumber(Map point) {
  var value = (point['value'] as Map?)?.cast<String, Object?>();
  return num.tryParse(value?['int64Value']?.toString() ?? '') ??
      (value?['doubleValue'] as num?);
}

/// Sum of the latest point of each series of a time series list (points are
/// newest first, int64 or double values), null when no series.
///
/// Shared by the readers of the usage extensions, not exported.
int? sumLatestMetricValue(Map<String, Object?> json) {
  int? sum;
  for (var series in (json['timeSeries'] as List?) ?? const []) {
    var points = ((series as Map)['points'] as List?) ?? const [];
    if (points.isEmpty) {
      continue;
    }
    var number = metricPointNumber(points.first as Map);
    if (number != null) {
      sum = (sum ?? 0) + number.round();
    }
  }
  return sum;
}

/// Cloud Monitoring REST API (v3), the usage metrics of Firebase.
extension FirebaseManagerClientUsageExt on FirebaseManagerClient {
  /// Time series of a metric type for a project, between [start] and [end]
  /// (now by default).
  ///
  /// [alignmentPeriod] (`86400s`) and [perSeriesAligner] (`ALIGN_MAX`)
  /// reduce the points returned to one per period when set; Monitoring aligns
  /// the buckets on [end]. [crossSeriesReducer] (`REDUCE_SUM`) merges the
  /// series, one per [groupByFields] value when given (a label of the
  /// resource of the metric: `resource.label.database_id` exists on the
  /// `firestore.googleapis.com/Database` resource metrics, not on the
  /// `document/*_count` ones of `firestore_instance`).
  ///
  /// [pageToken] is the `nextPageToken` of the previous answer, to read the
  /// next page of a long answer (many series, or many points).
  Future<Map<String, Object?>> getMetricTimeSeries(
    String projectId,
    String metricType, {
    required DateTime start,
    DateTime? end,
    String? alignmentPeriod,
    String? perSeriesAligner,
    String? crossSeriesReducer,
    List<String>? groupByFields,
    String? pageToken,
  }) {
    var query = Uri(
      queryParameters: {
        'filter': 'metric.type = "$metricType"',
        'interval.startTime': start.toUtc().toIso8601String(),
        'interval.endTime': (end ?? DateTime.now()).toUtc().toIso8601String(),
        'aggregation.alignmentPeriod': ?alignmentPeriod,
        'aggregation.perSeriesAligner': ?perSeriesAligner,
        'aggregation.crossSeriesReducer': ?crossSeriesReducer,
        'aggregation.groupByFields': ?groupByFields,
        'pageToken': ?pageToken,
      },
    ).query;
    return sendJson(
      'GET',
      '${FirebaseManagerClient.monitoringUrl}/projects/$projectId/timeSeries?$query',
    );
  }

  /// Hosting usage per site id: the storage (latest measure of the last 3
  /// days) and the bytes sent this month when reported.
  Future<Map<String, FirebaseHostingSiteUsage>> getHostingUsage(
    String projectId,
  ) async {
    var now = DateTime.now().toUtc();
    var storage = _latestPerSite(
      await getMetricTimeSeries(
        projectId,
        'firebasehosting.googleapis.com/storage/total_bytes',
        start: now.subtract(const Duration(days: 3)),
      ),
    );
    var sent = _latestPerSite(
      await getMetricTimeSeries(
        projectId,
        'firebasehosting.googleapis.com/network/monthly_sent',
        start: DateTime.utc(now.year, now.month),
      ),
    );
    var usages = <String, FirebaseHostingSiteUsage>{};
    for (var entry in storage.entries) {
      usages[entry.key] = FirebaseHostingSiteUsage(
        siteId: entry.key,
        storageBytes: entry.value.value,
        storageTime: entry.value.time,
      );
    }
    for (var entry in sent.entries) {
      usages[entry.key] =
          (usages[entry.key] ?? FirebaseHostingSiteUsage(siteId: entry.key))
              ._copyWith(monthlySentBytes: entry.value.value);
    }
    return usages;
  }

  /// The storage used by [projectId] (see [FirebaseProjectStorageUsage]),
  /// from the measures of the last [days] days (one per day per series).
  ///
  /// A kind whose read fails is left null; throws the first error when every
  /// read fails (Cloud Monitoring api not enabled, no permission).
  Future<FirebaseProjectStorageUsage> getStorageUsage(
    String projectId, {
    int days = 3,
  }) async {
    var start = DateTime.now().toUtc().subtract(Duration(days: days));
    Object? firstError;
    StackTrace? firstStackTrace;
    var failures = 0;
    var reads = 0;
    Future<int?> read(String metricType) async {
      reads++;
      try {
        return sumLatestMetricValue(
          await getMetricTimeSeries(
            projectId,
            metricType,
            start: start,
            alignmentPeriod: '86400s',
            perSeriesAligner: 'ALIGN_MAX',
          ),
        );
      } catch (e, st) {
        failures++;
        firstError ??= e;
        firstStackTrace ??= st;
        return null;
      }
    }

    Future<int?> readSum(List<String> metricTypes) async {
      var values = await Future.wait(metricTypes.map(read));
      return values.fold<int?>(
        null,
        (sum, value) => value == null ? sum : (sum ?? 0) + value,
      );
    }

    var values = await Future.wait([
      read(firebaseHostingStorageMetricType),
      read(cloudStorageStorageMetricType),
      readSum(firestoreStorageMetricTypes),
      read(firebaseDatabaseStorageMetricType),
      read(artifactRegistryStorageMetricType),
    ]);
    if (failures == reads && firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStackTrace!);
    }
    return FirebaseProjectStorageUsage(
      hostingBytes: values[0],
      cloudStorageBytes: values[1],
      firestoreBytes: values[2],
      databaseBytes: values[3],
      artifactRegistryBytes: values[4],
    );
  }
}
