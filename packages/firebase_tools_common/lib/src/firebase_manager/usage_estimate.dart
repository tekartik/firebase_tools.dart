import 'dart:math';

import 'artifact_registry_api.dart';
import 'cloud_billing_api.dart';
import 'cloud_run_api.dart';
import 'cloud_scheduler_api.dart';
import 'cloud_storage_usage_api.dart';
import 'firestore_usage_api.dart';
import 'usage_time.dart';

part 'cloud_storage_estimate.dart';

/// Firestore: the [EstimateLine.product] of its line and its
/// [ProjectUsage.errors] key.
const usageProductFirestore = 'firestore';

/// Cloud Run: the [EstimateLine.product] of its line and its
/// [ProjectUsage.errors] key.
const usageProductCloudRun = 'cloudRun';

/// Cloud Scheduler: the [EstimateLine.product] of its line and its
/// [ProjectUsage.errors] key.
const usageProductScheduler = 'scheduler';

/// Artifact Registry: the [EstimateLine.product] of its line and its
/// [ProjectUsage.errors] key.
const usageProductArtifactRegistry = 'artifactRegistry';

/// Cloud Storage (every bucket of the project, the Firebase Storage one
/// included; displayed `Cloud Storage`): the [EstimateLine.product] of its
/// line and its [ProjectUsage.errors] key.
const usageProductCloudStorage = 'cloudStorage';

/// The [ProjectUsage.errors] key of a billing read that failed (not a
/// product: no [EstimateLine]).
const usageProductBilling = 'billing';

/// Cloud Run free tier of a billing account per month (request based
/// billing): requests.
const cloudRunFreeMonthlyRequests = 2000000;

/// Cloud Run free tier of a billing account per month (request based
/// billing): vCPU-seconds.
const cloudRunFreeMonthlyCpuSeconds = 180000;

/// Cloud Run free tier of a billing account per month (request based
/// billing): GiB-seconds.
const cloudRunFreeMonthlyGibSeconds = 360000;

/// Cloud Run free tier of a billing account per month (instance based
/// billing, apart from the request based one): vCPU-seconds.
const cloudRunFreeMonthlyInstanceCpuSeconds = 240000;

/// Cloud Run free tier of a billing account per month (instance based
/// billing, apart from the request based one): GiB-seconds.
const cloudRunFreeMonthlyInstanceGibSeconds = 450000;

/// Cloud Scheduler free tier of a billing account per month: 3 jobs, 93
/// job-days in the Catalog.
const cloudSchedulerFreeMonthlyJobDays = 93;

/// Artifact Registry free tier of a billing account per month: 0.5 GiB
/// (GiB-month).
const artifactRegistryFreeGib = 0.5;

/// The account free tiers per month, in the unit of their key, taken off
/// once per billing account by [estimateAccounts].
const _accountFreeTiers = {
  UsagePriceKey.runRequests: cloudRunFreeMonthlyRequests,
  UsagePriceKey.runCpuRequestBased: cloudRunFreeMonthlyCpuSeconds,
  UsagePriceKey.runMemoryRequestBased: cloudRunFreeMonthlyGibSeconds,
  UsagePriceKey.runCpuInstanceBased: cloudRunFreeMonthlyInstanceCpuSeconds,
  UsagePriceKey.runMemoryInstanceBased: cloudRunFreeMonthlyInstanceGibSeconds,
  UsagePriceKey.schedulerJobDays: cloudSchedulerFreeMonthlyJobDays,
  UsagePriceKey.artifactRegistryStorage: artifactRegistryFreeGib,
  UsagePriceKey.cloudStorageStandardStorage: cloudStorageFreeMonthlyGibMonths,
  UsagePriceKey.cloudStorageStandardClassA:
      cloudStorageFreeMonthlyClassAOperations,
  UsagePriceKey.cloudStorageStandardClassB:
      cloudStorageFreeMonthlyClassBOperations,
  UsagePriceKey.cloudStorageDownload: cloudStorageFreeMonthlyDownloadGib,
};

/// The account free tiers that cover the usage of some locations only, by
/// key (a key absent covers every location): a part priced in another
/// location stays out of the free tier sums of [estimateAccounts].
final _accountFreeTierLocations = <UsagePriceKey, bool Function(String)>{
  // The tier of `Standard Storage US Regional`.
  UsagePriceKey.cloudStorageStandardStorage:
      cloudStorageFreeTierRegions.contains,
  // The tiers of `Regional Standard Class A/B Operations`: the single
  // region buckets, any region, not the multi-region and dual-region ones.
  UsagePriceKey.cloudStorageStandardClassA: _isCloudStorageRegion,
  UsagePriceKey.cloudStorageStandardClassB: _isCloudStorageRegion,
};

