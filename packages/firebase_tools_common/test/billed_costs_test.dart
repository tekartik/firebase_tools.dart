import 'package:tekartik_firebase_tools_common/firebase_manager.dart';
import 'package:test/test.dart';

const _firestoreId = 'EE2C-7FAC-5E08';
const _cloudRunId = '152E-C115-5142';
const _schedulerId = '1F14-4801-0E16';
const _artifactRegistryId = '149C-F9EC-3994';
const _storageId = '95FF-2EF5-5EA1';

BilledCostRow _row(
  String? projectId,
  String serviceId,
  double cost, {
  double credits = 0,
  String? description,
  String? resourceName,
  String? resourceGlobalName,
}) => BilledCostRow(
  projectId: projectId,
  serviceId: serviceId,
  serviceDescription: description ?? 'Service $serviceId',
  resourceName: resourceName,
  resourceGlobalName: resourceGlobalName,
  currency: 'EUR',
  cost: cost,
  credits: credits,
);

BilledCosts _costs(List<BilledCostRow> rows) => BilledCosts(
  table: BillingExportTable(
    projectId: 'billing-project',
    datasetId: 'dataset',
    tableId: 'gcp_billing_export_resource_v1_000000_000000_000000',
    billingAccountId: '000000-000000-000000',
  ),
  month: '202611',
  readTime: DateTime.utc(2026, 11, 30),
  rows: rows,
);

CloudRunServiceUsage _service(String name, String location) =>
    CloudRunServiceUsage(
      name: name,
      location: location,
      cpuLimit: 1,
      memoryBytes: 512 * 1024 * 1024,
    );

String _global(String project, String location, String name) =>
    '//run.googleapis.com/projects/$project/locations/$location/services/$name';

