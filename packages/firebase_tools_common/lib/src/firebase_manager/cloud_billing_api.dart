import 'cloud_storage_usage_api.dart';
import 'firebase_manager_client.dart';

/// Cloud Billing API url (v1): the billing of the projects, the billing
/// accounts and the Catalog of the prices.
const _cloudBillingUrl = 'https://cloudbilling.googleapis.com/v1';

// The Catalog service ids of the products priced.
const _firestoreServiceId = 'EE2C-7FAC-5E08';
const _cloudRunServiceId = '152E-C115-5142';
const _cloudSchedulerServiceId = '1F14-4801-0E16';
const _artifactRegistryServiceId = '149C-F9EC-3994';
const _cloudStorageServiceId = '95FF-2EF5-5EA1';

/// The Catalog service region of the multi-region bucket locations (the
/// others are their own: `europe-west6`, `eur4`).
const _cloudStorageMultiRegionSkuRegions = {
  'eu': 'europe',
  'us': 'us',
  'asia': 'asia',
};

/// The location type of a Cloud Storage storage SKU from its description:
/// `Standard Storage Netherlands Dual-region` and `Standard Storage
/// Finland/Netherlands Dual-region` are dual-region ones, `Standard Storage
/// Europe Multi-region` a multi-region one, `Standard Storage Netherlands` a
/// single region one.
CloudStorageLocationType _cloudStorageSkuLocationType(String description) {
  var text = description.toLowerCase();
  if (text.contains('dual-region')) {
    return CloudStorageLocationType.dualRegion;
  }
  if (text.contains('multi-region')) {
    return CloudStorageLocationType.multiRegion;
  }
  return CloudStorageLocationType.region;
}

/// Region of the SKUs priced the same everywhere.
const _globalRegion = 'global';

/// Marks the Firestore SKU of the database that has the free quota, before or
/// after its location label.
const _freeTierMark = '(with free tier)';

/// The Catalog label of the Firestore multi-region locations (the regional
/// ones are matched on the region of their SKU), compared ignoring case: the
/// Catalog writes both `Nam7` and `nam7`.
const _firestoreMultiRegionLabels = {
  'eur3': 'Europe 3',
  'nam5': 'North America 5',
  'nam7': 'Nam7',
};

/// The billing of a project (Cloud Billing API).
class GoogleBillingInfo {
  /// True when billing is enabled (a Blaze project), false for a Spark one.
  final bool enabled;

  /// Billing account, `billingAccounts/000000-000000-000000`, null when the
  /// project has none.
  final String? billingAccountName;

  /// Currency of the billing account (`EUR`, `USD`), null when billing is
  /// disabled or the account is not readable (not a billing viewer).
  final String? currencyCode;

  /// The billing of a project.
  GoogleBillingInfo({
    required this.enabled,
    this.billingAccountName,
    this.currencyCode,
  });

  /// From [toJson].
  factory GoogleBillingInfo.fromJson(Map<String, Object?> json) =>
      GoogleBillingInfo(
        enabled: json['enabled'] as bool? ?? false,
        billingAccountName: json['billingAccountName'] as String?,
        currencyCode: json['currencyCode'] as String?,
      );

  /// Json form read back by [GoogleBillingInfo.fromJson].
  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'billingAccountName': ?billingAccountName,
    'currencyCode': ?currencyCode,
  };

  @override
  String toString() => enabled
      ? '${billingAccountName ?? 'no billing account'} '
            '${currencyCode ?? '(currency not readable)'}'
      : 'billing disabled';
}

/// One tier of a Catalog price: [unitPrice] applies from [startAmount] up to
/// the start of the next tier.
class SkuTier {
  /// Usage (in the SKU's usage unit) from which [unitPrice] applies.
  final double startAmount;

  /// Price of one usage unit in this tier, in the SKU's currency.
  final double unitPrice;

  /// A tier.
  SkuTier({required this.startAmount, required this.unitPrice});