/// True when [key] has an account free tier that covers a part priced in
/// [region] (null: no region, no free tier limited to some regions).
bool _inAccountFreeTier(UsagePriceKey key, String? region) {
  if (!_accountFreeTiers.containsKey(key)) {
    return false;
  }
  var covers = _accountFreeTierLocations[key];
  return covers == null || (region != null && covers(region));
}

const _defaultDatabaseId = '(default)';
const _bytesPerGib = 1 << 30;

/// Cloud Run defaults, the limits a deleted service is priced at.
const _defaultCpuLimit = 1.0;
const _defaultMemoryGib = 0.5;

/// The usage of a project read for its estimate (cached as json): each
/// product null when not used (its API not enabled, no Firestore database)
/// or when it failed (its message in [errors]).
class ProjectUsage {
  /// Project id.
  final String projectId;

  /// When the usage was read (UTC): the amounts are accrued to it.
  final DateTime readTime;

  /// The billing of the project, null when not readable (not a billing
  /// viewer) or failed ([usageProductBilling] in [errors]).
  final GoogleBillingInfo? billing;

  /// Firestore usage, null when not used or failed.
  final FirestoreUsage? firestore;

  /// Cloud Run services (gen 2 functions included), null when not used or
  /// failed.
  final List<CloudRunServiceUsage>? cloudRun;

  /// Cloud Scheduler jobs, null when not used or failed.
  final List<CloudSchedulerJobInfo>? scheduler;

  /// Artifact Registry repositories, null when not used or failed.
  final List<ArtifactRegistryRepositoryInfo>? artifactRegistry;

  /// Cloud Storage buckets
  /// ([FirebaseManagerClientCloudStorageExt.getCloudStorageUsage]), null when
  /// not read or failed; empty when no bucket was used (no line).
  final List<CloudStorageBucketUsage>? cloudStorage;

  /// The message of each product that failed, by product
  /// ([usageProductFirestore], [usageProductCloudRun],
  /// [usageProductScheduler], [usageProductArtifactRegistry],
  /// [usageProductCloudStorage], [usageProductBilling]).
  final Map<String, String> errors;

  /// The usage of a project, [readTime] kept in UTC.
  ProjectUsage({
    required this.projectId,
    required DateTime readTime,
    this.billing,
    this.firestore,
    this.cloudRun,
    this.scheduler,
    this.artifactRegistry,
    this.cloudStorage,
    this.errors = const {},
  }) : readTime = readTime.toUtc();

  /// From [toJson].
  factory ProjectUsage.fromJson(Map<String, Object?> json) {
    Map<String, Object?>? map(String key) =>
        (json[key] as Map?)?.cast<String, Object?>();
    List<T>? list<T>(String key, T Function(Map<String, Object?>) fromJson) {
      var items = json[key] as List?;
      return items == null
          ? null
          : [
              for (var item in items)
                fromJson((item as Map).cast<String, Object?>()),
            ];
    }

    var billing = map('billing');
    var firestore = map('firestore');
    return ProjectUsage(
      projectId: json['projectId'] as String,
      readTime: DateTime.parse(json['readTime'] as String),
      billing: billing == null ? null : GoogleBillingInfo.fromJson(billing),
      firestore: firestore == null ? null : FirestoreUsage.fromJson(firestore),
      cloudRun: list('cloudRun', CloudRunServiceUsage.fromJson),
      scheduler: list('scheduler', CloudSchedulerJobInfo.fromJson),
      artifactRegistry: list(
        'artifactRegistry',
        ArtifactRegistryRepositoryInfo.fromJson,
      ),
      cloudStorage: list('cloudStorage', CloudStorageBucketUsage.fromJson),
      errors: {...?(json['errors'] as Map?)?.cast<String, String>()},
    );
  }

