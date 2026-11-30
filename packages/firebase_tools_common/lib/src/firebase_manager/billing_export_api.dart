import 'package:pool/pool.dart';

import 'firebase_manager_client.dart';
import 'usage_time.dart';

/// BigQuery API url (v2).
const _bigQueryUrl = 'https://bigquery.googleapis.com/bigquery/v2';

/// Number of items asked per BigQuery list page.
const _listPageSize = 1000;

/// Number of rows asked per page of a query answer.
const _queryPageSize = 10000;

/// Time BigQuery waits for the job before answering `jobComplete: false`.
const _queryTimeoutMs = 30000;

/// The most bytes a costs query may bill (1 GiB): a wrong filter fails
/// instead of scanning the whole table.
const _queryMaximumBytesBilled = '1073741824';

/// Number of `jobs.getQueryResults` polls of a job not complete before giving
/// up (each waits up to [_queryTimeoutMs]).
const _maxQueryPolls = 20;

/// Days of the export partitions read before the first day of the invoice
/// month: a margin, the partitions (export time) are not cut on the Pacific
/// month.
const _partitionDaysBefore = 3;

/// Days after the first day of the next month of the last export partition
/// read: the invoice month's last costs (and adjustments) are exported days
/// after it ends.
const _partitionDaysAfter = 10;

/// The columns of [billingExportCostsQuery], in the order the parser reads
/// them.
const _costsColumns = [
  'project_id',
  'service_id',
  'service_description',
  'resource_name',
  'resource_global_name',
  'currency',
  'cost',
  'credits',
  'usage_end_time',
];

/// A table path a query can hold between backticks.
final _tablePathRegExp = RegExp(r'^[A-Za-z0-9_.-]+$');

/// A `YYYYMM` invoice month.
final _monthRegExp = RegExp(r'^(\d{4})(\d{2})$');

/// Prefix of the table id of the Cloud Billing detailed usage cost export
/// (`gcp_billing_export_resource_v1_<billing account id>`, `-` written `_`).
///
/// The standard export (`gcp_billing_export_v1_`) and the pricing export
/// (`cloud_pricing_export`) are not matched: they lack the resource.
const billingExportTablePrefix = 'gcp_billing_export_resource_v1_';

/// The billing account id (`000000-000000-000000`) of the detailed usage cost
/// export table [tableId], null when [tableId] is not such a table (see
/// [billingExportTablePrefix]).
String? billingAccountIdFromExportTableId(String tableId) {
  if (!tableId.startsWith(billingExportTablePrefix) ||
      tableId.length == billingExportTablePrefix.length) {
    return null;
  }
  return tableId
      .substring(billingExportTablePrefix.length)
      .replaceAll('_', '-');
}

/// The invoice month (`202611`) of the UTC instant [utc]: its Pacific month,
/// the month of the Cloud Billing invoices.
String billingInvoiceMonth(DateTime utc) =>
    pacificDay(utc.toUtc()).substring(0, 7).replaceAll('-', '');

/// The invoice month before [month] (`202611` gives `202610`, `202601` gives
/// `202512`). Throws an [ArgumentError] when [month] is not a `YYYYMM`
/// month.
String previousBillingInvoiceMonth(String month) {
  var (year, monthOfYear) = _parseMonth(month);
  return _formatMonth(DateTime.utc(year, monthOfYear - 1));
}

/// The year and month (1 to 12) of the `YYYYMM` [month], throws an
/// [ArgumentError] for another text.
(int, int) _parseMonth(String month) {
  var match = _monthRegExp.firstMatch(month);
  var monthOfYear = match == null ? 0 : int.parse(match.group(2)!);
  if (match == null || monthOfYear < 1 || monthOfYear > 12) {
    throw ArgumentError.value(month, 'month', 'not a YYYYMM month');
  }
  return (int.parse(match.group(1)!), monthOfYear);
}

String _two(int value) => value.toString().padLeft(2, '0');

/// `202611` for a date of November 2026.
String _formatMonth(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}${_two(date.month)}';