void main() {
  group('billed costs', () {
    test('projectTotal adds costs and credits of the project only', () {
      var costs = _costs([
        _row('a', _firestoreId, 1.5, credits: -0.5),
        _row('a', _cloudRunId, 2),
        // A free tier credit takes the cost to 0.
        _row('a', _schedulerId, 0.1, credits: -0.1),
        _row('b', _cloudRunId, 10),
        _row(null, _storageId, 5),
      ]);
      expect(costs.projectTotal('a'), closeTo(3, 1e-9));
      expect(costs.projectTotal('b'), 10);
      expect(costs.projectTotal('missing'), 0);
      expect(
        _costs([_row('a', _schedulerId, 0.1, credits: -0.1)]).projectTotal('a'),
        0,
      );
    });

    test('productTotals by service id', () {
      var costs = _costs([
        _row('a', _firestoreId, 1, credits: -0.25),
        _row('a', _firestoreId, 0.5, description: 'Cloud Firestore'),
        _row('a', _cloudRunId, 2),
        _row('a', _schedulerId, 0.3),
        _row('a', _artifactRegistryId, 0.04),
        _row('a', _storageId, 7),
        _row('b', _cloudRunId, 20),
        _row(null, _cloudRunId, 30),
      ]);
      var totals = costs.productTotals('a');
      expect(totals.keys, {
        usageProductFirestore,
        usageProductCloudRun,
        usageProductScheduler,
        usageProductArtifactRegistry,
        usageProductCloudStorage,
      });
      expect(totals[usageProductFirestore], closeTo(1.25, 1e-9));
      expect(totals[usageProductCloudRun], 2);
      expect(totals[usageProductScheduler], closeTo(0.3, 1e-9));
      expect(totals[usageProductArtifactRegistry], closeTo(0.04, 1e-9));
      expect(totals[usageProductCloudStorage], 7);
      expect(costs.productTotals('b'), {usageProductCloudRun: 20});
      expect(costs.productTotals('missing'), isEmpty);
    });

    test('cloudRunServiceTotal by global name in the service location', () {
      var costs = _costs([
        _row(
          'a',
          _cloudRunId,
          1,
          credits: -0.25,
          resourceName: 'api',
          resourceGlobalName: _global('a', 'europe-west1', 'api'),
        ),
        _row(
          'a',
          _cloudRunId,
          0.5,
          resourceName: 'api',
          resourceGlobalName: _global('a', 'europe-west1', 'api'),
        ),
        // The namesake in another location is not counted.
        _row(
          'a',
          _cloudRunId,
          100,
          resourceName: 'api',
          resourceGlobalName: _global('a', 'us-central1', 'api'),
        ),
        // Another service whose name ends like the one asked.
        _row(
          'a',
          _cloudRunId,
          1000,
          resourceName: 'other-api',
          resourceGlobalName: _global('a', 'europe-west1', 'other-api'),
        ),
        // Another project.
        _row(
          'b',
          _cloudRunId,
          10000,
          resourceName: 'api',
          resourceGlobalName: _global('b', 'europe-west1', 'api'),
        ),
        // Not a Cloud Run row.
        _row('a', _firestoreId, 5, resourceName: 'api'),
      ]);
      expect(
        costs.cloudRunServiceTotal('a', _service('api', 'europe-west1')),
        closeTo(1.25, 1e-9),
      );
      expect(
        costs.cloudRunServiceTotal('a', _service('api', 'us-central1')),
        100,
      );
      expect(
        costs.cloudRunServiceTotal('a', _service('api', 'asia-east1')),
        isNull,
      );
    });

    test('cloudRunServiceTotal with a segment after the service', () {
      var costs = _costs([
        // A revision of the service.
        _row(
          'a',
          _cloudRunId,
          1,
          resourceName: 'api',
          resourceGlobalName:
              '${_global('a', 'europe-west1', 'api')}/revisions/x',
        ),
        _row(
          'a',
          _cloudRunId,
          0.5,
          resourceName: 'api',
          resourceGlobalName: _global('a', 'europe-west1', 'api'),
        ),
        // Another service whose name starts like the one asked.
        _row(
          'a',
          _cloudRunId,
          100,
          resourceName: 'api2',
          resourceGlobalName: _global('a', 'europe-west1', 'api2'),
        ),
        _row(
          'a',
          _cloudRunId,
          1000,
          resourceName: 'api2',
          resourceGlobalName:
              '${_global('a', 'europe-west1', 'api2')}/revisions/x',
        ),
      ]);
      expect(
        costs.cloudRunServiceTotal('a', _service('api', 'europe-west1')),
        1.5,
      );
      expect(
        costs.cloudRunServiceTotal('a', _service('api2', 'europe-west1')),
        1100,
      );
    });

    test('cloudRunServiceTotal by name without global name', () {
      var costs = _costs([
        _row('a', _cloudRunId, 2, resourceName: 'api'),
        _row('a', _cloudRunId, 3, resourceName: 'worker'),
        _row('a', _cloudRunId, 4),
        _row('b', _cloudRunId, 50, resourceName: 'api'),
      ]);
      expect(
        costs.cloudRunServiceTotal('a', _service('api', 'europe-west1')),
        2,
      );
      expect(
        costs.cloudRunServiceTotal('a', _service('missing', 'europe-west1')),
        isNull,
      );
      expect(
        costs.cloudRunServiceTotal('c', _service('api', 'europe-west1')),
        isNull,
      );
    });

    test('otherServices sums by description, biggest first, no 0.00', () {
      var costs = _costs([
        _row('a', _storageId, 1, description: 'Cloud Storage'),
        _row('a', _storageId, 2, description: 'Cloud Storage'),
        _row('a', 'X', 5, description: 'BigQuery'),
        _row('a', 'Y', 0.1, credits: -0.1, description: 'Free thing'),
        _row('a', 'Z', 0.001, description: 'Tiny'),
        _row('a', _cloudRunId, 9, description: 'Cloud Run'),
        _row('a', _firestoreId, 9, description: 'Cloud Firestore'),
        _row('b', 'X', 100, description: 'BigQuery'),
        _row(null, 'X', 200, description: 'Support'),
      ]);
      var others = costs.otherServices('a');
      // Cloud Storage is an estimated product: not in the others.
      expect(others.map((e) => e.serviceDescription), ['BigQuery']);
      expect(others.map((e) => e.net), [5]);
      expect(costs.otherServices('missing'), isEmpty);
    });

    test('a Cloud Storage row is the cloudStorage product', () {
      var costs = _costs([
        _row(
          'a',
          _storageId,
          0.4,
          credits: -0.1,
          description: 'Cloud Storage',
          resourceName: 'my-project.appspot.com',
        ),
        _row('a', _storageId, 0.2, description: 'Cloud Storage'),
        _row('a', 'X', 5, description: 'BigQuery'),
      ]);
      expect(costs.productTotals('a'), {
        usageProductCloudStorage: closeTo(0.5, 1e-9),
      });
      expect(
        costs.otherServices('a').map((e) => e.serviceDescription),
        isNot(contains('Cloud Storage')),
      );
      expect(costs.projectTotal('a'), closeTo(5.5, 1e-9));
    });

    test('accountTotals puts rows without project in other', () {
      var costs = _costs([
        _row('a', _cloudRunId, 1),
        _row('a', _firestoreId, 2, credits: -1),
        _row('b', _cloudRunId, 10),
        _row('c', _cloudRunId, 100),
        _row(null, _storageId, 1000, description: 'Support'),
      ]);
      var totals = costs.accountTotals({'a', 'b'});
      expect(totals.shown, 12);
      expect(totals.other, 1100);
      var none = costs.accountTotals({});
      expect(none.shown, 0);
      expect(none.other, 1112);
      var all = costs.accountTotals({'a', 'b', 'c'});
      expect(all.shown, 112);
      expect(all.other, 1000);
    });

    test('hasProject', () {
      var costs = _costs([
        _row('a', _cloudRunId, 0),
        _row(null, _storageId, 1),
      ]);
      expect(costs.hasProject('a'), isTrue);
      expect(costs.hasProject('b'), isFalse);
      expect(_costs([]).hasProject('a'), isFalse);
    });
  });
}