  /// Json form read back by [ProjectUsage.fromJson], a product not read
  /// left out.
  Map<String, Object?> toJson() => {
    'projectId': projectId,
    'readTime': readTime.toIso8601String(),
    'billing': ?billing?.toJson(),
    'firestore': ?firestore?.toJson(),
    if (cloudRun case var services?)
      'cloudRun': [for (var service in services) service.toJson()],
    if (scheduler case var jobs?)
      'scheduler': [for (var job in jobs) job.toJson()],
    if (artifactRegistry case var repositories?)
      'artifactRegistry': [
        for (var repository in repositories) repository.toJson(),
      ],
    if (cloudStorage case var buckets?)
      'cloudStorage': [for (var bucket in buckets) bucket.toJson()],
    if (errors.isNotEmpty) 'errors': errors,
  };

  @override
  String toString() => 'ProjectUsage($projectId, $readTime)';
}

/// A line of an estimate: a product ([ProjectEstimate.lines]) or one of its
/// items ([details]).
class EstimateLine {
  /// The product: [usageProductFirestore], [usageProductCloudRun],
  /// [usageProductScheduler], [usageProductArtifactRegistry] or
  /// [usageProductCloudStorage].
  final String product;

  /// The item of a detail line, null for a product line: the database id
  /// (`(default)`) for Firestore, `<location>/<name>` for a Cloud Run
  /// service or a Scheduler job, `<location>/<id>` for an Artifact Registry
  /// repository, `<location>/<bucket>` for a Cloud Storage bucket.
  final String? item;

  /// The amount accrued to date, in [ProjectEstimate.currencyCode]; null
  /// when no price was found for a usage of the line ("no price found").
  ///
  /// A product line sums the [details] that have an amount (0 without
  /// details); it is null only when it has details and none has an amount.
  final double? amount;

  /// What was priced, as text: the usage, and the free part taken off.
  final String usage;

  /// The items of a product line (the databases, services, jobs,
  /// repositories or buckets, in the order of the usage read), empty for a
  /// detail.
  final List<EstimateLine> details;

  /// A line.
  EstimateLine({
    required this.product,
    required this.amount,
    required this.usage,
    this.item,
    this.details = const [],
  });

  @override
  String toString() =>
      '${item ?? product}: ${amount ?? 'no price found'} ($usage)';
}

/// The estimate of a project ([estimateProjectCost]): the amount of each
/// product used, accrued to the read time of its usage, without the free
/// tiers of its billing account (see [estimateAccounts]).
class ProjectEstimate {
  /// The currency of the amounts, that of the billing account (`EUR`).
  final String currencyCode;

  /// The Pacific month the amounts are accrued in, `2026-11`.
  final String month;

  /// One line per product read, in the order Firestore, Cloud Run,
  /// Scheduler, Artifact Registry, Cloud Storage.
  final List<EstimateLine> lines;

  /// The usage and the amount priced per account free tier key (only the
  /// details that have an amount, the ones in [total]): what
  /// [estimateAccounts] takes the free tiers off.
  final Map<UsagePriceKey, _FreeTierUsage> _freeTierUsages;

  /// True when a priced product failed to read (its key in
  /// [ProjectUsage.errors]): it has no line.
  final bool _productFailed;

  ProjectEstimate._(
    this._freeTierUsages,
    this._productFailed, {
    required this.currencyCode,
    required this.month,
    required this.lines,
  });

  /// The sum of the lines that have an amount.
  double get total => lines.fold(0.0, (sum, line) => sum + (line.amount ?? 0));

  /// True when [total] leaves out part of the usage: a priced product
  /// (Firestore, Cloud Run, Scheduler, Artifact Registry, Cloud Storage)
  /// failed to read (in
  /// [ProjectUsage.errors]), or a line or a detail has no amount (no price
  /// found). Show the total as partial then; a product not used is not
  /// missing.
  bool get isPartial =>
      _productFailed ||
      lines.any(
        (line) =>
            line.amount == null ||
            line.details.any((detail) => detail.amount == null),
      );

  @override
  String toString() => 'ProjectEstimate($month $total $currencyCode, $lines)';
}

/// A usage of an account free tier key and its amount.
typedef _FreeTierUsage = ({double usage, double amount});

/// The estimate of the projects of a billing account read
/// ([estimateAccounts]).
class AccountEstimate {
  /// The billing account, `billingAccounts/000000-000000-000000`.
  final String billingAccountName;

  /// The currency of the amounts, that of the billing account.
  final String currencyCode;

  /// The number of projects of the account added, the ones estimated in the
  /// Pacific month of the `now` of [estimateAccounts].
  final int projectCount;

