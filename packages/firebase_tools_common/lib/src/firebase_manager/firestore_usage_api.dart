import 'firebase_manager_client.dart';
import 'firebase_usage_api.dart';
import 'usage_time.dart';

/// Firestore free quota of the `(default)` database: document reads per day.
const firestoreFreeDailyReads = 50000;

/// Firestore free quota of the `(default)` database: document writes per day.
const firestoreFreeDailyWrites = 20000;

/// Firestore free quota of the `(default)` database: document deletes per
/// day.
const firestoreFreeDailyDeletes = 20000;

/// Firestore free quota: stored bytes (1 GiB).
const firestoreFreeStorageBytes = 1 << 30;

/// Id of the default Firestore database, the one the free quotas apply to.
const _defaultDatabaseId = '(default)';

// The operations metrics of the `firestore.googleapis.com/Database`
// resource (labels `project_id`, `database_id`). The `document/*_count` ones
// are written on the `firestore_instance` resource, which has no database
// label.
const _readOpsMetricType = 'firestore.googleapis.com/document/read_ops_count';
const _writeOpsMetricType = 'firestore.googleapis.com/document/write_ops_count';
const _deleteOpsMetricType =
    'firestore.googleapis.com/document/delete_ops_count';

/// Metric label holding the database id of a Firestore time series.
const _databaseIdLabel = 'database_id';

/// A Firestore database of a project (Firestore Admin API).
class FirestoreDatabaseInfo {
  /// Database id, `(default)` for the default one.
  final String id;

  /// Location (`europe-west6`, `eur3`, `nam5`...), null when not reported.
  final String? locationId;

  /// `FIRESTORE_NATIVE` or `DATASTORE_MODE`, null when not reported.
  final String? type;

  /// A database.
  FirestoreDatabaseInfo({required this.id, this.locationId, this.type});

  /// From a `databases.list` item (`name: projects/<p>/databases/<id>`,
  /// `locationId`, `type`) or from [toJson].
  factory FirestoreDatabaseInfo.fromJson(Map<String, Object?> json) {
    var id = json['id'] as String? ?? (json['name'] as String).split('/').last;
    return FirestoreDatabaseInfo(
      id: id,
      locationId: json['locationId'] as String?,
      type: json['type'] as String?,
    );
  }

  /// Json form read back by [FirestoreDatabaseInfo.fromJson].
  Map<String, Object?> toJson() => {
    'id': id,
    'locationId': ?locationId,
    'type': ?type,
  };

  @override
  String toString() => '$id${locationId == null ? '' : ' ($locationId)'}';
}

/// Firestore document operations of one Pacific day.
class FirestoreDailyOps {
  /// Pacific day, `2026-11-29`.
  final String day;

  /// Documents read.
  final int reads;

  /// Documents written.
  final int writes;

  /// Documents deleted.
  final int deletes;

  /// The operations of a day.
  FirestoreDailyOps({
    required this.day,
    this.reads = 0,
    this.writes = 0,
    this.deletes = 0,
  });

  /// From [toJson].
  factory FirestoreDailyOps.fromJson(Map<String, Object?> json) =>
      FirestoreDailyOps(
        day: json['day'] as String,
        reads: (json['reads'] as num?)?.toInt() ?? 0,
        writes: (json['writes'] as num?)?.toInt() ?? 0,
        deletes: (json['deletes'] as num?)?.toInt() ?? 0,
      );

  /// Json form read back by [FirestoreDailyOps.fromJson].
  Map<String, Object?> toJson() => {
    'day': day,
    'reads': reads,
    'writes': writes,
    'deletes': deletes,
  };

  @override
  String toString() => '$day reads $reads, writes $writes, deletes $deletes';
}

/// Highest daily reads, writes and deletes (each its own maximum) of the
/// last 7 entries of [days].
({int reads, int writes, int deletes}) _peak7Days(
  List<FirestoreDailyOps> days,
) {
  var reads = 0;
  var writes = 0;
  var deletes = 0;
  for (var day in days.skip(days.length > 7 ? days.length - 7 : 0)) {
    if (day.reads > reads) reads = day.reads;
    if (day.writes > writes) writes = day.writes;
    if (day.deletes > deletes) deletes = day.deletes;
  }
  return (reads: reads, writes: writes, deletes: deletes);
}