  /// From a Catalog `tieredRates` item (`startUsageAmount`, `unitPrice` as a
  /// `Money`: `units` and `nanos`) or from [toJson].
  factory SkuTier.fromJson(Map<String, Object?> json) {
    var money = json['unitPrice'];
    if (money is Map) {
      // Catalog form, `units` is an int64 sent as a string.
      return SkuTier(
        startAmount: (json['startUsageAmount'] as num?)?.toDouble() ?? 0,
        unitPrice:
            (num.tryParse('${money['units'] ?? 0}') ?? 0) +
            ((money['nanos'] as num?) ?? 0) / 1e9,
      );
    }
    return SkuTier(
      startAmount: (json['startAmount'] as num?)?.toDouble() ?? 0,
      unitPrice: (json['unitPrice'] as num?)?.toDouble() ?? 0,
    );
  }

  /// Json form read back by [SkuTier.fromJson].
  Map<String, Object?> toJson() => {
    'startAmount': startAmount,
    'unitPrice': unitPrice,
  };

  @override
  String toString() => 'from $startAmount: $unitPrice';
}

/// The price of a Cloud Billing Catalog SKU, in the currency it was read in.
class SkuPrice {
  /// SKU id, `2DA5-55D3-E679`.
  final String skuId;

  /// Catalog service id of the SKU, `152E-C115-5142` (Cloud Run).
  final String serviceId;

  /// Description: `Requests`,
  /// `Cloud Firestore Read Ops Europe 3 (with free tier)`.
  final String description;

  /// Unit of the usage priced: `count`, `s` (seconds), `GiBy.s` (GiB
  /// seconds), `GiBy.mo` (GiB months).
  final String usageUnit;

  /// Currency of the prices (`EUR`), null when not reported.
  final String? currencyCode;

  /// The regions the SKU applies to: the regions of its geo taxonomy when it
  /// has some (Firestore: `[europe-west1]` for Belgium, three regions for
  /// Europe 3), else its service regions (`[global]` for a global SKU, the
  /// tier 1 regions for the Cloud Run request based ones).
  final List<String> regions;

  /// The service regions of the SKU, as the Catalog lists them
  /// (`serviceRegions`): `[europe-west6]` for Zurich, `[europe]` for a
  /// Europe multi-region SKU whose [regions] are the European regions,
  /// `[eur4]` for a predefined dual-region, `[global]`. The Cloud Storage
  /// storage SKUs are picked on them.
  ///
  /// Empty when not known (a price cached before it was kept): such a price
  /// is never picked for the Cloud Storage storage.
  final List<String> serviceRegions;

  /// The price tiers, by increasing [SkuTier.startAmount] (the first starts
  /// at 0). The amounts are per Catalog aggregation period: per project and
  /// day for Firestore, per billing account and month for the others.
  final List<SkuTier> tiers;

  /// A price.
  SkuPrice({
    required this.skuId,
    required this.serviceId,
    required this.description,
    required this.usageUnit,
    this.currencyCode,
    this.regions = const [],
    this.serviceRegions = const [],
    this.tiers = const [],
  });

