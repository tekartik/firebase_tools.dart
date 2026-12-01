import 'firebase_manager_client.dart';
import 'firebase_usage_api.dart';
import 'usage_time.dart';

/// Cloud Run Admin API url (v2).
const _cloudRunUrl = 'https://run.googleapis.com/v2';

/// Cloud Run request count of a revision (`cloud_run_revision` resource,
/// labels `service_name` and `location`).
const _requestCountMetricType = 'run.googleapis.com/request_count';

/// Cloud Run billable instance time in seconds, same resource.
const _billableInstanceTimeMetricType =
    'run.googleapis.com/container/billable_instance_time';

/// Cloud Run defaults of a container without limits: 1 vCPU, 512 MiB.
const _defaultCpuLimit = 1.0;
const _defaultMemoryBytes = 512 * 1024 * 1024;

const _bytesPerGiB = 1024 * 1024 * 1024;

/// A Cloud Run service (a gen 2 Cloud Function is one) with its limits and
/// its usage of the month to date.
class CloudRunServiceUsage {
  /// Service name (the function name, lowercased, for a gen 2 function).
  final String name;

  /// Location (region) of the service, `europe-west1`.
  final String location;

  /// vCPUs of the container (`"1"`, `"1000m"`, `"0.5"`), summed over the
  /// containers of the revision template, 1 when not set; null for a
  /// [deleted] service (unknown).
  final double? cpuLimit;

  /// Memory limit of the container in bytes (`"512Mi"`, `"2G"`), summed over
  /// the containers of the revision template, 512 MiB when not set; null for
  /// a [deleted] service (unknown).
  final int? memoryBytes;

  /// True when the CPU is allocated only while a request is processed, false
  /// for an instance based (always allocated) CPU.
  ///
  /// Read on the first container: request based when its `resources` has
  /// `cpuIdle: true`, or when it has no `resources` at all (the default);
  /// `resources` without `cpuIdle` is instance based (the Run v2 doc: once
  /// the resources are set, `cpuIdle` must be true to keep the default, and
  /// the REST answer omits a false bool).
  final bool requestBased;

  /// Requests received this Pacific month to date.
  final int requests;

  /// Billable container instance time in seconds this Pacific month to
  /// date.
  final double billableSeconds;

  /// True for a service that no longer exists but reported usage this month
  /// (still billed): only its name, location and usage are known, so
  /// [cpuLimit] and [memoryBytes] are null and [requestBased] is true.
  final bool deleted;

  /// The Cloud Storage buckets the revision template mounts as volumes (the
  /// `gcs.bucket` of its `volumes`), in the order of the template; empty when
  /// none, for a [deleted] service (unknown) and for a usage cached before
  /// this field.
  final List<String> mountedBuckets;

  /// A service.
  CloudRunServiceUsage({
    required this.name,
    required this.location,
    required this.cpuLimit,
    required this.memoryBytes,
    this.requestBased = true,
    this.requests = 0,
    this.billableSeconds = 0,
    this.deleted = false,
    List<String>? mountedBuckets,
  }) : mountedBuckets = mountedBuckets ?? const [];

  /// From a Cloud Run v2 `services.list` item (its `name` is
  /// `projects/<p>/locations/<l>/services/<s>`, its limits are in
  /// `template.containers`, its mounted buckets in `template.volumes`), the
  /// usage left at 0.
  factory CloudRunServiceUsage.fromServiceJson(Map<String, Object?> json) {
    // projects/<p>/locations/<l>/services/<s>
    var parts = (json['name'] as String).split('/');
    var template = (json['template'] as Map?)?.cast<String, Object?>();
    var containers = [
      for (var item in (template?['containers'] as List?) ?? const [])
        (item as Map).cast<String, Object?>(),
    ];
    // `volumes: [{name: ..., gcs: {bucket: ..., readOnly: ...}}]`, the other
    // volume types (secret, emptyDir, nfs, cloudSqlInstance) have no `gcs`.
    var mountedBuckets = [
      for (var volume in (template?['volumes'] as List?) ?? const [])
        if (((volume as Map?)?['gcs'] as Map?)?['bucket'] case String bucket
            when bucket.isNotEmpty)
          bucket,
    ];
    var cpuLimit = 0.0;
    var memoryBytes = 0;
    for (var container in containers) {
      var resources = (container['resources'] as Map?)?.cast<String, Object?>();
      var limits = (resources?['limits'] as Map?)?.cast<String, Object?>();
      cpuLimit += _parseCpu(limits?['cpu']) ?? _defaultCpuLimit;
      memoryBytes +=
          _parseMemoryBytes(limits?['memory']) ?? _defaultMemoryBytes;
    }
    if (containers.isEmpty) {
      cpuLimit = _defaultCpuLimit;
      memoryBytes = _defaultMemoryBytes;
    }
    var firstResources = containers.isEmpty
        ? null
        : containers.first['resources'] as Map?;
    return CloudRunServiceUsage(
      name: parts.last,
      location: parts.length >= 4 ? parts[parts.length - 3] : '',
      cpuLimit: cpuLimit,
      memoryBytes: memoryBytes,
      // No resources: the default (request based); resources set: only an
      // explicit `cpuIdle: true` (a false one is omitted from the answer).
      requestBased: firstResources == null || firstResources['cpuIdle'] == true,
      mountedBuckets: mountedBuckets,
    );
  }