/// Sum of the entries of [days] in the month of the last one.
({int reads, int writes, int deletes}) _monthTotals(
  List<FirestoreDailyOps> days,
) {
  var reads = 0;
  var writes = 0;
  var deletes = 0;
  if (days.isNotEmpty) {
    // `2026-11`
    var month = days.last.day.substring(0, 7);
    for (var day in days.where((day) => day.day.startsWith(month))) {
      reads += day.reads;
      writes += day.writes;
      deletes += day.deletes;
    }
  }
  return (reads: reads, writes: writes, deletes: deletes);
}

/// The usage of one Firestore database other than `(default)`: its daily
/// operations, billed in full from the first one (no free quota) at the
/// price of its location.
class FirestoreDatabaseUsage {
  /// The database (its location prices its usage).
  final FirestoreDatabaseInfo database;

  /// Same days as [FirestoreUsage.days], the operations of this database.
  final List<FirestoreDailyOps> days;

  /// Stored bytes of this database (data, indexes, backups, point in time
  /// recovery), null when not reported.
  final int? storageBytes;

  /// The usage of a database.
  FirestoreDatabaseUsage({
    required this.database,
    required this.days,
    this.storageBytes,
  });

  /// From [toJson].
  factory FirestoreDatabaseUsage.fromJson(Map<String, Object?> json) =>
      FirestoreDatabaseUsage(
        database: FirestoreDatabaseInfo.fromJson(
          (json['database'] as Map).cast<String, Object?>(),
        ),
        days: [
          for (var item in (json['days'] as List?) ?? const [])
            FirestoreDailyOps.fromJson((item as Map).cast<String, Object?>()),
        ],
        storageBytes: (json['storageBytes'] as num?)?.toInt(),
      );

  /// Json form read back by [FirestoreDatabaseUsage.fromJson].
  Map<String, Object?> toJson() => {
    'database': database.toJson(),
    'days': [for (var day in days) day.toJson()],
    'storageBytes': ?storageBytes,
  };

  /// The operations of the month of the last of [days], to date.
  ({int reads, int writes, int deletes}) get monthTotals => _monthTotals(days);

  @override
  String toString() => 'FirestoreDatabaseUsage($database, ${days.length} days)';
}

/// Firestore usage of a project: its databases and the document operations
/// per Pacific day (the free quotas are per day, from midnight Pacific
/// time).
class FirestoreUsage {
  /// The databases of the project.
  final List<FirestoreDatabaseInfo> databases;

  /// Every Pacific day of the month to date and of the last 7 days, oldest
  /// first, the last one being today (a day without operation is there with
  /// zeros). Counts are those of the `(default)` database, the one the free
  /// quotas apply to; the other databases are in [otherDatabases].
  final List<FirestoreDailyOps> days;

  /// Stored bytes (data, indexes, backups, point in time recovery) of the
  /// `(default)` database, null when not reported.
  final int? storageBytes;

  /// The usage of the databases other than `(default)` (every listed one,
  /// plus any other reporting operations), billed in full.
  final List<FirestoreDatabaseUsage> otherDatabases;

  /// The usage of a project.
  FirestoreUsage({
    required this.databases,
    required this.days,
    this.storageBytes,
    this.otherDatabases = const [],
  });

  /// From [toJson].
  factory FirestoreUsage.fromJson(Map<String, Object?> json) => FirestoreUsage(
    databases: [
      for (var item in (json['databases'] as List?) ?? const [])
        FirestoreDatabaseInfo.fromJson((item as Map).cast<String, Object?>()),
    ],
    days: [
      for (var item in (json['days'] as List?) ?? const [])
        FirestoreDailyOps.fromJson((item as Map).cast<String, Object?>()),
    ],
    storageBytes: (json['storageBytes'] as num?)?.toInt(),
    otherDatabases: [
      for (var item in (json['otherDatabases'] as List?) ?? const [])
        FirestoreDatabaseUsage.fromJson((item as Map).cast<String, Object?>()),
    ],
  );

  /// Json form read back by [FirestoreUsage.fromJson].
  Map<String, Object?> toJson() => {
    'databases': [for (var database in databases) database.toJson()],
    'days': [for (var day in days) day.toJson()],
    'storageBytes': ?storageBytes,
    'otherDatabases': [for (var other in otherDatabases) other.toJson()],
  };

