import 'dart:convert';

import 'package:tekartik_firebase_tools_common/firebase_manager.dart';
import 'package:test/test.dart';

const _firestoreServiceId = 'EE2C-7FAC-5E08';
const _cloudRunServiceId = '152E-C115-5142';
const _schedulerServiceId = '1F14-4801-0E16';
const _artifactRegistryServiceId = '149C-F9EC-3994';

const _account1 = 'billingAccounts/000000-000000-000001';
const _account2 = 'billingAccounts/000000-000000-000002';
const _account3 = 'billingAccounts/000000-000000-000003';

const _gib = 1 << 30;
const _mib = 1 << 20;

/// 2026-11-15 12:00 Pacific (PST): day 15 of the 30 of November.
final _now = DateTime.utc(2026, 11, 15, 20);

/// Amounts are checked well below the cent.
Matcher _amount(double expected) => closeTo(expected, 1e-9);

/// A synthetic SKU priced [unitPrice] (in [currencyCode]) past [free] units,
/// shaped as the Catalog ones (a free tier at 0 first when [free] is set).
SkuPrice _sku(
  String serviceId,
  String description,
  String usageUnit,
  double unitPrice, {
  double free = 0,
  List<String> regions = const ['global'],
  String currencyCode = 'EUR',
}) => SkuPrice(
  skuId: '$serviceId $description $currencyCode',
  serviceId: serviceId,
  description: description,
  usageUnit: usageUnit,
  currencyCode: currencyCode,
  regions: regions,
  tiers: [
    if (free > 0) SkuTier(startAmount: 0, unitPrice: 0),
    SkuTier(startAmount: free, unitPrice: unitPrice),
  ],
);

const _eur3Regions = ['europe-west1', 'europe-west4', 'europe-north1'];
const _nam5Regions = ['us-central1', 'us-central2', 'us-east1'];

/// Synthetic prices, the EUR ones times [factor] in [currencyCode].
List<SkuPrice> _prices({
  String currencyCode = 'EUR',
  double factor = 1,
  bool firestoreNam5Storage = true,
  bool artifactRegistry = true,
}) {
  SkuPrice firestore(
    String description,
    String unit,
    double price,
    double free,
    List<String> regions,
  ) => _sku(
    _firestoreServiceId,
    description,
    unit,
    price * factor,
    free: free,
    regions: regions,
    currencyCode: currencyCode,
  );
  SkuPrice other(
    String serviceId,
    String description,
    String unit,
    double price, {
    double free = 0,
    List<String> regions = const ['global'],
  }) => _sku(
    serviceId,
    description,
    unit,
    price * factor,
    free: free,
    regions: regions,
    currencyCode: currencyCode,
  );
  return [
    // The Catalog's Firestore free parts are per day: 0.0333 GiB-month.
    firestore(
      'Cloud Firestore Read Ops Europe 3 (with free tier)',
      'count',
      1e-6,
      50000,
      _eur3Regions,
    ),
    firestore(
      'Cloud Firestore Entity Writes Europe 3 (with free tier)',
      'count',
      2e-6,
      20000,
      _eur3Regions,
    ),
    firestore(
      'Cloud Firestore Entity Deletes Europe 3 (with free tier)',
      'count',
      5e-7,
      20000,
      _eur3Regions,
    ),
    firestore(
      'Cloud Firestore Storage Europe 3 (with free tier)',
      'GiBy.mo',
      0.18,
      1 / 30,
      _eur3Regions,
    ),
    firestore(
      'Cloud Firestore Read Ops North America 5 (with free tier)',
      'count',
      4e-7,
      50000,
      _nam5Regions,
    ),
    firestore(
      'Cloud Firestore Entity Writes North America 5 (with free tier)',
      'count',
      1e-6,
      20000,
      _nam5Regions,
    ),
    firestore(
      'Cloud Firestore Entity Deletes North America 5 (with free tier)',
      'count',
      1e-7,
      20000,
      _nam5Regions,
    ),
    if (firestoreNam5Storage)
      firestore(
        'Cloud Firestore Storage North America 5 (with free tier)',
        'GiBy.mo',
        0.2,
        1 / 30,
        _nam5Regions,
      ),
    other(_cloudRunServiceId, 'Requests', 'count', 4e-7, free: 2000000),
    other(
      _cloudRunServiceId,
      'Services CPU (Request-based billing)',
      's',
      2.4e-5,
      regions: ['europe-west1', 'us-central1'],
    ),
    other(
      _cloudRunServiceId,
      'Services Memory (Request-based billing)',
      'GiBy.s',
      2.5e-6,
      regions: ['europe-west1', 'us-central1'],
    ),
    other(
      _cloudRunServiceId,
      'Services CPU (Instance-based billing) in europe-west1',
      's',
      1.8e-5,
      regions: ['europe-west1'],
    ),
    other(
      _cloudRunServiceId,
      'Services Memory (Instance-based billing) in europe-west1',
      'GiBy.s',
      2e-6,
      regions: ['europe-west1'],
    ),
    other(_schedulerServiceId, 'Jobs', 'count', 0.003, free: 93),
    if (artifactRegistry)
      other(
        _artifactRegistryServiceId,
        'Artifact Registry Storage',
        'GiBy.mo',
        0.1,
        free: 0.5,
      ),
  ];
}