  /// From [toJson]; a json without `mountedBuckets` (cached before it) has
  /// none.
  factory CloudRunServiceUsage.fromJson(Map<String, Object?> json) =>
      CloudRunServiceUsage(
        name: json['name'] as String,
        location: json['location'] as String,
        cpuLimit: (json['cpuLimit'] as num?)?.toDouble(),
        memoryBytes: (json['memoryBytes'] as num?)?.toInt(),
        requestBased: json['requestBased'] as bool? ?? true,
        requests: (json['requests'] as num?)?.toInt() ?? 0,
        billableSeconds: (json['billableSeconds'] as num?)?.toDouble() ?? 0,
        deleted: json['deleted'] as bool? ?? false,
        mountedBuckets: [
          for (var bucket in (json['mountedBuckets'] as List?) ?? const [])
            bucket as String,
        ],
      );

  /// Json form read back by [CloudRunServiceUsage.fromJson], `mountedBuckets`
  /// left out when empty.
  Map<String, Object?> toJson() => {
    'name': name,
    'location': location,
    'cpuLimit': ?cpuLimit,
    'memoryBytes': ?memoryBytes,
    'requestBased': requestBased,
    'requests': requests,
    'billableSeconds': billableSeconds,
    'deleted': deleted,
    if (mountedBuckets.isNotEmpty) 'mountedBuckets': mountedBuckets,
  };

  /// vCPU-seconds of the month to date: [cpuLimit] x [billableSeconds], null
  /// when the limit is unknown ([deleted]).
  double? get cpuSeconds {
    var limit = cpuLimit;
    return limit == null ? null : limit * billableSeconds;
  }

  /// GiB-seconds of the month to date: memory in GiB x [billableSeconds],
  /// null when the limit is unknown ([deleted]).
  double? get gibSeconds {
    var bytes = memoryBytes;
    return bytes == null ? null : bytes / _bytesPerGiB * billableSeconds;
  }

  /// A copy with the usage of the month.
  CloudRunServiceUsage _withUsage(int requests, double billableSeconds) =>
      CloudRunServiceUsage(
        name: name,
        location: location,
        cpuLimit: cpuLimit,
        memoryBytes: memoryBytes,
        requestBased: requestBased,
        requests: requests,
        billableSeconds: billableSeconds,
        mountedBuckets: mountedBuckets,
      );

  @override
  String toString() =>
      '$location/$name${deleted ? ' (deleted)' : ''} cpu $cpuLimit, '
      '$memoryBytes bytes, '
      '${requestBased ? 'request' : 'instance'} based, $requests requests, '
      '${billableSeconds}s'
      '${mountedBuckets.isEmpty ? '' : ', mounts ${mountedBuckets.join(', ')}'}';
}

/// vCPUs of a Cloud Run quantity (`1`, `0.5`, `1000m`), null when not
/// readable.
double? _parseCpu(Object? value) {
  var match = RegExp(r'^\s*([0-9.]+)\s*(m?)\s*$').firstMatch('${value ?? ''}');
  var number = double.tryParse(match?.group(1) ?? '');
  if (number == null) {
    return null;
  }
  return match!.group(2) == 'm' ? number / 1000 : number;
}

/// Bytes of a Kubernetes quantity (`512Mi`, `1Gi`, `2G`, `256M`, `1000000`),
/// null when not readable.
int? _parseMemoryBytes(Object? value) {
  var match = RegExp(
    r'^\s*([0-9.]+)\s*(Ki|Mi|Gi|Ti|k|K|M|G|T)?\s*$',
  ).firstMatch('${value ?? ''}');
  var number = double.tryParse(match?.group(1) ?? '');
  if (number == null) {
    return null;
  }
  const factors = {
    'Ki': 1 << 10,
    'Mi': 1 << 20,
    'Gi': 1 << 30,
    'Ti': 1 << 40,
    'k': 1000,
    'K': 1000,
    'M': 1000000,
    'G': 1000000000,
    'T': 1000000000000,
  };
  return (number * (factors[match!.group(2)] ?? 1)).round();
}