  /// Today's operations (the last of [days]), null when [days] is empty.
  FirestoreDailyOps? get today => days.isEmpty ? null : days.last;

  /// The highest daily reads, writes and deletes (each its own maximum) of
  /// the last 7 days, today included.
  ({int reads, int writes, int deletes}) get peak7Days => _peak7Days(days);

  /// The operations of the month of today, to date.
  ({int reads, int writes, int deletes}) get monthTotals => _monthTotals(days);

  @override
  String toString() =>
      'FirestoreUsage(${databases.length} databases, today $today)';
}

/// Sums the points of the series of a Monitoring answer per database id
/// then per Pacific day (the end of a bucket is a Pacific midnight). A series
/// without database label counts for `(default)`.
void _addDailyCounts(
  Map<String, Object?> json,
  Map<String, Map<String, int>> counts,
) {
  for (var series in (json['timeSeries'] as List?) ?? const []) {
    var map = (series as Map).cast<String, Object?>();
    var labels = ((map['resource'] as Map?)?['labels'] as Map?)
        ?.cast<String, Object?>();
    var databaseId = labels?[_databaseIdLabel] as String?;
    var perDay = counts.putIfAbsent(
      databaseId == null || databaseId.isEmpty
          ? _defaultDatabaseId
          : databaseId,
      () => {},
    );
    for (var point in (map['points'] as List?) ?? const []) {
      var pointMap = (point as Map).cast<String, Object?>();
      var end = DateTime.tryParse(
        ((pointMap['interval'] as Map?)?['endTime'])?.toString() ?? '',
      );
      var value = num.tryParse(
        ((pointMap['value'] as Map?)?['int64Value'])?.toString() ?? '',
      );
      if (end == null || value == null) {
        continue;
      }
      // The bucket ends on a Pacific midnight: its day is the one before.
      var day = pacificDay(end.subtract(const Duration(seconds: 1)));
      perDay[day] = (perDay[day] ?? 0) + value.round();
    }
  }
}

/// Firestore usage (Firestore Admin API and Cloud Monitoring).
extension FirebaseManagerClientFirestoreUsageExt on FirebaseManagerClient {
  /// The Firestore databases of [projectId].
  ///
  /// Empty when the project has none or the Firestore API is not enabled
  /// (see [isGoogleServiceDisabled]), throws the other errors.
  Future<List<FirestoreDatabaseInfo>> listFirestoreDatabases(
    String projectId,
  ) async {
    Map<String, Object?> json;
    try {
      json = await sendJson(
        'GET',
        '${FirebaseManagerClient.firestoreUrl}/projects/$projectId/databases',
      );
    } on FirebaseRestException catch (e) {
      if (isGoogleServiceDisabled(e)) {
        return [];
      }
      rethrow;
    }
    return [
      for (var item in (json['databases'] as List?) ?? const [])
        FirestoreDatabaseInfo.fromJson((item as Map).cast<String, Object?>()),
    ];
  }