  /// From a Catalog `services.skus.list` item (its `name`,
  /// `services/<s>/skus/<id>`, `pricingInfo`, `serviceRegions`,
  /// `geoTaxonomy`; the last `pricingInfo` is the current one) or from
  /// [toJson] (a json without `serviceRegions`, cached before they were kept,
  /// gives empty [serviceRegions]).
  factory SkuPrice.fromJson(Map<String, Object?> json) {
    var tiers = json['tiers'];
    if (tiers is List) {
      // [toJson] form.
      return SkuPrice(
        skuId: json['skuId'] as String,
        serviceId: json['serviceId'] as String,
        description: json['description'] as String? ?? '',
        usageUnit: json['usageUnit'] as String? ?? '',
        currencyCode: json['currencyCode'] as String?,
        regions: (json['regions'] as List?)?.cast<String>() ?? const [],
        serviceRegions:
            (json['serviceRegions'] as List?)?.cast<String>() ?? const [],
        tiers: [
          for (var tier in tiers)
            SkuTier.fromJson((tier as Map).cast<String, Object?>()),
        ],
      );
    }
    // services/<serviceId>/skus/<skuId>
    var parts = (json['name'] as String? ?? '').split('/');
    var pricingInfo = (json['pricingInfo'] as List?) ?? const [];
    var expression =
        ((pricingInfo.isEmpty
                    ? null
                    : pricingInfo.last as Map)?['pricingExpression']
                as Map?)
            ?.cast<String, Object?>();
    var rates = (expression?['tieredRates'] as List?) ?? const [];
    var geoRegions =
        ((json['geoTaxonomy'] as Map?)?['regions'] as List?)?.cast<String>() ??
        const <String>[];
    var serviceRegions =
        (json['serviceRegions'] as List?)?.cast<String>() ?? const <String>[];
    return SkuPrice(
      skuId: json['skuId'] as String,
      serviceId: parts.length >= 2 ? parts[1] : '',
      description: json['description'] as String? ?? '',
      usageUnit: expression?['usageUnit'] as String? ?? '',
      currencyCode: rates.isEmpty
          ? null
          : ((rates.first as Map)['unitPrice'] as Map?)?['currencyCode']
                as String?,
      regions: geoRegions.isNotEmpty ? geoRegions : serviceRegions,
      serviceRegions: serviceRegions,
      tiers: [
        for (var rate in rates)
          SkuTier.fromJson((rate as Map).cast<String, Object?>()),
      ]..sort((a, b) => a.startAmount.compareTo(b.startAmount)),
    );
  }

  /// Json form read back by [SkuPrice.fromJson].
  Map<String, Object?> toJson() => {
    'skuId': skuId,
    'serviceId': serviceId,
    'description': description,
    'usageUnit': usageUnit,
    'currencyCode': ?currencyCode,
    'regions': regions,
    'serviceRegions': serviceRegions,
    'tiers': [for (var tier in tiers) tier.toJson()],
  };

  /// Price of [amount] units (in [usageUnit]) used after [alreadyUsed] units
  /// of the same aggregation period, each part at the price of its tier.
  ///
  /// [amount] and [alreadyUsed] are in [usageUnit] (`count`, `s`...); the
  /// result is in [currencyCode]. A part below the first tier is free.
  double priceOf(double amount, {double alreadyUsed = 0}) {
    var from = alreadyUsed;
    var to = alreadyUsed + amount;
    var price = 0.0;
    for (var i = 0; i < tiers.length; i++) {
      var tier = tiers[i];
      var tierEnd = i + 1 < tiers.length
          ? tiers[i + 1].startAmount
          : double.infinity;
      var start = from > tier.startAmount ? from : tier.startAmount;
      var end = to < tierEnd ? to : tierEnd;
      if (end > start) {
        price += (end - start) * tier.unitPrice;
      }
    }
    return price;
  }

  /// The first paid tier (unit price above 0), null when nothing is paid.
  SkuTier? get _firstPaidTier {
    for (var tier in tiers) {
      if (tier.unitPrice > 0) {
        return tier;
      }
    }
    return null;
  }

  /// Usage free per aggregation period (in [usageUnit]): the start of the
  /// first paid tier, 0 if none (no free part, or nothing paid).
  double get freeAmount => _firstPaidTier?.startAmount ?? 0;

  /// Price of one usage unit past the free part (in [currencyCode]): the
  /// price of the first paid tier, 0 if none. Multiplied by a usage from
  /// which the free part was already taken off.
  double get unitPrice => _firstPaidTier?.unitPrice ?? 0;

  /// True for a Firestore SKU of the database with the free quota (the
  /// `(with free tier)` ones).
  bool get _hasFreeTierMark => description.contains(_freeTierMark);

  @override
  String toString() => '$skuId $description ($usageUnit) $tiers';
}

/// A usage priced from the Catalog, each one with its service and the unit
/// its price is per ([SkuPrice.usageUnit]).
enum UsagePriceKey {
  /// Firestore documents read (`Cloud Firestore Read Ops <location>`), per
  /// read.
  firestoreReads(_firestoreServiceId, 'count', r'^Cloud Firestore Read Ops '),