  /// The number of projects of the account left out: estimated in another
  /// month (read before this month), in none of the sums.
  final int staleCount;

  /// The number of projects of [projectCount] whose estimate is partial
  /// ([ProjectEstimate.isPartial]: a product not read or not priced): their
  /// part of [gross] and [total] is missing.
  final int partialCount;

  /// The sum of the project totals ([ProjectEstimate.total]).
  final double gross;

  /// [gross] less the account free tiers, taken off once: Cloud Run
  /// requests, CPU and memory (request based, and instance based apart),
  /// Scheduler job-days, Artifact Registry GiB, and Cloud Storage US regional
  /// Standard GiB-months, regional Standard class A and B operations and
  /// downloads, each at most the amount of its usage.
  final double total;

  /// An account estimate.
  AccountEstimate({
    required this.billingAccountName,
    required this.currencyCode,
    required this.projectCount,
    required this.gross,
    required this.total,
    this.staleCount = 0,
    this.partialCount = 0,
  });

  @override
  String toString() =>
      'AccountEstimate($billingAccountName, $projectCount projects'
      '${partialCount > 0 ? ' ($partialCount partial)' : ''}'
      '${staleCount > 0 ? ' ($staleCount left out)' : ''}, '
      '$total $currencyCode, $gross before)';
}

/// The cost estimate of [usage] with [prices] (Catalog SKUs, only the ones
/// in the currency of its billing account are used), accrued to the read
/// time of the usage ([ProjectUsage.readTime]): each project is estimated
/// with its own read time, its Pacific month and days so far. [now] (UTC)
/// replaces the read time, for tests.
///
/// One line per product read (a product null in [usage] has none), each with
/// one detail per item:
/// - Firestore: the `(default)` database per Pacific day of the month,
///   (count - daily free quota) x the price of its location, plus its
///   storage over 1 GiB x the GiB-month price x days so far / days of the
///   month; the other databases in full, at the prices of their location.
/// - Cloud Run: requests, vCPU-seconds and GiB-seconds x their prices,
///   request based SKUs for a request based service, the instance based
///   ones of its region otherwise (its requests are not billed); a deleted
///   service at the Cloud Run defaults, 1 vCPU and 512 MiB.
/// - Scheduler: every job (any state) x the Pacific days so far x the
///   job-day price.
/// - Artifact Registry: GiB x the GiB-month price x days so far / days of
///   the month.
/// - Cloud Storage: one detail per bucket (none for an empty list): its GiB
///   months of each storage class x the price of the class in its location,
///   its class A and B operations at the prices of its main class, its data
///   sent as downloads (see [cloudStorageFreeMonthlyDownloadGib]); the data
///   sent by a Google managed bucket ([isGoogleManagedBucket]) or by a
///   bucket mounted by a Cloud Run service of the project in the bucket's
///   location ([CloudRunServiceUsage.mountedBuckets] of
///   [ProjectUsage.cloudRun]: read inside Google) is not priced, the legacy
///   `<project>.appspot.com` bucket has its no-cost levels taken off (see
///   [firebaseAppspotBucketFreeGib]).
///
/// The free tiers of the billing account are not taken off (see
/// [estimateAccounts]). A usage without price makes its detail amount null
/// ("no price found"); a usage of 0 needs no price.
///
/// Null when there is no amount to compute: billing not readable
/// ([ProjectUsage.billing] null), disabled (a Spark project) or its account
/// not readable (no currency).
ProjectEstimate? estimateProjectCost(
  ProjectUsage usage,
  List<SkuPrice> prices, {
  DateTime? now,
}) {
  var currencyCode = _currencyCodeOf(usage);
  if (currencyCode == null) {
    return null;
  }
  var month = _Month.of(now ?? usage.readTime);
  var products = _products(usage, _pricesIn(prices, currencyCode), month);
  // What the account free tiers apply to: the parts of the details in the
  // total.
  var freeTierUsages = <UsagePriceKey, _FreeTierUsage>{};
  for (var product in products) {
    for (var item in product.items) {
      if (item.amount == null) {
        continue;
      }
      for (var part in item.parts) {
        var key = part.key;
        if (key != null && _inAccountFreeTier(key, part.region)) {
          var sum = freeTierUsages[key];
          freeTierUsages[key] = (
            usage: (sum?.usage ?? 0) + part.usage,
            amount: (sum?.amount ?? 0) + (part.amount ?? 0),
          );
        }
      }
    }
  }
  return ProjectEstimate._(
    freeTierUsages,
    _pricedProducts.any(usage.errors.containsKey),
    currencyCode: currencyCode,
    month: month.prefix,
    lines: [for (var product in products) product.line],
  );
}

