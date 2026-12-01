import 'dart:convert';
import 'dart:io';

import 'package:tekartik_firebase_tools_common/firebase_manager.dart';
import 'package:test/test.dart';

const _gib = 1 << 30;
const _account1 = 'billingAccounts/000000-000000-000001';

/// 2026-11-15 12:00 Pacific (PST): day 15 of the 30 of November, 349 hours
/// after the Pacific month start (2026-11-01 00:00 PDT, 07:00 UTC).
final _now = DateTime.utc(2026, 11, 15, 20);

/// Amounts are checked well below the cent.
Matcher _amount(double expected) => closeTo(expected, 1e-9);

// The Catalog prices of the recorded SKUs (EUR, 2026-11-30), per unit past
// the free part.
const _zurich = 0.022452499;
const _belgium = 0.017961999;
const _europeMultiRegion = 0.023350599;
const _usRegional = 0.017961999;
const _nearlineZurich = 0.012573399;
const _regionalClassA = 0.00000449;
const _regionalClassB = 0.000000359;
const _multiRegionClassA = 0.00000898;
const _multiRegionClassB = 0.000000359;
const _regionalNearlineClassA = 0.00000898;
const _regionalNearlineClassB = 0.000000898;
const _download = 0.107771999;
const _firebaseDownload = 0.107771999;

/// The seconds of a Catalog GiB month (`GiBy.mo`).
const _gibMonthSeconds = 2595600;

/// The recorded Cloud Storage SKUs (raw Catalog json).
List<SkuPrice> _readPrices() {
  var json =
      jsonDecode(
            File(
              'test/data/cloud_storage_catalog_skus.json',
            ).readAsStringSync(),
          )
          as Map<String, Object?>;
  return [
    for (var sku in json['95FF-2EF5-5EA1'] as List)
      SkuPrice.fromJson((sku as Map).cast<String, Object?>()),
  ];
}

GoogleBillingInfo _billing({String account = _account1}) => GoogleBillingInfo(
  enabled: true,
  billingAccountName: account,
  currencyCode: 'EUR',
);

ProjectUsage _usage(
  List<CloudStorageBucketUsage>? buckets, {
  String projectId = 'my-project',
  String account = _account1,
  Map<String, String> errors = const {},
  List<CloudRunServiceUsage>? cloudRun,
}) => ProjectUsage(
  projectId: projectId,
  readTime: _now,
  billing: _billing(account: account),
  cloudRun: cloudRun,
  cloudStorage: buckets,
  errors: errors,
);

/// A Cloud Run service without usage (nothing to price) mounting [buckets].
CloudRunServiceUsage _service(
  String name,
  String location,
  List<String> buckets,
) => CloudRunServiceUsage(
  name: name,
  location: location,
  cpuLimit: 1,
  memoryBytes: 1 << 29,
  mountedBuckets: buckets,
);

CloudStorageBucketUsage _bucket(
  String name,
  String location, {
  Map<String, double>? gibMonths,
  int classA = 0,
  int classB = 0,
  double sentGib = 0,
  int? sizeBytes,
  List<String>? unknownMethods,
}) => CloudStorageBucketUsage(
  name: name,
  location: location,
  gibMonths: gibMonths,
  classAOperations: classA,
  classBOperations: classB,
  sentBytes: (sentGib * _gib).round(),
  sizeBytes: sizeBytes,
  unknownMethods: unknownMethods,
);

EstimateLine _line(ProjectEstimate estimate) => estimate.lines.singleWhere(
  (line) => line.product == usageProductCloudStorage,
);

EstimateLine _detail(EstimateLine line, String item) =>
    line.details.singleWhere((detail) => detail.item == item);

