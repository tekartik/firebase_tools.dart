import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';
import 'package:test/test.dart';

const _exportTableId = 'gcp_billing_export_resource_v1_000000_000000_000000';

Map<String, Object?> _dataset(
  String projectId,
  String datasetId, {
  String? location,
}) => {
  'kind': 'bigquery#dataset',
  'id': '$projectId:$datasetId',
  'datasetReference': {'datasetId': datasetId, 'projectId': projectId},
  'location': ?location,
};

Map<String, Object?> _table(
  String projectId,
  String datasetId,
  String tableId,
) => {
  'kind': 'bigquery#table',
  'id': '$projectId:$datasetId.$tableId',
  'tableReference': {
    'projectId': projectId,
    'datasetId': datasetId,
    'tableId': tableId,
  },
  'type': 'TABLE',
  'creationTime': '1760000000000',
};

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);

http.Response _error(int status, String message, String reason) => _json({
  'error': {
    'code': status,
    'message': message,
    'status': reason,
    'details': [
      {'reason': reason},
    ],
  },
}, status);

http.Response _disabled() => _error(
  403,
  'BigQuery API has not been used in project 123 before or it is disabled.',
  'SERVICE_DISABLED',
);

http.Response _denied() =>
    _error(403, 'Permission bigquery.datasets.get denied', 'PERMISSION_DENIED');