/// Sums the points of every series of a Monitoring answer per
/// `<location>/<service_name>` of the resource labels.
Map<String, num> _sumPerService(Map<String, Object?> json) {
  var sums = <String, num>{};
  for (var series in (json['timeSeries'] as List?) ?? const []) {
    var map = (series as Map).cast<String, Object?>();
    var labels = ((map['resource'] as Map?)?['labels'] as Map?)
        ?.cast<String, Object?>();
    var service = labels?['service_name'] as String?;
    if (service == null) {
      continue;
    }
    var key = '${labels?['location'] ?? ''}/$service';
    for (var point in (map['points'] as List?) ?? const []) {
      var number = metricPointNumber(point as Map);
      if (number != null) {
        sums[key] = (sums[key] ?? 0) + number;
      }
    }
  }
  return sums;
}

/// Cloud Run services and their usage (Cloud Run Admin API and Cloud
/// Monitoring).
extension FirebaseManagerClientCloudRunExt on FirebaseManagerClient {
  /// The Cloud Run services of [projectId] (every location, gen 2 Cloud
  /// Functions included) with their limits, the buckets they mount
  /// ([CloudRunServiceUsage.mountedBuckets]) and the usage of the Pacific
  /// month to [now] (UTC, now by default): requests and billable instance
  /// time (the `request_count` and `container/billable_instance_time`
  /// metrics, summed per service and location).
  ///
  /// Null when the Cloud Run Admin API is not enabled (see
  /// [isGoogleServiceDisabled]). A Cloud Monitoring API not enabled throws a
  /// [StateError] (the usage is unreadable, not "not used"), other errors are
  /// thrown (also with no listed service: deleted ones may be billed). A service without traffic has 0 requests and 0 seconds. A service
  /// seen only in the usage series (deleted this month, still billed) comes
  /// last with [CloudRunServiceUsage.deleted] true and unknown limits.
  ///
  /// The month is read as one Monitoring point (the alignment period is as
  /// long as the interval, from the Pacific month start to [now]), so the
  /// daylight saving changes of the month need no split.
  Future<List<CloudRunServiceUsage>?> getCloudRunUsage(
    String projectId, {
    DateTime? now,
  }) async {
    List<Map<String, Object?>> items;
    try {
      items = await listAll(
        '$_cloudRunUrl/projects/$projectId/locations/-/services',
        'services',
      );
    } on FirebaseRestException catch (e) {
      if (isGoogleServiceDisabled(e)) {
        return null;
      }
      rethrow;
    }
    var services = items.map(CloudRunServiceUsage.fromServiceJson).toList();
    var instant = (now ?? DateTime.now()).toUtc();
    var start = pacificMonthStart(instant);
    // Monitoring wants an alignment period of at least 60 seconds.
    var minEnd = start.add(const Duration(seconds: 60));
    var end = instant.isBefore(minEnd) ? minEnd : instant;
    var period = '${end.difference(start).inSeconds}s';

    Future<Map<String, num>> read(String metricType) async {
      try {
        return _sumPerService(
          await getMetricTimeSeries(
            projectId,
            metricType,
            start: start,
            end: end,
            alignmentPeriod: period,
            perSeriesAligner: 'ALIGN_SUM',
            crossSeriesReducer: 'REDUCE_SUM',
            groupByFields: [
              'resource.label.service_name',
              'resource.label.location',
            ],
          ),
        );
      } on FirebaseRestException catch (e, st) {
        if (isGoogleServiceDisabled(e)) {
          // Not "Cloud Run not used": the usage cannot be read.
          Error.throwWithStackTrace(
            StateError('Cloud Monitoring API not enabled: ${e.message}'),
            st,
          );
        }
        rethrow;
      }
    }

    var results = await Future.wait([
      read(_requestCountMetricType),
      read(_billableInstanceTimeMetricType),
    ]);
    var requests = results[0];
    var billable = results[1];
    var listed = {
      for (var service in services) '${service.location}/${service.name}',
    };
    return [
      for (var service in services)
        service._withUsage(
          (requests['${service.location}/${service.name}'] ?? 0).round(),
          (billable['${service.location}/${service.name}'] ?? 0).toDouble(),
        ),
      // Still billed: a service seen only in the series was deleted.
      for (var key in {...requests.keys, ...billable.keys})
        if (!listed.contains(key))
          CloudRunServiceUsage(
            // `<location>/<service>`, a location has no slash.
            name: key.substring(key.indexOf('/') + 1),
            location: key.substring(0, key.indexOf('/')),
            cpuLimit: null,
            memoryBytes: null,
            requests: (requests[key] ?? 0).round(),
            billableSeconds: (billable[key] ?? 0).toDouble(),
            deleted: true,
          ),
    ];
  }
}