void main() {
  late List<SkuPrice> prices;

  setUpAll(() {
    prices = _readPrices();
  });

  ProjectEstimate estimate(ProjectUsage usage) =>
      estimateProjectCost(usage, prices, now: _now)!;

  group('estimateProjectCost, Cloud Storage', () {
    test('a regional bucket at the prices of its city', () {
      var result = estimate(
        _usage([
          _bucket(
            'my-bucket',
            'europe-west6',
            gibMonths: {'STANDARD': 2},
            classA: 1000,
            classB: 10000,
            sentGib: 3,
            sizeBytes: 4 * _gib,
          ),
        ]),
      );
      expect(result.lines.map((line) => line.product), [
        usageProductCloudStorage,
      ]);
      var line = _line(result);
      expect(line.details.map((detail) => detail.item), [
        'europe-west6/my-bucket',
      ]);
      var expected =
          2 * _zurich +
          1000 * _regionalClassA +
          10000 * _regionalClassB +
          3 * _download;
      expect(_detail(line, 'europe-west6/my-bucket').amount, _amount(expected));
      expect(line.amount, _amount(expected));
      expect(result.total, _amount(expected));
      expect(result.isPartial, isFalse);
      var usage = _detail(line, 'europe-west6/my-bucket').usage;
      expect(usage, startsWith('my-bucket europe-west6'));
      expect(usage, contains('4.00 GiB'));
      expect(usage, contains('standard 2.00 GiB-months'));
      expect(usage, contains('class A 1K'));
      expect(usage, contains('class B 10K'));
      expect(usage, contains('sent 3.00 GiB'));
      expect(line.usage, contains('1 bucket'));
    });

    test('a multi-region bucket at the multi-region prices', () {
      var line = _line(
        estimate(
          _usage([
            _bucket(
              'my-bucket',
              'eu',
              gibMonths: {'STANDARD': 2},
              classA: 1000,
              classB: 10000,
            ),
          ]),
        ),
      );
      // Standard Storage Europe Multi-region, the multi-region operations.
      expect(
        _detail(line, 'eu/my-bucket').amount,
        _amount(
          2 * _europeMultiRegion +
              1000 * _multiRegionClassA +
              10000 * _multiRegionClassB,
        ),
      );
    });

    test('Nearline in its location, the operations of the main class', () {
      var line = _line(
        estimate(
          _usage([
            _bucket(
              'my-bucket',
              'europe-west6',
              gibMonths: {'NEARLINE': 4, 'STANDARD': 1},
              classA: 100,
              classB: 1000,
            ),
          ]),
        ),
      );
      var detail = _detail(line, 'europe-west6/my-bucket');
      expect(
        detail.amount,
        _amount(
          4 * _nearlineZurich +
              1 * _zurich +
              100 * _regionalNearlineClassA +
              1000 * _regionalNearlineClassB,
        ),
      );
      expect(detail.usage, contains('nearline 4.00 GiB-months'));
      expect(detail.usage, contains('standard 1.00 GiB-months'));
    });

    test(
      'the data sent of the Firebase, the managed and the other buckets',
      () {
        var hours = _now.difference(pacificMonthStart(_now)).inHours;
        expect(hours, 349);
        var line = _line(
          estimate(
            _usage([
              _bucket(
                'eu.artifacts.my-project.appspot.com',
                'eu',
                gibMonths: {'STANDARD': 1},
                sentGib: 4,
              ),
              _bucket(
                'gcf-sources-123-europe-west1',
                'europe-west1',
                gibMonths: {'STANDARD': 0.5},
                classA: 200,
                sentGib: 5,
              ),
              _bucket(
                'my-bucket',
                'europe-west6',
                gibMonths: {'STANDARD': 1},
                sentGib: 2,
              ),
              _bucket(
                'my-project.appspot.com',
                'europe-west6',
                gibMonths: {'STANDARD': 3},
                sentGib: 20,
              ),
              _bucket(
                'my-project.firebasestorage.app',
                'europe-west6',
                gibMonths: {'STANDARD': 1},
                sentGib: 2,
              ),
            ]),
          ),
        );
        // Google managed: the data sent is not priced.
        var artifacts = _detail(line, 'eu/eu.artifacts.my-project.appspot.com');
        expect(artifacts.amount, _amount(_europeMultiRegion));
        expect(artifacts.usage, contains('sent within Google, not priced'));
        var sources = _detail(
          line,
          'europe-west1/gcf-sources-123-europe-west1',
        );
        expect(sources.amount, _amount(0.5 * _belgium + 200 * _regionalClassA));
        expect(
          sources.usage,
          contains('5.00 GiB sent within Google, not priced'),
        );
        // Another bucket: downloads to Europe and the Americas.
        expect(
          _detail(line, 'europe-west6/my-bucket').amount,
          _amount(_zurich + 2 * _download),
        );
        // The appspot.com Firebase bucket: GAE/Firebase downloads, its no-cost
        // levels (5 GiB stored, 1 GiB a day) taken off.
        var appspot = _detail(line, 'europe-west6/my-project.appspot.com');
        var freeGibMonths = 5 * hours * 3600 / _gibMonthSeconds;
        expect(
          appspot.amount,
          _amount(
            (3 - freeGibMonths) * _zurich + (20 - 15) * _firebaseDownload,
          ),
        );
        expect(
          appspot.usage,
          startsWith('Firebase Storage (my-project.appspot.com) europe-west6'),
        );
        expect(appspot.usage, contains('free'));
        expect(appspot.usage, isNot(contains('within Google')));
        // The firebasestorage.app one: a Cloud Storage bucket like the others.
        var firebaseStorage = _detail(
          line,
          'europe-west6/my-project.firebasestorage.app',
        );
        expect(firebaseStorage.amount, _amount(_zurich + 2 * _download));
        expect(
          firebaseStorage.usage,
          startsWith('Firebase Storage (my-project.firebasestorage.app)'),
        );
        expect(line.usage, contains('5 buckets'));
        // Every bucket's data sent, the part not priced apart.
        expect(line.usage, contains('sent 33.00 GiB (9.00 GiB within Google)'));
      },
    );

    test('the product line: the data sent within Google only when any', () {
      var line = _line(
        estimate(
          _usage([
            _bucket('my-bucket', 'europe-west6', sentGib: 2),
            _bucket('my-other-bucket', 'europe-west6', sentGib: 1.5),
          ]),
        ),
      );
      expect(line.usage, endsWith(' · sent 3.50 GiB'));
      expect(line.usage, isNot(contains('within Google')));
    });

    test('a bucket mounted by a Cloud Run service in its region', () {
      var usage = _usage(
        [
          _bucket(
            'my-bucket',
            'europe-west1',
            gibMonths: {'STANDARD': 1},
            classA: 100,
            sentGib: 4,
          ),
          // Mounted by a service of another region: downloads.
          _bucket(
            'my-far-bucket',
            'europe-west6',
            gibMonths: {'STANDARD': 1},
            sentGib: 2,
          ),
          // A multi-region bucket is in no service's region.
          _bucket('my-eu-bucket', 'eu', gibMonths: {'STANDARD': 1}, sentGib: 3),
          // Not mounted.
          _bucket('my-other-bucket', 'europe-west1', sentGib: 1),
        ],
        cloudRun: [
          _service('my-service-a', 'europe-west1', [
            'my-bucket',
            'my-far-bucket',
            'my-eu-bucket',
          ]),
          // Another project's bucket name: nothing in this usage.
          _service('my-service-b', 'europe-west1', ['other-bucket']),
        ],
      );
      var result = estimate(usage);
      var line = _line(result);
      // Read inside Google: the data sent is not priced.
      var mounted = _detail(line, 'europe-west1/my-bucket');
      expect(mounted.amount, _amount(_belgium + 100 * _regionalClassA));
      expect(
        mounted.usage,
        contains('4.00 GiB sent within Google, not priced'),
      );
      // The other region and the multi-region: priced as downloads.
      var far = _detail(line, 'europe-west6/my-far-bucket');
      expect(far.amount, _amount(_zurich + 2 * _download));
      expect(far.usage, isNot(contains('within Google')));
      expect(
        _detail(line, 'eu/my-eu-bucket').amount,
        _amount(_europeMultiRegion + 3 * _download),
      );
      expect(
        _detail(line, 'europe-west1/my-other-bucket').amount,
        _amount(_download),
      );
      expect(line.usage, contains('sent 10.00 GiB (4.00 GiB within Google)'));
      // Not in the account download tier either: 6 GiB of downloads.
      var account = estimateAccounts([(usage, result)], now: _now).single;
      expect(account.gross, _amount(result.total));
      expect(
        account.total,
        _amount(result.total - 6 * _download - 100 * _regionalClassA),
      );
    });

    test('the appspot.com bucket under its no-cost levels', () {
      var line = _line(
        estimate(
          _usage([
            _bucket(
              'my-project.appspot.com',
              'us',
              gibMonths: {'STANDARD': 2},
              sentGib: 10,
            ),
          ]),
        ),
      );
      expect(line.amount, 0);
      expect(_detail(line, 'us/my-project.appspot.com').amount, 0);
    });

    test('the appspot.com bucket daily no-cost operations', () {
      // 15 days so far: 300000 class A (20000 a day) and 750000 class B
      // (50000 a day) free.
      EstimateLine detail(String projectId, String bucket, int a, int b) =>
          _detail(
            _line(
              estimate(
                _usage(projectId: projectId, [
                  _bucket(bucket, 'europe-west6', classA: a, classB: b),
                ]),
              ),
            ),
            'europe-west6/$bucket',
          );
      // Under the quota: nothing paid.
      var under = detail(
        'my-project-a',
        'my-project-a.appspot.com',
        100000,
        500000,
      );
      expect(under.amount, 0);
      expect(under.usage, contains('class A 100K (100K free)'));
      expect(under.usage, contains('class B 500K (500K free)'));
      // Above it: the excess only.
      var above = detail(
        'my-project-b',
        'my-project-b.appspot.com',
        400000,
        1000000,
      );
      expect(
        above.amount,
        _amount(100000 * _regionalClassA + 250000 * _regionalClassB),
      );
      expect(above.usage, contains('class A 400K (300K free)'));
      expect(above.usage, contains('class B 1M (750K free)'));
      // A firebasestorage.app bucket has no such quota.
      var firebaseStorage = detail(
        'my-project-c',
        'my-project-c.firebasestorage.app',
        100000,
        500000,
      );
      expect(
        firebaseStorage.amount,
        _amount(100000 * _regionalClassA + 500000 * _regionalClassB),
      );
      expect(firebaseStorage.usage, isNot(contains('free')));
    });

    test('a location or a class without price: no price found', () {
      var result = estimate(
        _usage([
          // Dammam, no SKU recorded.
          _bucket('my-bucket', 'me-central2', gibMonths: {'STANDARD': 1}),
          // Nothing to price there: no price needed.
          _bucket('my-empty-bucket', 'me-central2', sizeBytes: 0),
          // A legacy class.
          _bucket(
            'my-legacy-bucket',
            'europe-west6',
            gibMonths: {'DURABLE_REDUCED_AVAILABILITY': 1},
            classA: 10,
          ),
          // A location not reported.
          _bucket('my-unknown-bucket', '', gibMonths: {'STANDARD': 1}),
          _bucket(
            'my-other-bucket',
            'europe-west6',
            gibMonths: {'STANDARD': 1},
          ),
        ]),
      );
      var line = _line(result);
      expect(_detail(line, 'me-central2/my-bucket').amount, isNull);
      expect(_detail(line, 'me-central2/my-empty-bucket').amount, 0);
      expect(_detail(line, 'europe-west6/my-legacy-bucket').amount, isNull);
      expect(_detail(line, '/my-unknown-bucket').amount, isNull);
      expect(
        _detail(line, 'europe-west6/my-other-bucket').amount,
        _amount(_zurich),
      );
      expect(line.amount, _amount(_zurich));
      expect(result.total, _amount(_zurich));
      expect(result.isPartial, isTrue);
    });

    test('the unknown methods are named', () {
      var line = _line(
        estimate(
          _usage([
            _bucket(
              'my-bucket',
              'europe-west6',
              classA: 10,
              unknownMethods: ['CancelResumableWrite', 'QueryWriteStatus'],
            ),
          ]),
        ),
      );
      expect(
        _detail(line, 'europe-west6/my-bucket').usage,
        contains('CancelResumableWrite, QueryWriteStatus'),
      );
    });

    test('no bucket: no line; a read that failed: no line, partial', () {
      var none = estimate(_usage([]));
      expect(none.lines, isEmpty);
      expect(none.total, 0);
      expect(none.isPartial, isFalse);
      var failed = estimate(
        _usage(null, errors: {usageProductCloudStorage: 'Internal error'}),
      );
      expect(failed.lines, isEmpty);
      expect(failed.isPartial, isTrue);
    });

    test('Cloud Storage comes after the other products', () {
      var usage = ProjectUsage(
        projectId: 'my-project',
        readTime: _now,
        billing: _billing(),
        cloudRun: [],
        artifactRegistry: [],
        cloudStorage: [_bucket('my-bucket', 'europe-west6')],
      );
      expect(estimate(usage).lines.map((line) => line.product), [
        usageProductCloudRun,
        usageProductArtifactRegistry,
        usageProductCloudStorage,
      ]);
    });
  });

  group('estimateAccounts, Cloud Storage', () {
    test('two projects of one account: the free tiers taken once', () {
      var projectA = _usage(projectId: 'my-project-a', [
        _bucket(
          'my-bucket-a',
          'us-central1',
          gibMonths: {'STANDARD': 3},
          classA: 3000,
          classB: 30000,
          sentGib: 60,
        ),
        // Multi-region: its operations have no free tier.
        _bucket(
          'my-eu-bucket',
          'eu',
          gibMonths: {'STANDARD': 1},
          classA: 1000,
          classB: 1000,
        ),
      ]);
      var projectB = _usage(projectId: 'my-project-b', [
        _bucket(
          'my-bucket-b',
          'us-east1',
          gibMonths: {'STANDARD': 4},
          classA: 4000,
          classB: 40000,
          sentGib: 70,
        ),
        // Regional storage out of the US free regions.
        _bucket('my-be-bucket', 'europe-west1', gibMonths: {'STANDARD': 2}),
      ]);
      var estimateA = estimate(projectA);
      var estimateB = estimate(projectB);
      var grossA =
          3 * _usRegional +
          3000 * _regionalClassA +
          30000 * _regionalClassB +
          60 * _download +
          _europeMultiRegion +
          1000 * _multiRegionClassA +
          1000 * _multiRegionClassB;
      var grossB =
          4 * _usRegional +
          4000 * _regionalClassA +
          40000 * _regionalClassB +
          70 * _download +
          2 * _belgium;
      expect(estimateA.total, _amount(grossA));
      expect(estimateB.total, _amount(grossB));

      var account = estimateAccounts([
        (projectA, estimateA),
        (projectB, estimateB),
      ], now: _now).single;
      expect(account.projectCount, 2);
      expect(account.gross, _amount(grossA + grossB));
      // Taken off once for the account:
      // - US regional Standard storage: 7 GiB-months, 5 free;
      // - regional class A: 7000, 5000 free, 2000 paid;
      // - regional class B: 70000, 50000 free;
      // - downloads: 130 GiB, 100 free.
      // Not the multi-region operations, nor the Belgium storage.
      expect(
        account.total,
        _amount(
          grossA +
              grossB -
              (5 * _usRegional +
                  5000 * _regionalClassA +
                  50000 * _regionalClassB +
                  100 * _download),
        ),
      );
      expect(
        account.total,
        _amount(
          2 * _usRegional +
              2000 * _regionalClassA +
              20000 * _regionalClassB +
              30 * _download +
              _europeMultiRegion +
              1000 * _multiRegionClassA +
              1000 * _multiRegionClassB +
              2 * _belgium,
        ),
      );
    });

    test('the GAE/Firebase downloads are not in the account tier', () {
      var usage = _usage([
        _bucket('my-project.appspot.com', 'europe-west6', sentGib: 25),
      ]);
      var account = estimateAccounts([
        (usage, estimate(usage)),
      ], now: _now).single;
      // 15 GiB free for the 15 days, 10 GiB billed, not covered by the 100
      // GiB of downloads.
      expect(account.gross, _amount(10 * _firebaseDownload));
      expect(account.total, _amount(10 * _firebaseDownload));
    });

    test('a free tier never takes off more than the usage', () {
      var usage = _usage([
        _bucket(
          'my-bucket',
          'us-west1',
          gibMonths: {'STANDARD': 1},
          classA: 100,
          classB: 100,
          sentGib: 1,
        ),
      ]);
      var account = estimateAccounts([
        (usage, estimate(usage)),
      ], now: _now).single;
      expect(account.gross, greaterThan(0));
      expect(account.total, _amount(0));
    });
  });

  group('ProjectUsage', () {
    test('json round trip with cloudStorage', () {
      var usage = _usage([
        _bucket(
          'my-project.appspot.com',
          'eu',
          gibMonths: {'STANDARD': 1.5, 'NEARLINE': 0.25},
          classA: 12,
          classB: 34,
          sentGib: 2,
          sizeBytes: 3 * _gib,
          unknownMethods: ['QueryWriteStatus'],
        ),
        _bucket('gcf-sources-123-europe-west1', 'europe-west1'),
      ]);
      var json = usage.toJson();
      expect(json['cloudStorage'], isA<List>());
      var read = ProjectUsage.fromJson(
        (jsonDecode(jsonEncode(json)) as Map).cast<String, Object?>(),
      );
      expect(read.toJson(), json);
      expect(read.cloudStorage!.map((bucket) => bucket.name), [
        'my-project.appspot.com',
        'gcf-sources-123-europe-west1',
      ]);
      expect(read.cloudStorage!.first.gibMonths, {
        'STANDARD': 1.5,
        'NEARLINE': 0.25,
      });
      // The same estimate from the cache.
      expect(estimate(read).total, _amount(estimate(usage).total));
      // Not read: no key, null back.
      var notRead = _usage(null).toJson();
      expect(notRead.containsKey('cloudStorage'), isFalse);
      expect(ProjectUsage.fromJson(notRead).cloudStorage, isNull);
    });
  });

  test('Cloud Storage free tiers', () {
    expect(usageProductCloudStorage, 'cloudStorage');
    expect(cloudStorageFreeMonthlyGibMonths, 5);
    expect(cloudStorageFreeTierRegions, {
      'us-east1',
      'us-west1',
      'us-central1',
    });
    expect(cloudStorageFreeMonthlyClassAOperations, 5000);
    expect(cloudStorageFreeMonthlyClassBOperations, 50000);
    expect(cloudStorageFreeMonthlyDownloadGib, 100);
    expect(firebaseAppspotBucketFreeGib, 5);
    expect(firebaseAppspotBucketFreeDailyDownloadGib, 1);
    expect(firebaseAppspotBucketFreeDailyUploads, 20000);
    expect(firebaseAppspotBucketFreeDailyDownloads, 50000);
  });
}