/// The products the estimate prices, the [ProjectUsage.errors] keys that make
/// it partial ([ProjectEstimate.isPartial]).
const _pricedProducts = [
  usageProductFirestore,
  usageProductCloudRun,
  usageProductScheduler,
  usageProductArtifactRegistry,
  usageProductCloudStorage,
];

/// The estimates of [projects] (their usage and their
/// [estimateProjectCost], each accrued to its own read time) added per
/// billing account and currency, sorted by account then currency; a project
/// without billing account is left out.
///
/// Only the estimates of the Pacific month of [now] (UTC) are added: one of
/// another month (read before this month) is in none of the sums, counted
/// in [AccountEstimate.staleCount].
///
/// [AccountEstimate.gross] is the sum of the project totals,
/// [AccountEstimate.total] takes off it, once per account, the free tiers
/// (Cloud Run 2000000 requests, 180000 vCPU-seconds and 360000 GiB-seconds
/// of request based services, 240000 vCPU-seconds and 450000 GiB-seconds of
/// instance based ones, Scheduler 93 job-days, Artifact Registry 0.5
/// GiB-month, Cloud Storage 5 GiB-months of Standard storage in
/// [cloudStorageFreeTierRegions], 5000 class A and 50000 class B operations
/// of the single region Standard buckets, 100 GiB of downloads) from the
/// usage the estimates priced, at its prices, never more than that usage's
/// amount. Nothing is priced again.
List<AccountEstimate> estimateAccounts(
  List<(ProjectUsage, ProjectEstimate)> projects, {
  required DateTime now,
}) {
  var month = _Month.of(now).prefix;
  var accounts = <(String, String), _AccountSum>{};
  for (var (usage, estimate) in projects) {
    var accountName = usage.billing?.billingAccountName;
    if (accountName == null) {
      continue;
    }
    var account = accounts.putIfAbsent((
      accountName,
      estimate.currencyCode,
    ), _AccountSum.new);
    if (estimate.month != month) {
      account.staleCount++;
      continue;
    }
    account.projectCount++;
    if (estimate.isPartial) {
      account.partialCount++;
    }
    account.gross += estimate.total;
    estimate._freeTierUsages.forEach(account.add);
  }
  var keys = accounts.keys.toList()
    ..sort((a, b) {
      var byAccount = a.$1.compareTo(b.$1);
      return byAccount != 0 ? byAccount : a.$2.compareTo(b.$2);
    });
  return [
    for (var key in keys)
      if (accounts[key] case var account?)
        AccountEstimate(
          billingAccountName: key.$1,
          currencyCode: key.$2,
          projectCount: account.projectCount,
          staleCount: account.staleCount,
          partialCount: account.partialCount,
          gross: account.gross,
          // Rounding only could make it negative, the free parts are at most
          // the amounts they cover.
          total: max(0, account.gross - account.free),
        ),
  ];
}

/// The currency of the billing account of [usage], null when billing is not
/// readable, disabled or its account not readable.
String? _currencyCodeOf(ProjectUsage usage) {
  var billing = usage.billing;
  return billing != null && billing.enabled ? billing.currencyCode : null;
}

/// The SKUs of [prices] in [currencyCode]: never an amount in another
/// currency.
List<SkuPrice> _pricesIn(List<SkuPrice> prices, String currencyCode) =>
    prices.where((sku) => sku.currencyCode == currencyCode).toList();

/// The Pacific month of an instant: its days so far (today included) and
/// its number of days.
class _Month {
  /// `2026-11`, the start of the Pacific days of the month.
  final String prefix;

  /// The days of the month so far, today included (15 on the 15th).
  final int daysSoFar;

  /// The number of days of the month.
  final int days;

  /// The whole hours since the Pacific month start: the period the Cloud
  /// Storage reader integrates the storage over.
  final int hours;

  _Month(this.prefix, this.daysSoFar, this.days, this.hours);

  /// The Pacific month of [now].
  factory _Month.of(DateTime now) {
    var utc = now.toUtc();
    // `2026-11-15`
    var day = pacificDay(utc);
    var year = int.parse(day.substring(0, 4));
    var month = int.parse(day.substring(5, 7));
    return _Month(
      day.substring(0, 7),
      int.parse(day.substring(8, 10)),
      DateTime.utc(year, month + 1, 0).day,
      utc.difference(pacificMonthStart(utc)).inHours,
    );
  }