  /// Firestore documents written, per write:
  /// `Cloud Firestore Entity Writes <location>`.
  firestoreWrites(
    _firestoreServiceId,
    'count',
    r'^Cloud Firestore Entity Writes ',
  ),

  /// Firestore documents deleted (not the TTL ones), per delete:
  /// `Cloud Firestore Entity Deletes <location>`.
  firestoreDeletes(
    _firestoreServiceId,
    'count',
    r'^Cloud Firestore Entity Deletes ',
  ),

  /// Firestore storage (`Cloud Firestore Storage <location>`), per GiB month.
  firestoreStorage(
    _firestoreServiceId,
    'GiBy.mo',
    r'^Cloud Firestore Storage ',
  ),

  /// Cloud Run requests (`Requests`, global), per request.
  runRequests(_cloudRunServiceId, 'count', r'^Requests$'),

  /// Cloud Run CPU of a request based service, per vCPU second:
  /// `Services CPU (Request-based billing)` or its `Tier 2` twin, by region.
  runCpuRequestBased(
    _cloudRunServiceId,
    's',
    r'^Services CPU( Tier \d+)?\s+\(Request-based billing\)$',
  ),

  /// Cloud Run memory of a request based service, per GiB second:
  /// `Services Memory (Request-based billing)` or its `Tier 2` twin, by
  /// region.
  runMemoryRequestBased(
    _cloudRunServiceId,
    'GiBy.s',
    r'^Services Memory( Tier \d+)?\s+\(Request-based billing\)$',
  ),

  /// Cloud Run CPU of an instance based service, per vCPU second:
  /// `Services CPU (Instance-based billing) in <region>`.
  runCpuInstanceBased(
    _cloudRunServiceId,
    's',
    r'^Services CPU( Tier \d+)?\s+\(Instance-based billing\)( |$)',
  ),

  /// Cloud Run memory of an instance based service, per GiB second:
  /// `Services Memory (Instance-based billing) in <region>`.
  runMemoryInstanceBased(
    _cloudRunServiceId,
    'GiBy.s',
    r'^Services Memory( Tier \d+)?\s+\(Instance-based billing\)( |$)',
  ),

  /// Cloud Scheduler jobs (`Jobs`, global), per job and day (31 a month).
  schedulerJobDays(_cloudSchedulerServiceId, 'count', r'^Jobs$'),

  /// Artifact Registry storage (`Artifact Registry Storage`, global), per GiB
  /// month.
  artifactRegistryStorage(
    _artifactRegistryServiceId,
    'GiBy.mo',
    r'^Artifact Registry Storage$',
  ),

  /// Cloud Storage Standard storage, per GiB month, by bucket location:
  /// `Standard Storage Zurich` (`europe-west6`), `Standard Storage US
  /// Regional` (`us-central1`, `us-east1`, `us-west1`), `Standard Storage
  /// Europe Multi-region` (`eu`), `Standard Storage Finland/Netherlands
  /// Dual-region` (`eur4`); never an `Autoclass` or `(Early Delete)` twin.
  cloudStorageStandardStorage(
    _cloudStorageServiceId,
    'GiBy.mo',
    r'^Standard Storage (?!.*\(Early Delete\))',
  ),

  /// Cloud Storage Nearline storage, per GiB month, by bucket location
  /// (`Nearline Storage Zurich`), as [cloudStorageStandardStorage].
  cloudStorageNearlineStorage(
    _cloudStorageServiceId,
    'GiBy.mo',
    r'^Nearline Storage (?!.*\(Early Delete\))',
  ),

  /// Cloud Storage Coldline storage, per GiB month, by bucket location
  /// (`Coldline Storage Zurich`), as [cloudStorageStandardStorage].
  cloudStorageColdlineStorage(
    _cloudStorageServiceId,
    'GiBy.mo',
    r'^Coldline Storage (?!.*\(Early Delete\))',
  ),