void main() {
  FirebaseManagerClient clientOf(
    FutureOr<http.Response> Function(http.Request request) handler,
  ) => FirebaseManagerClient(
    tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
    client: MockClient((request) async => handler(request)),
  );

  group('billingAccountIdFromExportTableId', () {
    test('detailed export table', () {
      expect(
        billingAccountIdFromExportTableId(_exportTableId),
        '000000-000000-000000',
      );
      expect(billingExportTablePrefix, 'gcp_billing_export_resource_v1_');
    });
    test('other tables', () {
      expect(
        billingAccountIdFromExportTableId(
          'gcp_billing_export_v1_000000_000000_000000',
        ),
        isNull,
      );
      expect(billingAccountIdFromExportTableId('cloud_pricing_export'), isNull);
      expect(
        billingAccountIdFromExportTableId(billingExportTablePrefix),
        isNull,
      );
      expect(billingAccountIdFromExportTableId('my_table'), isNull);
    });
  });

  group('find billing export tables', () {
    test('three projects', () async {
      var urls = <Uri>[];
      var c = clientOf((request) {
        urls.add(request.url);
        expect(request.method, 'GET');
        var segments = request.url.pathSegments;
        // /bigquery/v2/projects/<p>/datasets[/<d>/tables]
        var project = segments[3];
        if (project == 'my-disabled-project') {
          return _disabled();
        }
        if (project == 'my-denied-project') {
          return _denied();
        }
        if (segments.length == 5) {
          return _json({
            'kind': 'bigquery#datasetList',
            'datasets': [
              _dataset('my-project', 'my_dataset_a', location: 'US'),
              _dataset('my-project', 'my_dataset_b', location: 'EU'),
            ],
          });
        }
        if (segments[5] == 'my_dataset_a') {
          return _json({
            'tables': [_table('my-project', 'my_dataset_a', 'my_table')],
          });
        }
        return _json({
          'tables': [
            _table('my-project', 'my_dataset_b', 'cloud_pricing_export'),
            _table('my-project', 'my_dataset_b', _exportTableId),
            _table(
              'my-project',
              'my_dataset_b',
              'gcp_billing_export_v1_000000_000000_000000',
            ),
          ],
        });
      });
      var scan = await c.findBillingExportTables([
        'my-project',
        'my-disabled-project',
        'my-denied-project',
      ]);
      expect(scan.projectCount, 3);
      expect(scan.failedProjectIds, ['my-denied-project']);
      expect(scan.tables, hasLength(1));
      var table = scan.tables.single;
      expect(table.projectId, 'my-project');
      expect(table.datasetId, 'my_dataset_b');
      expect(table.tableId, _exportTableId);
      expect(table.billingAccountId, '000000-000000-000000');
      expect(table.location, 'EU');
      expect(table.path, 'my-project.my_dataset_b.$_exportTableId');
      var first = urls.firstWhere((url) => url.path.endsWith('/datasets'));
      expect(first.host, 'bigquery.googleapis.com');
      expect(first.queryParameters['all'], 'true');
      expect(first.queryParameters['maxResults'], isNotNull);
    });

    test('paginated datasets and tables are read once', () async {
      var c = clientOf((request) {
        var segments = request.url.pathSegments;
        var token = request.url.queryParameters['pageToken'];
        if (segments.length == 5) {
          return token == null
              ? _json({
                  'datasets': [_dataset('my-project', 'my_dataset_a')],
                  'nextPageToken': 'next',
                })
              : _json({
                  'datasets': [_dataset('my-project', 'my_dataset_b')],
                });
        }
        var datasetId = segments[5];
        return token == null
            ? _json({
                'tables': [_table('my-project', datasetId, 'my_table')],
                'nextPageToken': 'next',
              })
            : _json({
                'tables': [_table('my-project', datasetId, _exportTableId)],
              });
      });
      var scan = await c.findBillingExportTables(['my-project']);
      expect(scan.failedProjectIds, isEmpty);
      expect(scan.tables.map((t) => t.datasetId), [
        'my_dataset_a',
        'my_dataset_b',
      ]);
      expect(scan.tables.first.location, isNull);
    });

    test('a 429 is retried once', () async {
      var calls = 0;
      var c = clientOf((request) {
        if (request.url.pathSegments.length == 5) {
          calls++;
          if (calls == 1) {
            return _error(429, 'Too many requests', 'RESOURCE_EXHAUSTED');
          }
          return _json({
            'datasets': [_dataset('my-project', 'my_dataset', location: 'EU')],
          });
        }
        return _json({
          'tables': [_table('my-project', 'my_dataset', _exportTableId)],
        });
      });
      var scan = await c.findBillingExportTables([
        'my-project',
      ], retryDelay: Duration.zero);
      expect(calls, 2);
      expect(scan.failedProjectIds, isEmpty);
      expect(scan.tables, hasLength(1));
    });

    test('a 429 twice is a failure', () async {
      var calls = 0;
      var c = clientOf((request) {
        calls++;
        return _error(429, 'Too many requests', 'RESOURCE_EXHAUSTED');
      });
      var scan = await c.findBillingExportTables([
        'my-project',
      ], retryDelay: Duration.zero);
      expect(calls, 2);
      expect(scan.projectCount, 1);
      expect(scan.failedProjectIds, ['my-project']);
      expect(scan.tables, isEmpty);
    });

    test('a failure keeps the other projects', () async {
      var c = clientOf((request) {
        var segments = request.url.pathSegments;
        if (segments[3] == 'my-failing-project') {
          return _denied();
        }
        if (segments.length == 5) {
          return _json({
            'datasets': [_dataset(segments[3], 'my_dataset')],
          });
        }
        return _json({
          'tables': [_table(segments[3], 'my_dataset', _exportTableId)],
        });
      });
      var scan = await c.findBillingExportTables([
        'my-project-a',
        'my-failing-project',
        'my-project-b',
      ]);
      expect(scan.failedProjectIds, ['my-failing-project']);
      expect(scan.tables.map((t) => t.projectId), [
        'my-project-a',
        'my-project-b',
      ]);
    });

    test('never more than concurrency requests at once', () async {
      var running = 0;
      var maxRunning = 0;
      var c = clientOf((request) async {
        running++;
        if (running > maxRunning) {
          maxRunning = running;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
        running--;
        return _json(<String, Object?>{});
      });
      var scan = await c.findBillingExportTables([
        for (var i = 0; i < 10; i++) 'my-project-$i',
      ], concurrency: 3);
      expect(scan.failedProjectIds, isEmpty);
      expect(scan.projectCount, 10);
      expect(maxRunning, 3);
    });
  });

  test('BillingExportTable json round trip', () {
    var table = BillingExportTable(
      projectId: 'my-project',
      datasetId: 'my_dataset',
      tableId: _exportTableId,
      billingAccountId: '000000-000000-000000',
      location: 'EU',
    );
    var json = jsonDecode(jsonEncode(table.toJson())) as Map<String, Object?>;
    var back = BillingExportTable.fromJson(json);
    expect(back.toJson(), table.toJson());
    expect(back.path, table.path);
    expect(back.location, 'EU');
    var noLocation = BillingExportTable(
      projectId: 'my-project',
      datasetId: 'my_dataset',
      tableId: _exportTableId,
      billingAccountId: '000000-000000-000000',
    );
    expect(noLocation.toJson().containsKey('location'), isFalse);
    expect(BillingExportTable.fromJson(noLocation.toJson()).location, isNull);
  });

  group('billing invoice month', () {
    test('billingInvoiceMonth is the Pacific month', () {
      expect(billingInvoiceMonth(DateTime.utc(2026, 11, 15, 12)), '202611');
      // 23:59 PST on November 30.
      expect(billingInvoiceMonth(DateTime.utc(2026, 12, 1, 7, 59)), '202611');
      expect(billingInvoiceMonth(DateTime.utc(2026, 12, 1, 8)), '202612');
      // 23:59 PDT on June 30.
      expect(billingInvoiceMonth(DateTime.utc(2026, 7, 1, 6, 59)), '202606');
      expect(billingInvoiceMonth(DateTime.utc(2026, 1, 1, 8)), '202601');
    });
    test('previousBillingInvoiceMonth', () {
      expect(previousBillingInvoiceMonth('202611'), '202610');
      expect(previousBillingInvoiceMonth('202601'), '202512');
      expect(previousBillingInvoiceMonth('202612'), '202611');
    });
    test('a bad month throws', () {
      for (var month in ['2026-11', '202613', '202600', '20261', 'abcdef']) {
        expect(
          () => previousBillingInvoiceMonth(month),
          throwsArgumentError,
          reason: month,
        );
      }
    });
  });

  group('billingExportCostsQuery', () {
    test('named parameters and the path only', () {
      var sql = billingExportCostsQuery(_costsTable());
      expect(sql, contains('`my-project.billing_export.$_exportTableId`'));
      expect(sql, contains('invoice.month = @month'));
      expect(
        sql,
        contains(
          'DATE(_PARTITIONTIME) BETWEEN @partitionStart AND @partitionEnd',
        ),
      );
      expect(sql, contains('GROUP BY 1, 2, 3, 4, 5, 6'));
      // No month or date literal.
      expect(sql, isNot(contains('2026')));
      expect(sql, isNot(contains('2025')));
      expect(sql, isNot(contains("'")));
      // Every column aliased, in the order the parser reads.
      var creditsColumn =
          'SUM(IFNULL((SELECT SUM(c.amount) FROM UNNEST(credits) c), 0)) '
          'AS credits';
      var aliases = [
        'project.id AS project_id',
        'service.id AS service_id',
        'service.description AS service_description',
        'resource.name AS resource_name',
        'resource.global_name AS resource_global_name',
        'currency',
        'SUM(cost) AS cost',
        creditsColumn,
        'MAX(usage_end_time) AS usage_end_time',
      ];
      var index = 0;
      for (var alias in aliases) {
        var found = sql.indexOf(alias, index);
        expect(found, greaterThanOrEqualTo(0), reason: alias);
        index = found + alias.length;
      }
      expect(sql.indexOf('FROM `'), greaterThan(index));
    });
    test('a path outside [A-Za-z0-9_.-] throws', () {
      for (var datasetId in [
        'billing export',
        'billing_export`; DROP TABLE x; --',
        "billing_export'",
        'billing:export',
        'billing\nexport',
      ]) {
        expect(
          () => billingExportCostsQuery(_costsTable(datasetId: datasetId)),
          throwsArgumentError,
          reason: datasetId,
        );
      }
    });
  });

  group('getBillingExportCosts', () {
    test('request', () async {
      var requests = <http.Request>[];
      var c = clientOf((request) {
        requests.add(request);
        return _json(_queryAnswer(rows: [_cloudRunRow]));
      });
      var costs = await c.getBillingExportCosts(
        _costsTable(),
        month: '202611',
        now: DateTime.utc(2026, 11, 30, 10),
      );
      expect(requests, hasLength(1));
      var request = requests.single;
      expect(request.method, 'POST');
      expect(
        request.url.toString(),
        'https://bigquery.googleapis.com/bigquery/v2/projects/my-project/queries',
      );
      var body = jsonDecode(request.body) as Map<String, Object?>;
      expect(body['query'], billingExportCostsQuery(_costsTable()));
      expect(body['useLegacySql'], false);
      expect(body['parameterMode'], 'NAMED');
      expect(body['queryParameters'], [
        {
          'name': 'month',
          'parameterType': {'type': 'STRING'},
          'parameterValue': {'value': '202611'},
        },
        {
          'name': 'partitionStart',
          'parameterType': {'type': 'DATE'},
          'parameterValue': {'value': '2026-10-29'},
        },
        {
          'name': 'partitionEnd',
          'parameterType': {'type': 'DATE'},
          'parameterValue': {'value': '2026-12-11'},
        },
      ]);
      expect(body['location'], 'EU');
      expect(body['maxResults'], 10000);
      expect(body['maximumBytesBilled'], '1073741824');
      expect(body['timeoutMs'], 30000);
      expect(costs.month, '202611');
      expect(costs.readTime, DateTime.utc(2026, 11, 30, 10));
      expect(costs.table.toJson(), _costsTable().toJson());
      expect(costs.rows, hasLength(1));
    });

    test('partition window across the year', () async {
      Map<String, Object?>? body;
      var c = clientOf((request) {
        body = jsonDecode(request.body) as Map<String, Object?>;
        return _json(_queryAnswer());
      });
      await c.getBillingExportCosts(_costsTable(), month: '202601');
      expect(
        [
          for (var parameter in body!['queryParameters'] as List)
            ((parameter as Map)['parameterValue'] as Map)['value'],
        ],
        ['202601', '2025-12-29', '2026-02-11'],
      );
      await c.getBillingExportCosts(_costsTable(), month: '202612');
      expect(
        [
          for (var parameter in body!['queryParameters'] as List)
            ((parameter as Map)['parameterValue'] as Map)['value'],
        ],
        ['202612', '2026-11-28', '2027-01-11'],
      );
    });

    test('no location', () async {
      var urls = <Uri>[];
      Map<String, Object?>? body;
      var c = clientOf((request) {
        urls.add(request.url);
        if (request.method == 'POST') {
          body = jsonDecode(request.body) as Map<String, Object?>;
          return _json(_queryAnswer(complete: false, location: null));
        }
        return _json(_queryAnswer(rows: [_cloudRunRow], location: null));
      });
      var costs = await c.getBillingExportCosts(
        _costsTable(location: null),
        month: '202611',
      );
      expect(body!.containsKey('location'), isFalse);
      expect(urls.last.queryParameters.containsKey('location'), isFalse);
      expect(costs.rows, hasLength(1));
    });

    test('a bad month or path sends nothing', () async {
      var calls = 0;
      var c = clientOf((request) {
        calls++;
        return _json(_queryAnswer());
      });
      await expectLater(
        c.getBillingExportCosts(_costsTable(), month: '2026-11'),
        throwsArgumentError,
      );
      await expectLater(
        c.getBillingExportCosts(
          _costsTable(datasetId: 'billing export'),
          month: '202611',
        ),
        throwsArgumentError,
      );
      expect(calls, 0);
    });

    test('an answer of two pages', () async {
      var urls = <Uri>[];
      var c = clientOf((request) {
        urls.add(request.url);
        if (request.method == 'POST') {
          return _json(
            _queryAnswer(
              rows: [_cloudRunRow, _firestoreRow],
              pageToken: 'page_2',
              totalRows: 3,
            ),
          );
        }
        return _json(
          _queryAnswer(rows: [_accountRow], totalRows: 3, kind: _resultsKind),
        );
      });
      var costs = await c.getBillingExportCosts(_costsTable(), month: '202611');
      expect(urls, hasLength(2));
      var next = urls.last;
      expect(next.host, 'bigquery.googleapis.com');
      expect(next.path, '/bigquery/v2/projects/my-project/queries/job_1');
      expect(next.queryParameters['location'], 'EU');
      expect(next.queryParameters['pageToken'], 'page_2');
      expect(next.queryParameters['maxResults'], '10000');
      expect(costs.rows.map((row) => row.serviceId), [
        _cloudRunServiceId,
        _firestoreServiceId,
        'AAAA-BBBB-CCCC',
      ]);
    });

    test('jobComplete false first, then two pages', () async {
      var urls = <Uri>[];
      var c = clientOf((request) {
        urls.add(request.url);
        if (request.method == 'POST') {
          return _json(_queryAnswer(complete: false));
        }
        var pageToken = request.url.queryParameters['pageToken'];
        if (pageToken == null) {
          if (urls.length == 2) {
            return _json(_queryAnswer(complete: false, kind: _resultsKind));
          }
          return _json(
            _queryAnswer(
              rows: [_cloudRunRow],
              pageToken: 'page_2',
              totalRows: 3,
              kind: _resultsKind,
            ),
          );
        }
        expect(pageToken, 'page_2');
        return _json(
          _queryAnswer(
            rows: [_firestoreRow, _accountRow],
            totalRows: 3,
            kind: _resultsKind,
          ),
        );
      });
      var costs = await c.getBillingExportCosts(_costsTable(), month: '202611');
      expect(urls.map((url) => url.queryParameters['pageToken']), [
        null,
        null,
        null,
        'page_2',
      ]);
      expect(urls.skip(1).map((url) => url.path).toSet(), {
        '/bigquery/v2/projects/my-project/queries/job_1',
      });
      expect(costs.rows.map((row) => row.serviceId), [
        _cloudRunServiceId,
        _firestoreServiceId,
        'AAAA-BBBB-CCCC',
      ]);
    });

    test('a job never complete fails', () async {
      var calls = 0;
      var c = clientOf((request) {
        calls++;
        return _json(_queryAnswer(complete: false));
      });
      await expectLater(
        c.getBillingExportCosts(_costsTable(), month: '202611'),
        throwsStateError,
      );
      // The query, then 20 polls.
      expect(calls, 21);
    });

    test('rows, nulls kept, numbers and the latest usage end', () async {
      var c = clientOf(
        (request) => _json(
          _queryAnswer(rows: [_cloudRunRow, _firestoreRow, _accountRow]),
        ),
      );
      var costs = await c.getBillingExportCosts(_costsTable(), month: '202611');
      expect(costs.rows, hasLength(3));
      var cloudRun = costs.rows[0];
      expect(cloudRun.projectId, 'my-project');
      expect(cloudRun.serviceId, _cloudRunServiceId);
      expect(cloudRun.serviceDescription, 'Cloud Run');
      expect(cloudRun.resourceName, 'my-service');
      expect(cloudRun.resourceGlobalName, _cloudRunGlobalName);
      expect(cloudRun.currency, 'EUR');
      expect(cloudRun.cost, 0.76);
      expect(cloudRun.credits, -0.5);
      expect(cloudRun.net, closeTo(0.26, 1e-9));
      var firestore = costs.rows[1];
      expect(firestore.projectId, 'my-project');
      expect(firestore.resourceName, isNull);
      expect(firestore.resourceGlobalName, isNull);
      expect(firestore.cost, 1.0e-6);
      expect(firestore.credits, 0);
      var account = costs.rows[2];
      expect(account.projectId, isNull);
      expect(account.resourceName, isNull);
      expect(account.serviceDescription, 'Tax');
      expect(account.cost, 0.15);
      expect(costs.usageEndTime, DateTime.utc(2026, 11, 29, 8));
      expect(costs.usageEndTime!.isUtc, isTrue);
      expect(costs.currency, 'EUR');
    });

    test('no row', () async {
      var c = clientOf((request) => _json(_queryAnswer()));
      var costs = await c.getBillingExportCosts(
        _costsTable(),
        month: '202612',
        now: DateTime.utc(2026, 12, 1, 9),
      );
      expect(costs.rows, isEmpty);
      expect(costs.usageEndTime, isNull);
      expect(costs.currency, isNull);
      expect(costs.month, '202612');
    });

    test('unexpected columns fail', () async {
      var c = clientOf((request) {
        var answer = _queryAnswer(rows: [_cloudRunRow]);
        answer['schema'] = {
          'fields': [
            for (var field in _costsFields)
              if (field['name'] == 'credits')
                {...field, 'name': 'f7_'}
              else
                field,
          ],
        };
        return _json(answer);
      });
      await expectLater(
        c.getBillingExportCosts(_costsTable(), month: '202611'),
        throwsFormatException,
      );
    });

    test('a page without schema still reads, one schema needed', () async {
      var c = clientOf((request) {
        if (request.method == 'POST') {
          return _json(
            _queryAnswer(
              rows: [_cloudRunRow, _firestoreRow],
              pageToken: 'page_2',
              totalRows: 3,
            ),
          );
        }
        // The second page leaves the schema out.
        return _json(
          _queryAnswer(
            rows: [_accountRow],
            totalRows: 3,
            kind: _resultsKind,
            schema: false,
          ),
        );
      });
      var costs = await c.getBillingExportCosts(_costsTable(), month: '202611');
      expect(costs.rows.map((row) => row.serviceId), [
        _cloudRunServiceId,
        _firestoreServiceId,
        'AAAA-BBBB-CCCC',
      ]);

      // No page with a schema: the columns are unknown.
      var none = clientOf(
        (request) => _json(_queryAnswer(rows: [_cloudRunRow], schema: false)),
      );
      await expectLater(
        none.getBillingExportCosts(_costsTable(), month: '202611'),
        throwsFormatException,
      );
    });

    test('a 403 Access Denied is thrown as is', () async {
      var c = clientOf(
        (request) => _error(
          403,
          'Access Denied: Table my-project:billing_export.$_exportTableId: '
              'User does not have permission to query table '
              'my-project:billing_export.$_exportTableId.',
          'PERMISSION_DENIED',
        ),
      );
      await expectLater(
        c.getBillingExportCosts(_costsTable(), month: '202611'),
        throwsA(
          isA<FirebaseRestException>()
              .having((e) => e.statusCode, 'statusCode', 403)
              .having((e) => e.message, 'message', startsWith('Access Denied'))
              .having(isGoogleServiceDisabled, 'disabled', isFalse),
        ),
      );
    });
  });

  group('billed costs', () {
    test('currency', () {
      BilledCostRow row(String currency) => BilledCostRow(
        projectId: 'my-project',
        serviceId: _cloudRunServiceId,
        serviceDescription: 'Cloud Run',
        currency: currency,
        cost: 1,
        credits: 0,
      );
      BilledCosts costs(List<BilledCostRow> rows) => BilledCosts(
        table: _costsTable(),
        month: '202611',
        readTime: DateTime.utc(2026, 11, 30),
        rows: rows,
      );
      expect(costs([]).currency, isNull);
      expect(costs([row('EUR'), row('EUR')]).currency, 'EUR');
      expect(costs([row('EUR'), row('USD')]).currency, isNull);
    });

    test('json round trips', () {
      var row = BilledCostRow(
        projectId: 'my-project',
        serviceId: _cloudRunServiceId,
        serviceDescription: 'Cloud Run',
        resourceName: 'my-service',
        resourceGlobalName: '//run.googleapis.com/my-service',
        currency: 'EUR',
        cost: 0.76,
        credits: -0.5,
      );
      var accountRow = BilledCostRow(
        serviceId: 'AAAA-BBBB-CCCC',
        serviceDescription: 'Tax',
        currency: 'EUR',
        cost: 1,
        credits: 0,
      );
      Map<String, Object?> reencode(Map<String, Object?> json) =>
          jsonDecode(jsonEncode(json)) as Map<String, Object?>;
      var rowBack = BilledCostRow.fromJson(reencode(row.toJson()));
      expect(rowBack.toJson(), row.toJson());
      expect(rowBack.net, closeTo(0.26, 1e-9));
      var accountJson = accountRow.toJson();
      expect(accountJson.containsKey('projectId'), isFalse);
      expect(accountJson.containsKey('resourceName'), isFalse);
      var accountBack = BilledCostRow.fromJson(reencode(accountJson));
      expect(accountBack.projectId, isNull);
      expect(accountBack.resourceName, isNull);
      expect(accountBack.resourceGlobalName, isNull);
      expect(accountBack.cost, 1.0);

      var costs = BilledCosts(
        table: _costsTable(),
        month: '202611',
        readTime: DateTime.utc(2026, 11, 30, 10),
        usageEndTime: DateTime.utc(2026, 11, 29, 8),
        rows: [row, accountRow],
      );
      var back = BilledCosts.fromJson(reencode(costs.toJson()));
      expect(back.toJson(), costs.toJson());
      expect(back.readTime, costs.readTime);
      expect(back.readTime.isUtc, isTrue);
      expect(back.usageEndTime, DateTime.utc(2026, 11, 29, 8));
      expect(back.table.path, _costsTable().path);
      expect(back.rows, hasLength(2));
      expect(back.currency, 'EUR');

      var empty = BilledCosts(
        table: _costsTable(),
        month: '202612',
        readTime: DateTime.utc(2026, 12, 1, 9),
        rows: const [],
      );
      expect(empty.toJson().containsKey('usageEndTime'), isFalse);
      var emptyBack = BilledCosts.fromJson(reencode(empty.toJson()));
      expect(emptyBack.usageEndTime, isNull);
      expect(emptyBack.rows, isEmpty);
      expect(emptyBack.month, '202612');
    });
  });
}

const _cloudRunServiceId = '152E-C115-5142';
const _firestoreServiceId = 'EE2C-7FAC-5E08';
const _cloudRunGlobalName =
    '//run.googleapis.com/projects/my-project/locations/europe-west1/'
    'services/my-service';
const _resultsKind = 'bigquery#getQueryResultsResponse';

BillingExportTable _costsTable({
  String datasetId = 'billing_export',
  String? location = 'EU',
}) => BillingExportTable(
  projectId: 'my-project',
  datasetId: datasetId,
  tableId: _exportTableId,
  billingAccountId: '000000-000000-000000',
  location: location,
);

/// The schema of the answer of `billingExportCostsQuery`.
const _costsFields = <Map<String, Object?>>[
  {'name': 'project_id', 'type': 'STRING', 'mode': 'NULLABLE'},
  {'name': 'service_id', 'type': 'STRING', 'mode': 'NULLABLE'},
  {'name': 'service_description', 'type': 'STRING', 'mode': 'NULLABLE'},
  {'name': 'resource_name', 'type': 'STRING', 'mode': 'NULLABLE'},
  {'name': 'resource_global_name', 'type': 'STRING', 'mode': 'NULLABLE'},
  {'name': 'currency', 'type': 'STRING', 'mode': 'NULLABLE'},
  {'name': 'cost', 'type': 'FLOAT', 'mode': 'NULLABLE'},
  {'name': 'credits', 'type': 'FLOAT', 'mode': 'NULLABLE'},
  {'name': 'usage_end_time', 'type': 'TIMESTAMP', 'mode': 'NULLABLE'},
];

/// A BigQuery row: every cell a string or null.
Map<String, Object?> _costCells(List<String?> values) => {
  'f': [
    for (var value in values) {'v': value},
  ],
};

final _cloudRunRow = _costCells([
  'my-project',
  _cloudRunServiceId,
  'Cloud Run',
  'my-service',
  _cloudRunGlobalName,
  'EUR',
  '0.76',
  '-0.5',
  // 2026-11-29T07:00:00Z
  '1.7959356E9',
]);

final _firestoreRow = _costCells([
  'my-project',
  _firestoreServiceId,
  'Cloud Firestore',
  null,
  null,
  'EUR',
  '1.0E-6',
  '0.0',
  // 2026-11-29T08:00:00Z, the latest.
  '1.7959392E9',
]);

/// A cost of the account, without project nor resource.
final _accountRow = _costCells([
  null,
  'AAAA-BBBB-CCCC',
  'Tax',
  null,
  null,
  'EUR',
  '0.15',
  '0',
  // 2026-11-28T08:00:00Z
  '1.7958528E9',
]);

/// A `jobs.query` (or with [kind] `jobs.getQueryResults`) answer of the job
/// `job_1`, complete ones with the schema unless [schema] is false.
Map<String, Object?> _queryAnswer({
  bool complete = true,
  List<Map<String, Object?>>? rows,
  String? pageToken,
  int? totalRows,
  String? location = 'EU',
  String kind = 'bigquery#queryResponse',
  bool schema = true,
}) => {
  'kind': kind,
  'jobReference': {
    'projectId': 'my-project',
    'jobId': 'job_1',
    'location': ?location,
  },
  'jobComplete': complete,
  if (complete) ...{
    if (schema) 'schema': {'fields': _costsFields},
    'totalRows': '${totalRows ?? rows?.length ?? 0}',
    'totalBytesProcessed': '123456',
    'cacheHit': false,
  },
  'rows': ?rows,
  'pageToken': ?pageToken,
};