  /// The share of the month so far, days so far / days of the month.
  double get share => daysSoFar / days;
}

/// A usage priced: [usage] in the unit of [key] (after a free quota of the
/// project, if any) and its amount, null when no price was found.
class _Part {
  /// Null for a usage no key prices (a legacy Cloud Storage class).
  final UsagePriceKey? key;
  final double usage;
  final double? amount;

  /// The location priced, for the account free tiers limited to some
  /// locations.
  final String? region;

  _Part(this.key, this.usage, this.amount, {this.region});
}

/// [usage] of [key] in [region] priced at the unit price of its SKU (no
/// free part: taken off before or by [estimateAccounts]); a usage of 0
/// needs no price, no region gives no price.
_Part _price(
  List<SkuPrice> prices,
  UsagePriceKey key,
  num usage, {
  required String? region,
}) {
  if (usage <= 0) {
    return _Part(key, 0, 0, region: region);
  }
  var value = usage.toDouble();
  var sku = region == null ? null : pickSkuPrice(prices, key, region: region);
  return _Part(
    key,
    value,
    sku == null ? null : value * sku.unitPrice,
    region: region,
  );
}

/// [usage] that no key prices: no price found, unless 0.
_Part _unpriced(num usage) =>
    usage <= 0 ? _Part(null, 0, 0) : _Part(null, usage.toDouble(), null);

/// An item of a product (a database, a service, a job, a repository).
class _Item {
  final String item;
  final String usage;
  final List<_Part> parts;

  _Item(this.item, this.usage, this.parts);

  /// The sum of [parts], null when one has no price.
  double? get amount {
    var sum = 0.0;
    for (var part in parts) {
      var amount = part.amount;
      if (amount == null) {
        return null;
      }
      sum += amount;
    }
    return sum;
  }
}

/// A product and its items.
class _Product {
  final String product;
  final String usage;
  final List<_Item> items;

  _Product(this.product, this.usage, this.items);

  EstimateLine get line {
    var amounts = [for (var item in items) item.amount];
    return EstimateLine(
      product: product,
      amount: amounts.isNotEmpty && amounts.every((amount) => amount == null)
          ? null
          : amounts.nonNulls.fold<double>(0, (sum, amount) => sum + amount),
      usage: usage,
      details: [
        for (var (i, item) in items.indexed)
          EstimateLine(
            product: product,
            item: item.item,
            amount: amounts[i],
            usage: item.usage,
          ),
      ],
    );
  }
}

/// The projects of an account: their gross and, per account free tier key,
/// the usage and the amount they priced.
class _AccountSum {
  var projectCount = 0;
  var staleCount = 0;
  var partialCount = 0;
  var gross = 0.0;
  final _usage = <UsagePriceKey, double>{};
  final _amount = <UsagePriceKey, double>{};

  void add(UsagePriceKey key, _FreeTierUsage priced) {
    _usage[key] = (_usage[key] ?? 0) + priced.usage;
    _amount[key] = (_amount[key] ?? 0) + priced.amount;
  }

  /// Per key, the share of its amount the free tier covers (all of it when
  /// the usage is under the tier): the free tier at the prices of the usage.
  double get free {
    var free = 0.0;
    for (var MapEntry(key: key, value: usage) in _usage.entries) {
      var tier = _accountFreeTiers[key] ?? 0;
      if (usage > 0) {
        free += (_amount[key] ?? 0) * min(1, tier / usage);
      }
    }
    return free;
  }
}

/// The products read of [usage] priced with [prices] (one currency).
List<_Product> _products(
  ProjectUsage usage,
  List<SkuPrice> prices,
  _Month month,
) => [
  if (usage.firestore case var firestore?)
    _firestoreProduct(firestore, prices, month),
  if (usage.cloudRun case var services?) _cloudRunProduct(services, prices),
  if (usage.scheduler case var jobs?) _schedulerProduct(jobs, prices, month),
  if (usage.artifactRegistry case var repositories?)
    _artifactRegistryProduct(repositories, prices, month),
  // No bucket used: no line.
  if (usage.cloudStorage case var buckets? when buckets.isNotEmpty)
    _cloudStorageProduct(
      usage.projectId,
      buckets,
      usage.cloudRun ?? const [],
      prices,
      month,
    ),
];