  /// Cloud Storage Archive storage, per GiB month, by bucket location
  /// (`Archive Storage Zurich`), as [cloudStorageStandardStorage].
  cloudStorageArchiveStorage(
    _cloudStorageServiceId,
    'GiBy.mo',
    r'^Archive Storage (?!.*\(Early Delete\))',
  ),

  /// Cloud Storage class A operations of a Standard bucket, per operation:
  /// `Regional Standard Class A Operations` for a single region bucket (5000
  /// free per account and month), `Multi-Region ...` for `eu`, `us` and
  /// `asia`, `Dual-Region ...` for a dual-region (global SKUs).
  cloudStorageStandardClassA(
    _cloudStorageServiceId,
    'count',
    r'^(Regional|Multi-Region|Dual-Region) Standard Class A Operations$',
  ),

  /// Cloud Storage class B operations of a Standard bucket, per operation:
  /// `Regional Standard Class B Operations` (50000 free per account and
  /// month) or its `Multi-Region` or `Dual-Region` twin, by location type.
  cloudStorageStandardClassB(
    _cloudStorageServiceId,
    'count',
    r'^(Regional|Multi-Region|Dual-Region) Standard Class B Operations$',
  ),

  /// Cloud Storage class A operations of a Nearline bucket, per operation:
  /// `Regional Nearline Class A Operations` or its `Multi-Region` or
  /// `Dual-Region` twin, by location type.
  cloudStorageNearlineClassA(
    _cloudStorageServiceId,
    'count',
    r'^(Regional|Multi-Region|Dual-Region) Nearline Class A Operations$',
  ),

  /// Cloud Storage class B operations of a Nearline bucket, per operation,
  /// as [cloudStorageNearlineClassA].
  cloudStorageNearlineClassB(
    _cloudStorageServiceId,
    'count',
    r'^(Regional|Multi-Region|Dual-Region) Nearline Class B Operations$',
  ),

  /// Cloud Storage class A operations of a Coldline bucket, per operation,
  /// as [cloudStorageNearlineClassA].
  cloudStorageColdlineClassA(
    _cloudStorageServiceId,
    'count',
    r'^(Regional|Multi-Region|Dual-Region) Coldline Class A Operations$',
  ),

  /// Cloud Storage class B operations of a Coldline bucket, per operation,
  /// as [cloudStorageNearlineClassA].
  cloudStorageColdlineClassB(
    _cloudStorageServiceId,
    'count',
    r'^(Regional|Multi-Region|Dual-Region) Coldline Class B Operations$',
  ),

  /// Cloud Storage class A operations of an Archive bucket, per operation,
  /// as [cloudStorageNearlineClassA].
  cloudStorageArchiveClassA(
    _cloudStorageServiceId,
    'count',
    r'^(Regional|Multi-Region|Dual-Region) Archive Class A Operations$',
  ),

  /// Cloud Storage class B operations of an Archive bucket, per operation,
  /// as [cloudStorageNearlineClassA].
  cloudStorageArchiveClassB(
    _cloudStorageServiceId,
    'count',
    r'^(Regional|Multi-Region|Dual-Region) Archive Class B Operations$',
  ),

  /// Cloud Storage data sent, per GiB: `Download Worldwide Destinations
  /// (excluding Asia & Australia)` (global, 100 GiB free per account and
  /// month), the destination being unknown.
  cloudStorageDownload(
    _cloudStorageServiceId,
    'GiBy',
    r'^Download Worldwide Destinations \(excluding Asia & Australia\)$',
  ),

  /// Cloud Storage data sent by the legacy `<project>.appspot.com` Firebase
  /// bucket, per GiB: `Network Data Transfer GAE/Firebase Storage` (global).
  cloudStorageFirebaseDownload(
    _cloudStorageServiceId,
    'GiBy',
    r'^Network Data Transfer GAE/Firebase Storage$',
  );

  /// Catalog service id of the SKU, the one [getCatalogSkus] reads.
  final String serviceId;

  /// Unit of the usage the price is per ([SkuPrice.usageUnit]); a SKU in
  /// another unit is never picked.
  final String usageUnit;