  /// The Firestore usage of [projectId] at [now] (UTC, now by default): the
  /// document reads, writes and deletes of every Pacific day of the month
  /// to date and of the last 7 days, per database, and the stored bytes.
  ///
  /// [FirestoreUsage.days] and [FirestoreUsage.storageBytes] are the
  /// `(default)` database's (its free quotas), the others are in
  /// [FirestoreUsage.otherDatabases].
  ///
  /// Null when the project has no database or the Firestore Admin API is not
  /// enabled. A Cloud Monitoring API not enabled throws a [StateError] (the
  /// usage is unreadable, not "not used"), as any other error reading the
  /// operations. The storage is left null when it cannot be read.
  ///
  /// The daily buckets are aligned on the end of the interval, the next
  /// Pacific midnight: the 23 and 25 hour days of the daylight saving changes
  /// are read on their own (one query per run of days of the same length).
  Future<FirestoreUsage?> getFirestoreUsage(
    String projectId, {
    DateTime? now,
  }) async {
    var databases = await listFirestoreDatabases(projectId);
    if (databases.isEmpty) {
      return null;
    }
    var instant = (now ?? DateTime.now()).toUtc();
    var todayStart = pacificDayStart(instant);
    var monthStart = pacificMonthStart(instant);
    var weekStart = pacificDayStartOffset(instant, -6);
    var first = monthStart.isBefore(weekStart) ? monthStart : weekStart;
    var end = pacificMidnightAfter(instant);
    var runs = pacificDayRuns(first, end);

    Future<Map<String, Map<String, int>>> read(String metricType) async {
      try {
        var answers = await Future.wait(
          runs.map(
            (run) => getMetricTimeSeries(
              projectId,
              metricType,
              start: run.start,
              end: run.end,
              alignmentPeriod: '${run.periodSeconds}s',
              perSeriesAligner: 'ALIGN_SUM',
              crossSeriesReducer: 'REDUCE_SUM',
              groupByFields: ['resource.label.$_databaseIdLabel'],
            ),
          ),
        );
        var counts = <String, Map<String, int>>{};
        for (var answer in answers) {
          _addDailyCounts(answer, counts);
        }
        return counts;
      } on FirebaseRestException catch (e, st) {
        if (isGoogleServiceDisabled(e)) {
          // Not "Firestore not used": the usage cannot be read.
          Error.throwWithStackTrace(
            StateError('Cloud Monitoring API not enabled: ${e.message}'),
            st,
          );
        }
        rethrow;
      }
    }

    var results = await Future.wait([
      read(_readOpsMetricType),
      read(_writeOpsMetricType),
      read(_deleteOpsMetricType),
      _readStorageBytes(projectId, instant),
    ]);
    var reads = results[0] as Map<String, Map<String, int>>;
    var writes = results[1] as Map<String, Map<String, int>>;
    var deletes = results[2] as Map<String, Map<String, int>>;
    var storage = results[3] as Map<String, int>;

    // The Pacific days, today last.
    var dayIds = <String>[];
    for (var i = 0; ; i++) {
      var dayStart = pacificDayStartOffset(first, i);
      dayIds.add(pacificDay(dayStart));
      if (!dayStart.isBefore(todayStart)) {
        break;
      }
    }
    List<FirestoreDailyOps> daysOf(String id) => [
      for (var day in dayIds)
        FirestoreDailyOps(
          day: day,
          reads: reads[id]?[day] ?? 0,
          writes: writes[id]?[day] ?? 0,
          deletes: deletes[id]?[day] ?? 0,
        ),
    ];

    // Every listed database, and the others reporting operations (billable).
    var otherIds = <String>[
      for (var database in databases)
        if (database.id != _defaultDatabaseId) database.id,
    ];
    for (var id in [...reads.keys, ...writes.keys, ...deletes.keys]) {
      if (id != _defaultDatabaseId && !otherIds.contains(id)) {
        otherIds.add(id);
      }
    }
    return FirestoreUsage(
      databases: databases,
      days: daysOf(_defaultDatabaseId),
      storageBytes: storage[_defaultDatabaseId],
      otherDatabases: [
        for (var id in otherIds)
          FirestoreDatabaseUsage(
            database: databases.firstWhere(
              (database) => database.id == id,
              orElse: () => FirestoreDatabaseInfo(id: id),
            ),
            days: daysOf(id),
            storageBytes: storage[id],
          ),
      ],
    );
  }

  /// Stored bytes per database id (a series without database label counts
  /// for `(default)`) of the Firestore databases, the latest daily measure of
  /// the last 3 days; a database without measure is absent, and so is
  /// everything when not readable.
  Future<Map<String, int>> _readStorageBytes(
    String projectId,
    DateTime now,
  ) async {
    var total = <String, int>{};
    for (var metricType in firestoreStorageMetricTypes) {
      try {
        var json = await getMetricTimeSeries(
          projectId,
          metricType,
          start: now.subtract(const Duration(days: 3)),
          end: now,
          alignmentPeriod: '86400s',
          perSeriesAligner: 'ALIGN_MAX',
        );
        for (var series in (json['timeSeries'] as List?) ?? const []) {
          var map = (series as Map).cast<String, Object?>();
          var labels = ((map['resource'] as Map?)?['labels'] as Map?)
              ?.cast<String, Object?>();
          var databaseId = labels?[_databaseIdLabel] as String?;
          var value = sumLatestMetricValue({
            'timeSeries': [map],
          });
          if (value != null) {
            var id = databaseId == null || databaseId.isEmpty
                ? _defaultDatabaseId
                : databaseId;
            total[id] = (total[id] ?? 0) + value;
          }
        }
      } on FirebaseRestException {
        // The storage is a secondary figure: left out when not readable.
      }
    }
    return total;
  }
}
