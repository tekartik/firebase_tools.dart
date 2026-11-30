import 'package:pool/pool.dart';

import 'firebase_manager_client.dart';

/// Cloud Scheduler API url (v1).
const _cloudSchedulerUrl = 'https://cloudscheduler.googleapis.com/v1';

/// Names of the gRPC status codes of the last attempt of a job.
const _statusCodeNames = [
  'OK',
  'CANCELLED',
  'UNKNOWN',
  'INVALID_ARGUMENT',
  'DEADLINE_EXCEEDED',
  'NOT_FOUND',
  'ALREADY_EXISTS',
  'PERMISSION_DENIED',
  'RESOURCE_EXHAUSTED',
  'FAILED_PRECONDITION',
  'ABORTED',
  'OUT_OF_RANGE',
  'UNIMPLEMENTED',
  'INTERNAL',
  'UNAVAILABLE',
  'DATA_LOSS',
  'UNAUTHENTICATED',
];

/// A Cloud Scheduler job of a project.
class CloudSchedulerJobInfo {
  /// Job id (the last segment of its resource name).
  final String name;

  /// Location (region) of the job, `europe-west1`.
  final String location;

  /// Cron schedule (`0 23 * * *`), null when not reported.
  final String? schedule;

  /// Time zone of [schedule] (`Europe/Paris`), null when not reported.
  final String? timeZone;

  /// `ENABLED`, `PAUSED`, `DISABLED` or `UPDATE_FAILED`.
  final String state;

  /// Time of the last attempt, null when the job never ran.
  final DateTime? lastAttemptTime;

  /// gRPC code of the last attempt (0 is a success), null when the job never
  /// ran.
  final int? statusCode;

  /// Message of the last attempt status, null when none.
  final String? statusMessage;

  /// What the job calls: the http uri, the Pub/Sub topic name or the App
  /// Engine relative uri, null when none.
  final String? target;

  /// A job.
  CloudSchedulerJobInfo({
    required this.name,
    required this.location,
    required this.state,
    this.schedule,
    this.timeZone,
    this.lastAttemptTime,
    this.statusCode,
    this.statusMessage,
    this.target,
  });

  /// From a `jobs.list` item (`name: projects/<p>/locations/<l>/jobs/<id>`,
  /// `status`, `httpTarget`...) or from [toJson].
  factory CloudSchedulerJobInfo.fromJson(Map<String, Object?> json) {
    var jsonName = json['name'] as String;
    if (!jsonName.contains('/')) {
      // [toJson] form.
      return CloudSchedulerJobInfo(
        name: jsonName,
        location: json['location'] as String,
        state: json['state'] as String? ?? 'STATE_UNSPECIFIED',
        schedule: json['schedule'] as String?,
        timeZone: json['timeZone'] as String?,
        lastAttemptTime: DateTime.tryParse(
          json['lastAttemptTime'] as String? ?? '',
        ),
        statusCode: (json['statusCode'] as num?)?.toInt(),
        statusMessage: json['statusMessage'] as String?,
        target: json['target'] as String?,
      );
    }
    // projects/<p>/locations/<l>/jobs/<id>
    var parts = jsonName.split('/');
    var status = (json['status'] as Map?)?.cast<String, Object?>();
    String? targetField(String key, String field) =>
        (json[key] as Map?)?[field] as String?;
    return CloudSchedulerJobInfo(
      name: parts.last,
      location: parts.length >= 4 ? parts[parts.length - 3] : '',
      state: json['state'] as String? ?? 'STATE_UNSPECIFIED',
      schedule: json['schedule'] as String?,
      timeZone: json['timeZone'] as String?,
      lastAttemptTime: DateTime.tryParse(
        json['lastAttemptTime'] as String? ?? '',
      ),
      // A status without code is a success, no status is no attempt.
      statusCode: status == null
          ? null
          : (status['code'] as num?)?.toInt() ?? 0,
      statusMessage: status?['message'] as String?,
      target:
          targetField('httpTarget', 'uri') ??
          targetField('pubsubTarget', 'topicName') ??
          targetField('appEngineHttpTarget', 'relativeUri'),
    );
  }

  /// Json form read back by [CloudSchedulerJobInfo.fromJson].
  Map<String, Object?> toJson() => {
    'name': name,
    'location': location,
    'state': state,
    'schedule': ?schedule,
    'timeZone': ?timeZone,
    'lastAttemptTime': ?lastAttemptTime?.toUtc().toIso8601String(),
    'statusCode': ?statusCode,
    'statusMessage': ?statusMessage,
    'target': ?target,
  };

  /// True when the last attempt failed ([statusCode] set and not 0).
  bool get failed => statusCode != null && statusCode != 0;

  /// Name of [statusCode] (`NOT_FOUND` for 5, `OK` for 0), `CODE_<n>` for an
  /// unknown code, null when the job never ran.
  String? get statusCodeName {
    var code = statusCode;
    if (code == null) {
      return null;
    }
    return code >= 0 && code < _statusCodeNames.length
        ? _statusCodeNames[code]
        : 'CODE_$code';
  }

  @override
  String toString() =>
      '$location/$name $state${failed ? ' $statusCodeName' : ''}';
}

/// Cloud Scheduler jobs (Cloud Scheduler API).
extension FirebaseManagerClientCloudSchedulerExt on FirebaseManagerClient {
  /// The Cloud Scheduler jobs of [projectId] in every location the service
  /// offers (about 40 locations, read 8 at a time), ordered by location then
  /// as listed.
  ///
  /// Null when the Cloud Scheduler API is not enabled (see
  /// [isGoogleServiceDisabled]), other errors are thrown.
  Future<List<CloudSchedulerJobInfo>?> getCloudSchedulerJobs(
    String projectId,
  ) async {
    List<Map<String, Object?>> locations;
    try {
      locations = await listAll(
        '$_cloudSchedulerUrl/projects/$projectId/locations',
        'locations',
      );
    } on FirebaseRestException catch (e) {
      if (isGoogleServiceDisabled(e)) {
        return null;
      }
      rethrow;
    }
    var pool = Pool(8);
    try {
      var perLocation = await Future.wait([
        for (var location in locations)
          pool.withResource(
            () => listAll(
              '$_cloudSchedulerUrl/projects/$projectId/locations/'
                  '${Uri.encodeComponent(location['locationId'] as String)}/jobs',
              'jobs',
            ),
          ),
      ]);
      return [
        for (var jobs in perLocation)
          for (var job in jobs) CloudSchedulerJobInfo.fromJson(job),
      ];
    } finally {
      await pool.close();
    }
  }
}