  final String _descriptionPattern;

  const UsagePriceKey(this.serviceId, this.usageUnit, this._descriptionPattern);

  /// True for the Firestore keys, priced by database location.
  bool get _isFirestore => serviceId == _firestoreServiceId;

  /// True for the Cloud Storage storage keys, priced by bucket location.
  bool get _isCloudStorageStorage =>
      serviceId == _cloudStorageServiceId && usageUnit == 'GiBy.mo';

  /// True for the Cloud Storage operation keys, priced by bucket location
  /// type.
  bool get _isCloudStorageOperations =>
      serviceId == _cloudStorageServiceId && usageUnit == 'count';

  /// [_descriptionPattern] compiled once.
  RegExp get _descriptionRegExp => _descriptionRegExps[index];

  /// True when [sku] is one this key can pick, in any region: its service,
  /// its unit and its description.
  bool _matches(SkuPrice sku) =>
      sku.serviceId == serviceId &&
      sku.usageUnit == usageUnit &&
      _descriptionRegExp.hasMatch(sku.description);
}

/// The description patterns of [UsagePriceKey.values], by index.
final _descriptionRegExps = [
  for (var key in UsagePriceKey.values) RegExp(key._descriptionPattern),
];

/// The location label of a Firestore SKU description (`Europe 3`,
/// `Belgium`): what follows the prefix of [key], without
/// `(with free tier)`.
String _firestoreLabel(String description, UsagePriceKey key) => description
    .replaceFirst(key._descriptionRegExp, '')
    .replaceAll(_freeTierMark, '')
    .trim();

/// The SKU of [skus] that prices [key] in [region], null when none does
/// ("no price found").
///
/// [region] is the location of what is priced: a Cloud Run service, a
/// Scheduler job or an Artifact Registry repository region (`europe-west1`),
/// the Firestore database location id (`eur3`, `nam5`, `europe-west1`), or
/// the Cloud Storage bucket location ([CloudStorageBucketUsage.location]:
/// `europe-west6`, `eu`, `eur4`).
///
/// A SKU is picked on its service, its unit and its description (see each
/// [UsagePriceKey]), then:
/// - Firestore: for a multi-region (`eur3` is "Europe 3", `nam5` "North
///   America 5", `nam7` "Nam7"), the label of its description and several
///   regions; for a regional location, the SKU of that single region
///   (`europe-west1` is "Belgium", not "Europe 3"); the `(with free tier)`
///   SKU preferred (same paid price as its twin).
/// - Cloud Storage storage: the SKU whose [SkuPrice.serviceRegions] holds the
///   bucket location (`eu`, `us`, `asia` are the SKU regions `europe`, `us`,
///   `asia`) and whose description is of its [cloudStorageLocationType]: a
///   `Multi-region` one for `eu`, a `Dual-region` one for `eur4`, neither
///   for a single region (`europe-west4` is "Netherlands", never its
///   "Netherlands Dual-region" twin of the same service region); never on
///   [SkuPrice.regions], whose taxonomy of a multi-region lists single
///   regions too.
/// - Cloud Storage operations: the `Regional`, `Multi-Region` or
///   `Dual-Region` SKU, by the [cloudStorageLocationType] of the bucket.
/// - The others (the Cloud Storage data sent included): a SKU of [region]
///   (the Cloud Run tier 1 or tier 2 one), else a `global` one.
SkuPrice? pickSkuPrice(
  List<SkuPrice> skus,
  UsagePriceKey key, {
  required String region,
}) {
  var candidates = skus.where(key._matches);
  if (key._isCloudStorageStorage || key._isCloudStorageOperations) {
    return _pickCloudStorageSku(candidates, key, region);
  }
  if (key._isFirestore) {
    var label = _firestoreMultiRegionLabels[region]?.toLowerCase();
    var located = candidates.where(
      (sku) => label != null
          ? sku.regions.length > 1 &&
                _firestoreLabel(sku.description, key).toLowerCase() == label
          : sku.regions.length == 1 && sku.regions.single == region,
    );
    return located.where((sku) => sku._hasFreeTierMark).firstOrNull ??
        located.firstOrNull;
  }
  return candidates.where((sku) => sku.regions.contains(region)).firstOrNull ??
      candidates
          .where((sku) => sku.regions.contains(_globalRegion))
          .firstOrNull;
}