/// `2026-11-29`, a BigQuery DATE.
String _formatDate(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${_two(date.month)}-'
    '${_two(date.day)}';

/// The SQL reading the costs of an invoice month from the detailed usage
/// cost export [table], one row per project, service, resource and currency
/// (see [BilledCostRow]).
///
/// Read only (a `SELECT`), standard SQL with the named parameters `@month`
/// (STRING, `202611`), `@partitionStart` and `@partitionEnd` (DATE, the
/// export partitions read); no value but the table path is put in the text.
/// Throws an [ArgumentError] when the [BillingExportTable.path] holds
/// anything but letters, digits, `_`, `.` and `-`.
String billingExportCostsQuery(BillingExportTable table) {
  var path = table.path;
  if (!_tablePathRegExp.hasMatch(path)) {
    throw ArgumentError.value(path, 'table', 'not a plain table path');
  }
  return '''
SELECT
  project.id AS project_id,
  service.id AS service_id,
  service.description AS service_description,
  resource.name AS resource_name,
  resource.global_name AS resource_global_name,
  currency,
  SUM(cost) AS cost,
  SUM(IFNULL((SELECT SUM(c.amount) FROM UNNEST(credits) c), 0)) AS credits,
  MAX(usage_end_time) AS usage_end_time
FROM `$path`
WHERE invoice.month = @month
  AND DATE(_PARTITIONTIME) BETWEEN @partitionStart AND @partitionEnd
GROUP BY 1, 2, 3, 4, 5, 6''';
}

/// A Cloud Billing detailed usage cost export table found in BigQuery.
class BillingExportTable {
  /// Project holding the dataset.
  final String projectId;

  /// Dataset id.
  final String datasetId;

  /// Table id (starts with [billingExportTablePrefix]).
  final String tableId;

  /// Billing account the table exports (`000000-000000-000000`), see
  /// [billingAccountIdFromExportTableId].
  final String billingAccountId;

  /// Location of the dataset (`EU`, `US`, `europe-west1`), null when not
  /// reported. A query must run in it.
  final String? location;

  /// An export table.
  BillingExportTable({
    required this.projectId,
    required this.datasetId,
    required this.tableId,
    required this.billingAccountId,
    this.location,
  });

  /// From [toJson].
  factory BillingExportTable.fromJson(Map<String, Object?> json) =>
      BillingExportTable(
        projectId: json['projectId'] as String,
        datasetId: json['datasetId'] as String,
        tableId: json['tableId'] as String,
        billingAccountId: json['billingAccountId'] as String,
        location: json['location'] as String?,
      );

  /// Json form read back by [BillingExportTable.fromJson].
  Map<String, Object?> toJson() => {
    'projectId': projectId,
    'datasetId': datasetId,
    'tableId': tableId,
    'billingAccountId': billingAccountId,
    'location': ?location,
  };

  /// `project.dataset.table`, the form used in a query.
  String get path => '$projectId.$datasetId.$tableId';

  @override
  String toString() => path;
}

/// Result of [FirebaseManagerClientBillingExportExt.findBillingExportTables].
class BillingExportScan {
  /// The export tables found, in the order of the scanned projects, then of
  /// their datasets and tables as listed.
  final List<BillingExportTable> tables;

  /// Number of projects scanned (duplicates counted once).
  final int projectCount;

  /// Projects whose datasets could not be read (an error other than a
  /// BigQuery API not enabled): they contribute no table.
  final List<String> failedProjectIds;

  /// A scan result.
  BillingExportScan({
    required this.tables,
    required this.projectCount,
    required this.failedProjectIds,
  });
}

/// A row of [billingExportCostsQuery]: what a service (and one of its
/// resources) of a project was billed in the invoice month.
class BilledCostRow {
  /// Project id (`project.id`), null for a cost of the billing account
  /// itself (support, taxes, account level fees): never a project's.
  final String? projectId;

  /// Catalog service id (`service.id`, `152E-C115-5142` for Cloud Run, see
  /// `UsagePriceKey.serviceId`), empty when not exported.
  final String serviceId;

  /// Service name (`service.description`, `Cloud Run`), empty when not
  /// exported.
  final String serviceDescription;

  /// Resource name (`resource.name`, a Cloud Run service id), null when the
  /// cost has no resource.
  final String? resourceName;

  /// Resource global name (`resource.global_name`,
  /// `//run.googleapis.com/projects/<p>/locations/<l>/services/<s>`), null
  /// when the cost has no resource.
  final String? resourceGlobalName;

  /// Currency of [cost] and [credits] (`EUR`), the billing account's;
  /// empty when not exported.
  final String currency;

  /// Sum of `cost`, before the credits.
  final double cost;

  /// Sum of the `credits.amount` (free tiers, discounts, promotions): zero or
  /// negative.
  final double credits;

  /// A row; null [projectId] and [resourceName] are kept as such.
  BilledCostRow({
    this.projectId,
    required this.serviceId,
    required this.serviceDescription,
    this.resourceName,
    this.resourceGlobalName,
    required this.currency,
    required this.cost,
    required this.credits,
  });

  /// From [toJson].
  factory BilledCostRow.fromJson(Map<String, Object?> json) => BilledCostRow(
    projectId: json['projectId'] as String?,
    serviceId: json['serviceId'] as String,
    serviceDescription: json['serviceDescription'] as String,
    resourceName: json['resourceName'] as String?,
    resourceGlobalName: json['resourceGlobalName'] as String?,
    currency: json['currency'] as String,
    cost: (json['cost'] as num).toDouble(),
    credits: (json['credits'] as num).toDouble(),
  );

  /// The amount billed: [cost] plus [credits] (the credits are negative).
  double get net => cost + credits;

  /// Json form read back by [BilledCostRow.fromJson], a null field left
  /// out.
  Map<String, Object?> toJson() => {
    'projectId': ?projectId,
    'serviceId': serviceId,
    'serviceDescription': serviceDescription,
    'resourceName': ?resourceName,
    'resourceGlobalName': ?resourceGlobalName,
    'currency': currency,
    'cost': cost,
    'credits': credits,
  };

  @override
  String toString() =>
      'BilledCostRow($projectId, $serviceDescription, $resourceName, '
      '$net $currency)';
}

/// The costs of an invoice month read from a detailed usage cost export
/// table ([FirebaseManagerClientBillingExportExt.getBillingExportCosts]),
/// cached as json.
class BilledCosts {
  /// The export table read.
  final BillingExportTable table;

  /// Invoice month read (`202611`, see [billingInvoiceMonth]).
  final String month;

  /// When the costs were read (UTC).
  final DateTime readTime;

  /// The latest `usage_end_time` of the rows (UTC): the costs cover the
  /// usage up to it. Null without row.
  final DateTime? usageEndTime;

  /// Every row of the answer, the ones without project or resource
  /// included.
  final List<BilledCostRow> rows;

  /// The costs of [month], [readTime] and [usageEndTime] kept in UTC.
  BilledCosts({
    required this.table,
    required this.month,
    required DateTime readTime,
    DateTime? usageEndTime,
    required this.rows,
  }) : readTime = readTime.toUtc(),
       usageEndTime = usageEndTime?.toUtc();

  /// From [toJson].
  factory BilledCosts.fromJson(Map<String, Object?> json) {
    var usageEndTime = json['usageEndTime'] as String?;
    return BilledCosts(
      table: BillingExportTable.fromJson(
        (json['table'] as Map).cast<String, Object?>(),
      ),
      month: json['month'] as String,
      readTime: DateTime.parse(json['readTime'] as String),
      usageEndTime: usageEndTime == null ? null : DateTime.parse(usageEndTime),
      rows: [
        for (var row in (json['rows'] as List?) ?? const [])
          BilledCostRow.fromJson((row as Map).cast<String, Object?>()),
      ],
    );
  }

  /// The currency of every row (a billing account bills in one), null
  /// without row or when the rows differ: never a guessed currency.
  String? get currency {
    var currencies = {for (var row in rows) row.currency};
    return currencies.length == 1 ? currencies.single : null;
  }

  /// Json form read back by [BilledCosts.fromJson], a null [usageEndTime]
  /// left out.
  Map<String, Object?> toJson() => {
    'table': table.toJson(),
    'month': month,
    'readTime': readTime.toIso8601String(),
    'usageEndTime': ?usageEndTime?.toIso8601String(),
    'rows': [for (var row in rows) row.toJson()],
  };

  @override
  String toString() =>
      'BilledCosts($table, $month, ${rows.length} rows, to $usageEndTime)';
}

/// Throws a [FormatException] unless the `schema` of a query answer has the
/// columns of [billingExportCostsQuery], in order.
void _checkCostsSchema(Object? schema) {
  var fields = (schema is Map ? schema['fields'] : null) as List?;
  var names = [for (var field in fields ?? const []) (field as Map)['name']];
  var same = names.length == _costsColumns.length;
  for (var i = 0; same && i < names.length; i++) {
    same = names[i] == _costsColumns[i];
  }
  if (!same) {
    throw FormatException(
      'Unexpected costs columns $names, expected $_costsColumns',
    );
  }
}

/// A row of a query answer (`{f: [{v: ...}]}`, in the order of
/// [_costsColumns]) and its `usage_end_time`.
(BilledCostRow, DateTime?) _costRowFromCells(Object? row) {
  var cells = [
    for (var cell in ((row as Map)['f'] as List)) (cell as Map)['v'],
  ];
  if (cells.length != _costsColumns.length) {
    throw FormatException(
      'Unexpected costs row of ${cells.length} cells, expected '
      '${_costsColumns.length}',
    );
  }
  String? text(int index) => cells[index] as String?;
  // The cells are strings (`0.76`, `1.0E-6`, a TIMESTAMP in seconds
  // `1.7959392E9`), null kept.
  double? number(int index) => switch (cells[index]) {
    null => null,
    num value => value.toDouble(),
    var value => double.parse(value as String),
  };
  var endSeconds = number(8);
  return (
    BilledCostRow(
      projectId: text(0),
      serviceId: text(1) ?? '',
      serviceDescription: text(2) ?? '',
      resourceName: text(3),
      resourceGlobalName: text(4),
      currency: text(5) ?? '',
      cost: number(6) ?? 0,
      credits: number(7) ?? 0,
    ),
    endSeconds == null
        ? null
        : DateTime.fromMicrosecondsSinceEpoch(
            (endSeconds * Duration.microsecondsPerSecond).round(),
            isUtc: true,
          ),
  );
}

/// Cloud Billing export tables (BigQuery API).
extension FirebaseManagerClientBillingExportExt on FirebaseManagerClient {
  /// Finds the Cloud Billing detailed usage cost export tables
  /// ([billingExportTablePrefix]) in the datasets of [projectIds], reading at
  /// most [concurrency] BigQuery requests at once.
  ///
  /// A project whose BigQuery API is not enabled (see
  /// [isGoogleServiceDisabled]) holds no table and is not a failure. A
  /// request answered 429 is sent once more after [retryDelay]; any other
  /// error, or a second 429, puts the project in
  /// [BillingExportScan.failedProjectIds] and the scan goes on with the other
  /// projects.
  Future<BillingExportScan> findBillingExportTables(
    List<String> projectIds, {
    int concurrency = 4,
    Duration retryDelay = const Duration(seconds: 2),
  }) async {
    var ids = projectIds.toSet().toList();
    var pool = Pool(concurrency);
    try {
      var results = await Future.wait([
        for (var projectId in ids)
          _scanProject(
            projectId,
            pool,
            retryDelay,
          ).then<List<BillingExportTable>?>(
            (tables) => tables,
            onError: (Object _) => null,
          ),
      ]);
      return BillingExportScan(
        tables: [for (var tables in results) ...?tables],
        projectCount: ids.length,
        failedProjectIds: [
          for (var i = 0; i < ids.length; i++)
            if (results[i] == null) ids[i],
        ],
      );
    } finally {
      await pool.close();
    }
  }

  /// Reads the costs of the invoice [month] (`202611`, see
  /// [billingInvoiceMonth]) from the detailed usage cost export [table]: one
  /// read only BigQuery job ([billingExportCostsQuery]) run in the table's
  /// project and location, billing at most 1 GiB, every page of its answer
  /// read once. [now] (UTC) is the [BilledCosts.readTime], for tests.
  ///
  /// The export partitions read go from the month's first day minus 3 days
  /// to the next month's first day plus 10 days (`2026-10-29` to
  /// `2026-12-11` for `202611`).
  ///
  /// Throws an [ArgumentError] (before any request) for a bad [month] or
  /// table path, a [FirebaseRestException] as BigQuery answers it (403
  /// `Access Denied`, the bytes limit exceeded...), a [FormatException] for
  /// an answer of other columns (the `schema` of each page holding one, at
  /// least one page must) and a [StateError] when the job is still not
  /// complete after 20 polls.
  Future<BilledCosts> getBillingExportCosts(
    BillingExportTable table, {
    required String month,
    DateTime? now,
  }) async {
    var (year, monthOfYear) = _parseMonth(month);
    var query = billingExportCostsQuery(table);
    var readTime = (now ?? DateTime.now()).toUtc();
    var partitionStart = DateTime.utc(
      year,
      monthOfYear,
      1 - _partitionDaysBefore,
    );
    var partitionEnd = DateTime.utc(
      year,
      monthOfYear + 1,
      1 + _partitionDaysAfter,
    );
    Map<String, Object?> parameter(String name, String type, String value) => {
      'name': name,
      'parameterType': {'type': type},
      'parameterValue': {'value': value},
    };
    var answer = await sendJson(
      'POST',
      '$_bigQueryUrl/projects/${Uri.encodeComponent(table.projectId)}/queries',
      body: {
        'query': query,
        'useLegacySql': false,
        'parameterMode': 'NAMED',
        'queryParameters': [
          parameter('month', 'STRING', month),
          parameter('partitionStart', 'DATE', _formatDate(partitionStart)),
          parameter('partitionEnd', 'DATE', _formatDate(partitionEnd)),
        ],
        'location': ?table.location,
        'maxResults': _queryPageSize,
        'maximumBytesBilled': _queryMaximumBytesBilled,
        'timeoutMs': _queryTimeoutMs,
      },
    );
    var job = (answer['jobReference'] as Map?)?.cast<String, Object?>();
    var jobId = job?['jobId'] as String?;
    var jobProjectId = job?['projectId'] as String? ?? table.projectId;
    var location = job?['location'] as String? ?? table.location;
    var rows = <BilledCostRow>[];
    DateTime? usageEndTime;
    // The token of the next page, null until a complete answer gives one: a
    // poll of a job not complete asks again for the same page.
    String? pageToken;
    var polls = 0;
    // A page may leave the schema out: checked on each page holding it, at
    // least one must.
    var schemaChecked = false;
    while (true) {
      if (answer['jobComplete'] == true) {
        if (answer['schema'] case var schema?) {
          _checkCostsSchema(schema);
          schemaChecked = true;
        }
        for (var cells in (answer['rows'] as List?) ?? const []) {
          var (row, endTime) = _costRowFromCells(cells);
          rows.add(row);
          if (endTime != null &&
              (usageEndTime == null || endTime.isAfter(usageEndTime))) {
            usageEndTime = endTime;
          }
        }
        pageToken = answer['pageToken'] as String?;
        if (pageToken == null || pageToken.isEmpty) {
          break;
        }
      } else if (++polls > _maxQueryPolls) {
        throw StateError(
          'BigQuery job $jobId not complete after $_maxQueryPolls polls',
        );
      }
      if (jobId == null) {
        throw const FormatException('No jobReference.jobId in the answer');
      }
      var url =
          Uri.parse(
            '$_bigQueryUrl/projects/${Uri.encodeComponent(jobProjectId)}'
            '/queries/${Uri.encodeComponent(jobId)}',
          ).replace(
            queryParameters: {
              'location': ?location,
              'pageToken': ?pageToken,
              'maxResults': '$_queryPageSize',
              'timeoutMs': '$_queryTimeoutMs',
            },
          );
      answer = await sendJson('GET', url.toString());
    }
    if (!schemaChecked) {
      throw const FormatException('No schema in the costs query answer');
    }
    return BilledCosts(
      table: table,
      month: month,
      readTime: readTime,
      usageEndTime: usageEndTime,
      rows: rows,
    );
  }

  /// The export tables of one project, an empty list when BigQuery is
  /// disabled there, throws on another error.
  Future<List<BillingExportTable>> _scanProject(
    String projectId,
    Pool pool,
    Duration retryDelay,
  ) async {
    try {
      var tables = <BillingExportTable>[];
      var datasets = await _listBigQuery(
        '$_bigQueryUrl/projects/${Uri.encodeComponent(projectId)}/datasets'
            '?all=true',
        'datasets',
        pool,
        retryDelay,
      );
      for (var dataset in datasets) {
        var reference = (dataset['datasetReference'] as Map?)
            ?.cast<String, Object?>();
        var datasetId = reference?['datasetId'] as String?;
        if (datasetId == null) {
          continue;
        }
        var datasetProjectId = reference?['projectId'] as String? ?? projectId;
        var location = dataset['location'] as String?;
        var items = await _listBigQuery(
          '$_bigQueryUrl/projects/${Uri.encodeComponent(datasetProjectId)}'
              '/datasets/${Uri.encodeComponent(datasetId)}/tables?',
          'tables',
          pool,
          retryDelay,
        );
        for (var item in items) {
          var table = (item['tableReference'] as Map?)?.cast<String, Object?>();
          var tableId = table?['tableId'] as String?;
          var billingAccountId = tableId == null
              ? null
              : billingAccountIdFromExportTableId(tableId);
          if (tableId == null || billingAccountId == null) {
            continue;
          }
          tables.add(
            BillingExportTable(
              projectId: table?['projectId'] as String? ?? datasetProjectId,
              datasetId: table?['datasetId'] as String? ?? datasetId,
              tableId: tableId,
              billingAccountId: billingAccountId,
              location: location,
            ),
          );
        }
      }
      return tables;
    } on FirebaseRestException catch (e) {
      if (isGoogleServiceDisabled(e)) {
        return const [];
      }
      rethrow;
    }
  }

  /// Every item of the BigQuery list [url] (which already holds a `?`), read
  /// with `maxResults` and `pageToken`.
  Future<List<Map<String, Object?>>> _listBigQuery(
    String url,
    String field,
    Pool pool,
    Duration retryDelay,
  ) async {
    var items = <Map<String, Object?>>[];
    String? pageToken;
    do {
      var pageUrl =
          '$url${url.endsWith('?') ? '' : '&'}'
          'maxResults=$_listPageSize'
          '${pageToken == null ? '' : '&pageToken=${Uri.encodeQueryComponent(pageToken)}'}';
      var map = await _getWithRetry(pageUrl, pool, retryDelay);
      items.addAll(
        ((map[field] as List?) ?? const []).map(
          (item) => (item as Map).cast<String, Object?>(),
        ),
      );
      pageToken = map['nextPageToken'] as String?;
    } while (pageToken != null && pageToken.isNotEmpty);
    return items;
  }

  /// A GET taking one slot of [pool], sent once more after [retryDelay] when
  /// answered 429 (the delay is waited without holding the slot).
  Future<Map<String, Object?>> _getWithRetry(
    String url,
    Pool pool,
    Duration retryDelay,
  ) async {
    try {
      return await pool.withResource(() => sendJson('GET', url));
    } on FirebaseRestException catch (e) {
      if (e.statusCode != 429) {
        rethrow;
      }
    }
    await Future<void>.delayed(retryDelay);
    return pool.withResource(() => sendJson('GET', url));
  }
}