_Product _firestoreProduct(
  FirestoreUsage firestore,
  List<SkuPrice> prices,
  _Month month,
) {
  var defaultDatabase = firestore.databases
      .where((database) => database.id == _defaultDatabaseId)
      .firstOrNull;
  var defaultDays = firestore.days
      .where((day) => day.day.startsWith(month.prefix))
      .toList();
  var databases = [
    // The reader gives the (default) days even when it does not exist.
    if (defaultDatabase != null ||
        firestore.storageBytes != null ||
        defaultDays.any((day) => day.reads + day.writes + day.deletes > 0))
      _FirestoreDatabase(
        _defaultDatabaseId,
        defaultDatabase?.locationId,
        defaultDays,
        firestore.storageBytes,
        freeQuota: true,
      ),
    for (var other in firestore.otherDatabases)
      _FirestoreDatabase(
        other.database.id,
        other.database.locationId,
        other.days.where((day) => day.day.startsWith(month.prefix)).toList(),
        other.storageBytes,
        freeQuota: false,
      ),
  ];
  var reads = 0;
  var writes = 0;
  var deletes = 0;
  var storedGib = 0.0;
  for (var database in databases) {
    reads += database.reads;
    writes += database.writes;
    deletes += database.deletes;
    storedGib += database.storedGib;
  }
  return _Product(
    usageProductFirestore,
    _texts([
      _plural(databases.length, 'database', 'databases'),
      'reads ${_count(reads)}',
      'writes ${_count(writes)}',
      'deletes ${_count(deletes)}',
      'stored ${_gibText(storedGib)}',
    ]),
    [for (var database in databases) database.item(prices, month)],
  );
}

/// A Firestore database of the month, with the daily free quota for
/// `(default)` ([freeQuota]).
class _FirestoreDatabase {
  final String id;
  final String? locationId;
  final bool freeQuota;
  final double storedGib;
  var reads = 0;
  var writes = 0;
  var deletes = 0;
  var billedReads = 0;
  var billedWrites = 0;
  var billedDeletes = 0;

  _FirestoreDatabase(
    this.id,
    this.locationId,
    List<FirestoreDailyOps> days,
    int? storageBytes, {
    required this.freeQuota,
  }) : storedGib = (storageBytes ?? 0) / _bytesPerGib {
    int billed(int count, int free) => freeQuota ? max(0, count - free) : count;
    for (var day in days) {
      reads += day.reads;
      writes += day.writes;
      deletes += day.deletes;
      billedReads += billed(day.reads, firestoreFreeDailyReads);
      billedWrites += billed(day.writes, firestoreFreeDailyWrites);
      billedDeletes += billed(day.deletes, firestoreFreeDailyDeletes);
    }
  }

  _Item item(List<SkuPrice> prices, _Month month) {
    var freeGib = freeQuota ? firestoreFreeStorageBytes / _bytesPerGib : 0;
    var billedGib = max(0.0, storedGib - freeGib);
    String ops(String name, int count, int billed) =>
        '$name ${_count(count)}'
        '${count > billed ? ' (${_count(count - billed)} free)' : ''}';
    return _Item(
      id,
      _texts([
        '$id ${locationId ?? '(location unknown)'}',
        ops('reads', reads, billedReads),
        ops('writes', writes, billedWrites),
        ops('deletes', deletes, billedDeletes),
        'stored ${_gibText(storedGib)}${freeQuota ? ' (1 GiB free)' : ''}',
        if (!freeQuota) 'no free quota',
      ]),
      [
        _price(
          prices,
          UsagePriceKey.firestoreReads,
          billedReads,
          region: locationId,
        ),
        _price(
          prices,
          UsagePriceKey.firestoreWrites,
          billedWrites,
          region: locationId,
        ),
        _price(
          prices,
          UsagePriceKey.firestoreDeletes,
          billedDeletes,
          region: locationId,
        ),
        _price(
          prices,
          UsagePriceKey.firestoreStorage,
          billedGib * month.share,
          region: locationId,
        ),
      ],
    );
  }
}