/// The SKU of [candidates] (matching [key], a Cloud Storage storage or
/// operation key) for a bucket in [location], null when none or when the
/// location is empty (see [pickSkuPrice]).
SkuPrice? _pickCloudStorageSku(
  Iterable<SkuPrice> candidates,
  UsagePriceKey key,
  String location,
) {
  var type = cloudStorageLocationType(location);
  if (type == null) {
    return null;
  }
  if (key._isCloudStorageStorage) {
    var skuRegion = _cloudStorageMultiRegionSkuRegions[location] ?? location;
    return candidates
        .where(
          (sku) =>
              sku.serviceRegions.contains(skuRegion) &&
              _cloudStorageSkuLocationType(sku.description) == type,
        )
        .firstOrNull;
  }
  var prefix = switch (type) {
    CloudStorageLocationType.region => 'Regional ',
    CloudStorageLocationType.dualRegion => 'Dual-Region ',
    CloudStorageLocationType.multiRegion => 'Multi-Region ',
  };
  return candidates
      .where((sku) => sku.description.startsWith(prefix))
      .firstOrNull;
}

/// Billing information and Catalog prices (Cloud Billing API).
extension FirebaseManagerClientCloudBillingExt on FirebaseManagerClient {
  /// The billing of [projectId] (`projects.getBillingInfo`) and, when
  /// enabled, the currency of its billing account (`billingAccounts.get`).
  ///
  /// Null when the billing of the project is not readable (403: not a
  /// billing viewer); [GoogleBillingInfo.currencyCode] is null when the
  /// account is not readable (403). Other errors are thrown.
  Future<GoogleBillingInfo?> getBillingInfo(String projectId) async {
    Map<String, Object?> json;
    try {
      json = await sendJson(
        'GET',
        '$_cloudBillingUrl/projects/$projectId/billingInfo',
      );
    } on FirebaseRestException catch (e) {
      if (e.statusCode == 403) {
        return null;
      }
      rethrow;
    }
    var enabled = json['billingEnabled'] == true;
    var accountName = json['billingAccountName'] as String?;
    if (accountName != null && accountName.isEmpty) {
      accountName = null;
    }
    String? currencyCode;
    if (enabled && accountName != null) {
      try {
        // billingAccounts/<id>, the account id has no slash to encode.
        currencyCode =
            (await sendJson(
                  'GET',
                  '$_cloudBillingUrl/$accountName',
                ))['currencyCode']
                as String?;
      } on FirebaseRestException catch (e) {
        if (e.statusCode != 403) {
          rethrow;
        }
      }
    }
    return GoogleBillingInfo(
      enabled: enabled,
      billingAccountName: accountName,
      currencyCode: currencyCode,
    );
  }

  /// The SKUs of the Catalog service [serviceId] (a [UsagePriceKey.serviceId])
  /// priced in [currencyCode] (`EUR`), every page, keeping only the ones a
  /// [UsagePriceKey] can pick (any region): give them to [pickSkuPrice].
  ///
  /// Errors are thrown.
  Future<List<SkuPrice>> getCatalogSkus(
    String serviceId, {
    required String currencyCode,
  }) async {
    var keys = UsagePriceKey.values.where((key) => key.serviceId == serviceId);
    var items = await listAll(
      '$_cloudBillingUrl/services/${Uri.encodeComponent(serviceId)}/skus'
          '?currencyCode=${Uri.encodeQueryComponent(currencyCode)}',
      'skus',
      // The Catalog maximum, Firestore has about 2100 SKUs.
      pageSize: 5000,
    );
    return items
        .map(SkuPrice.fromJson)
        .where((sku) => keys.any((key) => key._matches(sku)))
        .toList();
  }
}