GoogleBillingInfo _billing({
  String account = _account1,
  String? currencyCode = 'EUR',
}) => GoogleBillingInfo(
  enabled: true,
  billingAccountName: account,
  currencyCode: currencyCode,
);

/// The Firestore usage of the main case: the `(default)` database in eur3
/// over and under its daily free quota, another one in nam5 billed in full.
FirestoreUsage _firestore() => FirestoreUsage(
  databases: [
    FirestoreDatabaseInfo(
      id: '(default)',
      locationId: 'eur3',
      type: 'FIRESTORE_NATIVE',
    ),
    FirestoreDatabaseInfo(
      id: 'my-database',
      locationId: 'nam5',
      type: 'FIRESTORE_NATIVE',
    ),
  ],
  days: [
    FirestoreDailyOps(day: '2026-11-13', reads: 150000, writes: 10000),
    FirestoreDailyOps(
      day: '2026-11-14',
      reads: 40000,
      writes: 70000,
      deletes: 30000,
    ),
    FirestoreDailyOps(
      day: '2026-11-15',
      reads: 50000,
      writes: 20000,
      deletes: 20000,
    ),
  ],
  storageBytes: 3 * _gib,
  otherDatabases: [
    FirestoreDatabaseUsage(
      database: FirestoreDatabaseInfo(id: 'my-database', locationId: 'nam5'),
      days: [
        FirestoreDailyOps(day: '2026-11-13'),
        FirestoreDailyOps(
          day: '2026-11-14',
          reads: 10000,
          writes: 5000,
          deletes: 1000,
        ),
        FirestoreDailyOps(day: '2026-11-15'),
      ],
      storageBytes: _gib ~/ 2,
    ),
  ],
);

CloudRunServiceUsage _requestBasedService({
  String name = 'my-service',
  int requests = 3000000,
  double billableSeconds = 100000,
}) => CloudRunServiceUsage(
  name: name,
  location: 'europe-west1',
  cpuLimit: 1,
  memoryBytes: 512 * _mib,
  requests: requests,
  billableSeconds: billableSeconds,
);

CloudRunServiceUsage _instanceBasedService() => CloudRunServiceUsage(
  name: 'my-instance-service',
  location: 'europe-west1',
  cpuLimit: 2,
  memoryBytes: _gib,
  requestBased: false,
  requests: 1000,
  billableSeconds: 10000,
);

CloudRunServiceUsage _deletedService() => CloudRunServiceUsage(
  name: 'my-deleted-service',
  location: 'europe-west1',
  cpuLimit: null,
  memoryBytes: null,
  requests: 500000,
  billableSeconds: 2000,
  deleted: true,
);

List<CloudSchedulerJobInfo> _jobs() => [
  CloudSchedulerJobInfo(
    name: 'my-job',
    location: 'europe-west1',
    state: 'ENABLED',
    schedule: '0 23 * * *',
    timeZone: 'Europe/Paris',
    lastAttemptTime: DateTime.utc(2026, 11, 14, 22),
    statusCode: 5,
    statusMessage: 'Not found',
    target: 'https://example.com/my-job',
  ),
  CloudSchedulerJobInfo(
    name: 'my-paused-job',
    location: 'europe-west1',
    state: 'PAUSED',
  ),
];

ArtifactRegistryRepositoryInfo _repository(
  String id,
  String location,
  int sizeBytes,
) => ArtifactRegistryRepositoryInfo(
  name: 'projects/my-project/locations/$location/repositories/$id',
  id: id,
  location: location,
  format: 'DOCKER',
  sizeBytes: sizeBytes,
);