_Product _cloudRunProduct(
  List<CloudRunServiceUsage> services,
  List<SkuPrice> prices,
) {
  var requests = 0;
  var cpuSeconds = 0.0;
  var gibSeconds = 0.0;
  var items = <_Item>[];
  for (var service in services) {
    var memoryBytes = service.memoryBytes;
    var assumed = service.cpuLimit == null || memoryBytes == null;
    var serviceCpuSeconds =
        (service.cpuLimit ?? _defaultCpuLimit) * service.billableSeconds;
    var serviceGibSeconds =
        (memoryBytes == null ? _defaultMemoryGib : memoryBytes / _bytesPerGib) *
        service.billableSeconds;
    requests += service.requests;
    cpuSeconds += serviceCpuSeconds;
    gibSeconds += serviceGibSeconds;
    var requestBased = service.requestBased;
    var region = service.location;
    items.add(
      _Item(
        '${service.location}/${service.name}',
        _texts([
          '${service.name} ${service.location}',
          '${_count(service.requests)} requests',
          '${_count(serviceCpuSeconds)} vCPU-s',
          '${_count(serviceGibSeconds)} GiB-s',
          if (!requestBased) 'instance based, requests not billed',
          if (service.deleted) 'deleted',
          if (assumed) 'priced at 1 vCPU, 512 MiB (the Cloud Run defaults)',
        ]),
        [
          if (requestBased)
            _price(
              prices,
              UsagePriceKey.runRequests,
              service.requests,
              region: region,
            ),
          _price(
            prices,
            requestBased
                ? UsagePriceKey.runCpuRequestBased
                : UsagePriceKey.runCpuInstanceBased,
            serviceCpuSeconds,
            region: region,
          ),
          _price(
            prices,
            requestBased
                ? UsagePriceKey.runMemoryRequestBased
                : UsagePriceKey.runMemoryInstanceBased,
            serviceGibSeconds,
            region: region,
          ),
        ],
      ),
    );
  }
  return _Product(
    usageProductCloudRun,
    _texts([
      _plural(services.length, 'service', 'services'),
      '${_count(requests)} requests',
      '${_count(cpuSeconds)} vCPU-s',
      '${_count(gibSeconds)} GiB-s',
    ]),
    items,
  );
}

_Product _schedulerProduct(
  List<CloudSchedulerJobInfo> jobs,
  List<SkuPrice> prices,
  _Month month,
) {
  var jobDays = month.daysSoFar;
  return _Product(
    usageProductScheduler,
    _texts([
      _plural(jobs.length, 'job', 'jobs'),
      '${jobs.length * jobDays} job-days',
    ]),
    [
      for (var job in jobs)
        _Item(
          '${job.location}/${job.name}',
          _texts([
            '${job.name} ${job.location}',
            '$jobDays job-days',
            if (job.state != 'ENABLED') '${job.state.toLowerCase()}, billed',
          ]),
          [
            _price(
              prices,
              UsagePriceKey.schedulerJobDays,
              jobDays,
              region: job.location,
            ),
          ],
        ),
    ],
  );
}

_Product _artifactRegistryProduct(
  List<ArtifactRegistryRepositoryInfo> repositories,
  List<SkuPrice> prices,
  _Month month,
) {
  var totalGib = 0.0;
  var items = <_Item>[];
  for (var repository in repositories) {
    var gib = repository.sizeBytes / _bytesPerGib;
    totalGib += gib;
    items.add(
      _Item(
        '${repository.location}/${repository.id}',
        _texts(['${repository.id} ${repository.location}', _gibText(gib)]),
        [
          _price(
            prices,
            UsagePriceKey.artifactRegistryStorage,
            gib * month.share,
            region: repository.location,
          ),
        ],
      ),
    );
  }
  return _Product(
    usageProductArtifactRegistry,
    _texts([
      _plural(repositories.length, 'repository', 'repositories'),
      _gibText(totalGib),
    ]),
    items,
  );
}

/// The parts of a usage text.
String _texts(List<String> parts) => parts.join(' · ');

/// `1 job`, `2 jobs`.
String _plural(int count, String one, String many) =>
    '$count ${count == 1 ? one : many}';

/// `1.50 GiB`.
String _gibText(double gib) => '${gib.toStringAsFixed(2)} GiB';

/// A count as `950`, `12.3K`, `1.5M`.
String _count(num value) {
  String oneDecimal(num value) {
    var text = value.toStringAsFixed(1);
    return text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
  }

  if (value >= 1e6) {
    return '${oneDecimal(value / 1e6)}M';
  }
  if (value >= 1e3) {
    return '${oneDecimal(value / 1e3)}K';
  }
  return oneDecimal(value);
}