/// The main case: every product.
ProjectUsage _usage({GoogleBillingInfo? billing}) => ProjectUsage(
  projectId: 'my-project',
  readTime: _now,
  billing: billing ?? _billing(),
  firestore: _firestore(),
  cloudRun: [
    _requestBasedService(),
    _instanceBasedService(),
    _deletedService(),
  ],
  scheduler: _jobs(),
  artifactRegistry: [
    _repository('gcf-artifacts', 'europe-west1', 3 * _gib ~/ 2),
    _repository('my-repo', 'us-central1', _gib ~/ 2),
  ],
);

EstimateLine _line(ProjectEstimate estimate, String product) =>
    estimate.lines.singleWhere((line) => line.product == product);

EstimateLine _detail(EstimateLine line, String item) =>
    line.details.singleWhere((detail) => detail.item == item);

void main() {
  group('estimateProjectCost', () {
    test('each product line', () {
      var estimate = estimateProjectCost(_usage(), _prices(), now: _now)!;
      expect(estimate.currencyCode, 'EUR');
      expect(estimate.lines.map((line) => line.product), [
        usageProductFirestore,
        usageProductCloudRun,
        usageProductScheduler,
        usageProductArtifactRegistry,
      ]);

      // Firestore (default) per day over the daily quota: reads 100000 on
      // the 13th, writes 50000 and deletes 10000 on the 14th, none on the
      // 15th (exactly the quota); 2 GiB over 1 GiB, half the month.
      var firestore = _line(estimate, usageProductFirestore);
      var defaultDatabase = _detail(firestore, '(default)');
      expect(
        defaultDatabase.amount,
        _amount(100000 * 1e-6 + 50000 * 2e-6 + 10000 * 5e-7 + 2 * 0.18 * 0.5),
      );
      expect(defaultDatabase.amount, _amount(0.385));
      expect(defaultDatabase.usage, contains('eur3'));
      expect(defaultDatabase.usage, contains('free'));
      // Another database: no free quota, its own location (nam5).
      var otherDatabase = _detail(firestore, 'my-database');
      expect(
        otherDatabase.amount,
        _amount(10000 * 4e-7 + 5000 * 1e-6 + 1000 * 1e-7 + 0.5 * 0.2 * 0.5),
      );
      expect(otherDatabase.amount, _amount(0.0591));
      expect(otherDatabase.usage, contains('nam5'));
      expect(otherDatabase.usage, contains('no free quota'));
      expect(firestore.amount, _amount(0.4441));
      expect(firestore.usage, contains('2 databases'));

      // Cloud Run: gross, without the account free tier.
      var cloudRun = _line(estimate, usageProductCloudRun);
      expect(cloudRun.details.map((detail) => detail.item), [
        'europe-west1/my-service',
        'europe-west1/my-instance-service',
        'europe-west1/my-deleted-service',
      ]);
      // 3M requests, 100000 vCPU-s, 50000 GiB-s at the request based prices.
      expect(
        _detail(cloudRun, 'europe-west1/my-service').amount,
        _amount(3000000 * 4e-7 + 100000 * 2.4e-5 + 50000 * 2.5e-6),
      );
      expect(
        _detail(cloudRun, 'europe-west1/my-service').amount,
        _amount(3.725),
      );
      // Instance based: 20000 vCPU-s and 10000 GiB-s at the instance based
      // prices of its region, its requests are not billed.
      var instanceBased = _detail(cloudRun, 'europe-west1/my-instance-service');
      expect(instanceBased.amount, _amount(20000 * 1.8e-5 + 10000 * 2e-6));
      expect(instanceBased.usage, contains('instance based'));
      // Deleted: its requests, and 1 vCPU and 512 MiB assumed.
      var deleted = _detail(cloudRun, 'europe-west1/my-deleted-service');
      expect(
        deleted.amount,
        _amount(500000 * 4e-7 + 2000 * 2.4e-5 + 1000 * 2.5e-6),
      );
      expect(deleted.amount, _amount(0.2505));
      expect(deleted.usage, contains('deleted'));
      expect(deleted.usage, contains('1 vCPU, 512 MiB'));
      expect(cloudRun.amount, _amount(4.3555));
      expect(cloudRun.usage, contains('3 services'));

      // Scheduler: 2 jobs (a paused one too) x 15 days, no free tier.
      var scheduler = _line(estimate, usageProductScheduler);
      expect(scheduler.amount, _amount(2 * 15 * 0.003));
      expect(
        _detail(scheduler, 'europe-west1/my-paused-job').amount,
        _amount(15 * 0.003),
      );
      expect(scheduler.usage, contains('2 jobs'));
      expect(scheduler.usage, contains('30 job-days'));

      // Artifact Registry: 2 GiB x half the month, no free tier.
      var artifactRegistry = _line(estimate, usageProductArtifactRegistry);
      expect(artifactRegistry.amount, _amount(2 * 0.5 * 0.1));
      expect(
        _detail(artifactRegistry, 'europe-west1/gcf-artifacts').amount,
        _amount(1.5 * 0.5 * 0.1),
      );
      expect(
        _detail(artifactRegistry, 'us-central1/my-repo').amount,
        _amount(0.5 * 0.5 * 0.1),
      );
      expect(artifactRegistry.usage, contains('2 repositories'));

      expect(estimate.total, _amount(0.4441 + 4.3555 + 0.09 + 0.1));
      expect(estimate.total, _amount(4.9896));
    });

    test('Firestore under the daily quota needs no price', () {
      var usage = ProjectUsage(
        projectId: 'my-project',
        readTime: _now,
        billing: _billing(),
        firestore: FirestoreUsage(
          databases: [
            FirestoreDatabaseInfo(id: '(default)', locationId: 'eur3'),
          ],
          days: [
            FirestoreDailyOps(
              day: '2026-11-14',
              reads: 50000,
              writes: 20000,
              deletes: 20000,
            ),
            FirestoreDailyOps(day: '2026-11-15', reads: 49999, writes: 1),
          ],
          storageBytes: _gib,
        ),
      );
      for (var prices in [_prices(), <SkuPrice>[]]) {
        var estimate = estimateProjectCost(usage, prices, now: _now)!;
        var firestore = _line(estimate, usageProductFirestore);
        expect(firestore.amount, 0);
        expect(_detail(firestore, '(default)').amount, 0);
        expect(estimate.total, 0);
      }
    });

    test('Firestore days of the previous month are not counted', () {
      // 2026-11-03 12:00 Pacific: day 3 of 30, the last 7 days start in
      // October.
      var now = DateTime.utc(2026, 11, 3, 20);
      var usage = ProjectUsage(
        projectId: 'my-project',
        readTime: now,
        billing: _billing(),
        firestore: FirestoreUsage(
          databases: [
            FirestoreDatabaseInfo(id: '(default)', locationId: 'eur3'),
          ],
          days: [
            FirestoreDailyOps(day: '2026-10-31', reads: 1050000),
            FirestoreDailyOps(day: '2026-11-01'),
            FirestoreDailyOps(day: '2026-11-02', reads: 150000),
            FirestoreDailyOps(day: '2026-11-03'),
          ],
          storageBytes: 2 * _gib,
        ),
      );
      var estimate = estimateProjectCost(usage, _prices(), now: now)!;
      // 100000 reads over the quota, 1 GiB over for 3 days of 30.
      expect(estimate.total, _amount(100000 * 1e-6 + 1 * 0.18 * 3 / 30));
    });

    test('Pacific days of the month', () {
      ProjectUsage usage(DateTime now) => ProjectUsage(
        projectId: 'my-project',
        readTime: now,
        billing: _billing(),
        scheduler: [_jobs().first],
        artifactRegistry: [_repository('my-repo', 'europe-west1', 3 * _gib)],
      );
      // 2026-11-30 23:30 Pacific: the whole of November.
      var lastHour = DateTime.utc(2026, 12, 1, 7, 30);
      var estimate = estimateProjectCost(
        usage(lastHour),
        _prices(),
        now: lastHour,
      )!;
      expect(
        _line(estimate, usageProductScheduler).amount,
        _amount(30 * 0.003),
      );
      expect(
        _line(estimate, usageProductArtifactRegistry).amount,
        _amount(3 * 0.1),
      );
      // 2026-12-01 00:30 Pacific: day 1 of 31.
      var firstHour = DateTime.utc(2026, 12, 1, 8, 30);
      estimate = estimateProjectCost(
        usage(firstHour),
        _prices(),
        now: firstHour,
      )!;
      expect(_line(estimate, usageProductScheduler).amount, _amount(0.003));
      expect(
        _line(estimate, usageProductArtifactRegistry).amount,
        _amount(3 * 0.1 / 31),
      );
    });

    test('a missing price', () {
      // No Artifact Registry price: the line has no amount, the total is
      // without it.
      var estimate = estimateProjectCost(
        _usage(),
        _prices(artifactRegistry: false),
        now: _now,
      )!;
      var artifactRegistry = _line(estimate, usageProductArtifactRegistry);
      expect(artifactRegistry.amount, isNull);
      expect(
        artifactRegistry.details.map((detail) => detail.amount),
        everyElement(isNull),
      );
      expect(artifactRegistry.usage, contains('2.00 GiB'));
      expect(estimate.total, _amount(4.9896 - 0.1));

      // No nam5 storage price: that database has no amount, the Firestore
      // line is the sum of the others.
      estimate = estimateProjectCost(
        _usage(),
        _prices(firestoreNam5Storage: false),
        now: _now,
      )!;
      var firestore = _line(estimate, usageProductFirestore);
      expect(_detail(firestore, 'my-database').amount, isNull);
      expect(_detail(firestore, '(default)').amount, _amount(0.385));
      expect(firestore.amount, _amount(0.385));
      expect(estimate.total, _amount(4.9896 - 0.0591));
    });

    test('a product not used or failed has no line', () {
      var usage = ProjectUsage(
        projectId: 'my-project',
        readTime: _now,
        billing: _billing(),
        cloudRun: [],
        errors: {usageProductScheduler: 'PERMISSION_DENIED'},
      );
      var estimate = estimateProjectCost(usage, _prices(), now: _now)!;
      expect(estimate.lines.map((line) => line.product), [
        usageProductCloudRun,
      ]);
      expect(_line(estimate, usageProductCloudRun).amount, 0);
      expect(estimate.total, 0);
    });

    test('isPartial: a priced product failed, a usage without price', () {
      // Every product read and priced.
      expect(
        estimateProjectCost(_usage(), _prices(), now: _now)!.isPartial,
        isFalse,
      );
      // A detail without price (the nam5 database), its line has an amount.
      var estimate = estimateProjectCost(
        _usage(),
        _prices(firestoreNam5Storage: false),
        now: _now,
      )!;
      expect(_line(estimate, usageProductFirestore).amount, isNotNull);
      expect(estimate.isPartial, isTrue);
      // A whole line without price.
      expect(
        estimateProjectCost(
          _usage(),
          _prices(artifactRegistry: false),
          now: _now,
        )!.isPartial,
        isTrue,
      );
      // No price in the account currency at all.
      expect(
        estimateProjectCost(
          _usage(),
          _prices(currencyCode: 'USD'),
          now: _now,
        )!.isPartial,
        isTrue,
      );
      // A product not used (null, no error) is not missing.
      ProjectUsage usage(Map<String, String> errors) => ProjectUsage(
        projectId: 'my-project',
        readTime: _now,
        billing: _billing(),
        cloudRun: [],
        errors: errors,
      );
      expect(
        estimateProjectCost(usage({}), _prices(), now: _now)!.isPartial,
        isFalse,
      );
      // Each priced product that failed: no line, partial.
      for (var product in [
        usageProductFirestore,
        usageProductCloudRun,
        usageProductScheduler,
        usageProductArtifactRegistry,
      ]) {
        expect(
          estimateProjectCost(
            usage({product: 'PERMISSION_DENIED'}),
            _prices(),
            now: _now,
          )!.isPartial,
          isTrue,
          reason: product,
        );
      }
    });

    test('billing disabled or not readable', () {
      // Not readable (not a billing viewer).
      var usage = _usage();
      expect(
        estimateProjectCost(
          ProjectUsage(
            projectId: usage.projectId,
            readTime: usage.readTime,
            firestore: usage.firestore,
          ),
          _prices(),
          now: _now,
        ),
        isNull,
      );
      // Billing disabled (Spark).
      expect(
        estimateProjectCost(
          _usage(billing: GoogleBillingInfo(enabled: false)),
          _prices(),
          now: _now,
        ),
        isNull,
      );
      // The billing account not readable: no currency.
      expect(
        estimateProjectCost(
          _usage(billing: _billing(currencyCode: null)),
          _prices(),
          now: _now,
        ),
        isNull,
      );
    });

    test('the currency of the billing account', () {
      var prices = [
        ..._prices(),
        ..._prices(currencyCode: 'USD', factor: 1.25),
      ];
      var eur = estimateProjectCost(_usage(), prices, now: _now)!;
      expect(eur.currencyCode, 'EUR');
      expect(eur.total, _amount(4.9896));
      var usd = estimateProjectCost(
        _usage(billing: _billing(currencyCode: 'USD')),
        prices,
        now: _now,
      )!;
      expect(usd.currencyCode, 'USD');
      expect(usd.total, _amount(4.9896 * 1.25));
      // No price in the account currency: no amount in another one.
      var none = estimateProjectCost(
        _usage(),
        _prices(currencyCode: 'USD'),
        now: _now,
      )!;
      expect(none.lines.map((line) => line.amount), everyElement(isNull));
      expect(none.total, 0);
    });
  });

  group('estimateAccounts', () {
    /// A project of [account] with a request based service of 1.5M
    /// requests, 100000 vCPU-s and 50000 GiB-s, 2 jobs, 1 GiB in Artifact
    /// Registry, and [firestore] or [instanceBased] when set; read at
    /// [readTime], `_now` by default.
    ProjectUsage project(
      String projectId, {
      String account = _account1,
      String currencyCode = 'EUR',
      int requests = 1500000,
      double billableSeconds = 100000,
      FirestoreUsage? firestore,
      bool instanceBased = false,
      DateTime? readTime,
    }) => ProjectUsage(
      projectId: projectId,
      readTime: readTime ?? _now,
      billing: _billing(account: account, currencyCode: currencyCode),
      firestore: firestore,
      cloudRun: [
        _requestBasedService(
          requests: requests,
          billableSeconds: billableSeconds,
        ),
        if (instanceBased) _instanceBasedService(),
      ],
      scheduler: _jobs(),
      artifactRegistry: [_repository('gcf-artifacts', 'europe-west1', _gib)],
    );

    final prices = [
      ..._prices(),
      ..._prices(currencyCode: 'USD', factor: 1.25),
    ];

    /// Each project estimated at its own read time.
    (ProjectUsage, ProjectEstimate) estimated(ProjectUsage usage) =>
        (usage, estimateProjectCost(usage, prices)!);

    final firestoreOverQuota = FirestoreUsage(
      databases: [FirestoreDatabaseInfo(id: '(default)', locationId: 'eur3')],
      days: [FirestoreDailyOps(day: '2026-11-13', reads: 150000)],
    );

    test('two projects of one account: the free tiers taken once', () {
      var projectA = estimated(
        project('my-project-a', firestore: firestoreOverQuota),
      );
      var projectB = estimated(project('my-project-b', instanceBased: true));
      // A: Firestore 0.10, Cloud Run 0.6 + 2.4 + 0.125, Scheduler 0.09,
      // Artifact Registry 0.05.
      expect(projectA.$2.total, _amount(3.365));
      expect(projectA.$2.month, '2026-11');
      // B: the same without Firestore, plus an instance based service.
      expect(projectB.$2.total, _amount(3.265 + 0.38));

      var accounts = estimateAccounts([projectA, projectB], now: _now);
      var account = accounts.single;
      expect(account.billingAccountName, _account1);
      expect(account.currencyCode, 'EUR');
      expect(account.projectCount, 2);
      expect(account.staleCount, 0);
      expect(account.gross, _amount(3.365 + 3.645));
      // Taken off once for the account:
      // - requests: 3M, 2M free: 2M x 4e-7 = 0.80 (not twice 1.5M);
      // - vCPU-s: 200000, 180000 free: 180000 x 2.4e-5 = 4.32;
      // - GiB-s: 100000, all free (360000): 0.25, not 360000 x 2.5e-6;
      // - instance based: 20000 vCPU-s and 10000 GiB-s, all free (240000
      //   and 450000): 0.38;
      // - job-days: 4 jobs x 15 days = 60, all free (93): 0.18;
      // - Artifact Registry: 2 GiB x half the month = 1 GiB-month, 0.5
      //   free: 0.05.
      // Not Firestore.
      expect(
        account.total,
        _amount(3.365 + 3.645 - (0.80 + 4.32 + 0.25 + 0.38 + 0.18 + 0.05)),
      );
      expect(account.total, _amount(1.03));
    });

    test('the instance based free tier, apart from the request based one', () {
      var usage = project('my-project-a');
      usage = ProjectUsage(
        projectId: usage.projectId,
        readTime: usage.readTime,
        billing: usage.billing,
        cloudRun: [
          ...?usage.cloudRun,
          CloudRunServiceUsage(
            name: 'my-instance-service',
            location: 'europe-west1',
            cpuLimit: 2,
            memoryBytes: _gib,
            requestBased: false,
            billableSeconds: 150000,
          ),
        ],
        scheduler: usage.scheduler,
        artifactRegistry: usage.artifactRegistry,
      );
      var account = estimateAccounts([estimated(usage)], now: _now).single;
      // Request based: 0.6 + 2.4 + 0.125, all free; instance based: 300000
      // vCPU-s x 1.8e-5 = 5.4, 240000 free (4.32), 150000 GiB-s x 2e-6 =
      // 0.30, all free; Scheduler 0.09 and Artifact Registry 0.05 free.
      expect(
        account.gross,
        _amount(0.6 + 2.4 + 0.125 + 5.4 + 0.30 + 0.09 + 0.05),
      );
      expect(account.total, _amount(5.4 - 4.32));
    });

    test('each project at its own read time, an older month left out', () {
      CloudSchedulerJobInfo job(String name) => CloudSchedulerJobInfo(
        name: name,
        location: 'europe-west1',
        state: 'ENABLED',
      );
      // A read on the 5th: 2 jobs x 5 days = 10 job-days, 0.03.
      var projectA = estimated(
        ProjectUsage(
          projectId: 'my-project-a',
          readTime: DateTime.utc(2026, 11, 5, 20),
          billing: _billing(),
          scheduler: [job('my-job-1'), job('my-job-2')],
        ),
      );
      // B read on the 15th: 2 x 15 = 30 job-days, 0.09; 3M requests, 1.2.
      var projectB = estimated(
        ProjectUsage(
          projectId: 'my-project-b',
          readTime: _now,
          billing: _billing(),
          scheduler: [job('my-job-3'), job('my-job-4')],
          cloudRun: [_requestBasedService(billableSeconds: 0)],
        ),
      );
      // C read in October, D too and alone in its account.
      var projectC = estimated(
        project('my-project-c', readTime: DateTime.utc(2026, 10, 20)),
      );
      var projectD = estimated(
        project(
          'my-project-d',
          account: _account2,
          readTime: DateTime.utc(2026, 10, 31, 20),
        ),
      );
      expect(projectA.$2.total, _amount(0.03));
      expect(projectB.$2.total, _amount(0.09 + 1.2));
      expect(projectC.$2.month, '2026-10');

      var accounts = estimateAccounts([
        projectA,
        projectB,
        projectC,
        projectD,
      ], now: _now);
      var account = accounts.first;
      expect(account.projectCount, 2);
      expect(account.staleCount, 1);
      expect(account.gross, _amount(0.03 + 1.29));
      // 40 job-days, all free (0.12); 3M requests, 2M free (0.80).
      expect(account.total, _amount(0.40));
      // An account read only last month: nothing added.
      var stale = accounts.last;
      expect(stale.billingAccountName, _account2);
      expect(stale.projectCount, 0);
      expect(stale.staleCount, 1);
      expect(stale.gross, 0);
      expect(stale.total, 0);
    });

    test('the projects with a product not read or not priced', () {
      var complete = estimated(project('my-project-a'));
      // Cloud Run failed.
      var failed = estimated(
        ProjectUsage(
          projectId: 'my-project-b',
          readTime: _now,
          billing: _billing(),
          scheduler: _jobs(),
          errors: {usageProductCloudRun: 'PERMISSION_DENIED'},
        ),
      );
      // Artifact Registry without price.
      var notPriced = (
        project('my-project-c'),
        estimateProjectCost(
          project('my-project-c'),
          _prices(artifactRegistry: false),
        )!,
      );
      // Partial too but read in October: left out, not counted.
      var stale = estimated(
        ProjectUsage(
          projectId: 'my-project-d',
          readTime: DateTime.utc(2026, 10, 20),
          billing: _billing(),
          errors: {usageProductScheduler: 'PERMISSION_DENIED'},
        ),
      );
      expect(complete.$2.isPartial, isFalse);
      expect(failed.$2.isPartial, isTrue);
      expect(notPriced.$2.isPartial, isTrue);
      expect(stale.$2.isPartial, isTrue);
      var account = estimateAccounts([
        complete,
        failed,
        notPriced,
        stale,
      ], now: _now).single;
      expect(account.projectCount, 3);
      expect(account.staleCount, 1);
      expect(account.partialCount, 2);
      expect(estimateAccounts([complete], now: _now).single.partialCount, 0);
    });

    test('a free tier never takes off more than the usage', () {
      var accounts = estimateAccounts([
        estimated(project('my-project-a', requests: 1000, billableSeconds: 10)),
      ], now: _now);
      expect(accounts.single.gross, greaterThan(0));
      // 2 jobs x 15 days = 30 of 93 free, 0.5 GiB-month of 0.5 free.
      expect(accounts.single.total, _amount(0));
    });

    test('two accounts and a USD account: one line each', () {
      var accounts = estimateAccounts([
        estimated(
          project(
            'my-project-d',
            account: _account3,
            currencyCode: 'USD',
            requests: 3000000,
            billableSeconds: 200000,
          ),
        ),
        estimated(project('my-project-a', firestore: firestoreOverQuota)),
        estimated(project('my-project-c', account: _account2)),
        estimated(project('my-project-b', instanceBased: true)),
      ], now: _now);
      expect(
        accounts.map(
          (account) => (account.billingAccountName, account.currencyCode),
        ),
        [(_account1, 'EUR'), (_account2, 'EUR'), (_account3, 'USD')],
      );
      expect(accounts.map((account) => account.projectCount), [2, 1, 1]);
      expect(accounts[0].total, _amount(1.03));
      // C alone: its requests, CPU and memory under the free tier, 30
      // job-days of 93, 0.5 GiB-month of 0.5.
      expect(accounts[1].gross, _amount(3.265));
      expect(accounts[1].total, _amount(0));
      // D in USD (prices x 1.25): 3M requests x 5e-7, 200000 vCPU-s x 3e-5,
      // 100000 GiB-s x 3.125e-6, 30 job-days x 0.00375, 0.5 GiB-month x
      // 0.125; the free parts at the USD prices.
      var gross = 1.5 + 6.0 + 0.3125 + 0.1125 + 0.0625;
      expect(accounts[2].gross, _amount(gross));
      expect(
        accounts[2].total,
        _amount(gross - (1.0 + 5.4 + 0.3125 + 0.1125 + 0.0625)),
      );
      expect(accounts[2].total, _amount(1.1));
    });
  });

  group('ProjectUsage', () {
    test('json round trip', () {
      var usage = ProjectUsage(
        projectId: 'my-project',
        readTime: _now,
        billing: _billing(),
        firestore: _firestore(),
        cloudRun: [_requestBasedService(), _deletedService()],
        scheduler: _jobs(),
        artifactRegistry: [
          _repository('gcf-artifacts', 'europe-west1', 3 * _gib ~/ 2),
        ],
        errors: {usageProductBilling: 'Internal error'},
      );
      var json = usage.toJson();
      var read = ProjectUsage.fromJson(
        (jsonDecode(jsonEncode(json)) as Map).cast<String, Object?>(),
      );
      expect(read.toJson(), json);
      expect(read.projectId, 'my-project');
      expect(read.readTime, _now);
      expect(read.billing!.currencyCode, 'EUR');
      expect(read.firestore!.otherDatabases.single.database.id, 'my-database');
      expect(read.cloudRun!.last.deleted, isTrue);
      expect(read.scheduler!.first.statusCodeName, 'NOT_FOUND');
      expect(read.artifactRegistry!.single.id, 'gcf-artifacts');
      expect(read.errors, {usageProductBilling: 'Internal error'});
      // The same estimate from the cache.
      expect(
        estimateProjectCost(read, _prices(), now: _now)!.total,
        _amount(estimateProjectCost(usage, _prices(), now: _now)!.total),
      );
    });

    test('json round trip, nothing read', () {
      var usage = ProjectUsage(
        projectId: 'my-project',
        readTime: _now,
        errors: {usageProductFirestore: 'Cloud Monitoring API not enabled'},
      );
      var json = usage.toJson();
      expect(json, {
        'projectId': 'my-project',
        'readTime': '2026-11-15T20:00:00.000Z',
        'errors': {usageProductFirestore: 'Cloud Monitoring API not enabled'},
      });
      var read = ProjectUsage.fromJson(
        (jsonDecode(jsonEncode(json)) as Map).cast<String, Object?>(),
      );
      expect(read.toJson(), json);
      expect(read.billing, isNull);
      expect(read.firestore, isNull);
      expect(read.cloudRun, isNull);
      expect(read.scheduler, isNull);
      expect(read.artifactRegistry, isNull);
    });
  });

  test('account free tiers', () {
    expect(cloudRunFreeMonthlyRequests, 2000000);
    expect(cloudRunFreeMonthlyCpuSeconds, 180000);
    expect(cloudRunFreeMonthlyGibSeconds, 360000);
    expect(cloudRunFreeMonthlyInstanceCpuSeconds, 240000);
    expect(cloudRunFreeMonthlyInstanceGibSeconds, 450000);
    expect(cloudSchedulerFreeMonthlyJobDays, 93);
    expect(artifactRegistryFreeGib, 0.5);
  });
}
