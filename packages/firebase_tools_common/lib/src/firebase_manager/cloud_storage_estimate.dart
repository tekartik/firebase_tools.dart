part of 'usage_estimate.dart';

// The Cloud Storage free tiers of a billing account per month, taken off
// once per account by [estimateAccounts], as the Catalog SKUs that carry
// them (aggregated per account and month). Google's free tier page and
// Firebase's pricing page (read 2026-12-01: "No-cost quotas are only
// available for buckets in the following regions: us-central1, us-west1,
// us-east1") limit them all to the buckets of these three regions; the
// Catalog puts the operation and download tiers on global SKUs, which the
// estimate follows: only the storage one is limited to
// [cloudStorageFreeTierRegions].

/// Cloud Storage free tier of a billing account per month: GiB-months of
/// Standard storage in the single regions [cloudStorageFreeTierRegions] only
/// (the tier of the Catalog's `Standard Storage US Regional`).
const cloudStorageFreeMonthlyGibMonths = 5;

/// The regions whose Standard storage the [cloudStorageFreeMonthlyGibMonths]
/// free tier covers (a bucket location, [CloudStorageBucketUsage.location]).
const cloudStorageFreeTierRegions = {'us-east1', 'us-west1', 'us-central1'};

/// Cloud Storage free tier of a billing account per month: class A
/// operations of the single region Standard buckets, any region (the tier of
/// the Catalog's `Regional Standard Class A Operations`; the multi-region,
/// dual-region and other class operations have none).
///
/// Google's free tier page says US regions only (us-east1, us-west1,
/// us-central1); the estimate follows the Catalog tier, on a global SKU.
const cloudStorageFreeMonthlyClassAOperations = 5000;

/// Cloud Storage free tier of a billing account per month: class B
/// operations of the single region Standard buckets, any region (the tier of
/// the Catalog's `Regional Standard Class B Operations`).
///
/// Google's free tier page says US regions only (us-east1, us-west1,
/// us-central1); the estimate follows the Catalog tier, on a global SKU.
const cloudStorageFreeMonthlyClassBOperations = 50000;

/// Cloud Storage free tier of a billing account per month: GiB of
/// `Download Worldwide Destinations (excluding Asia & Australia)`, the price
/// of every bucket's data sent (the destination is unknown: assumed Europe
/// and the Americas), but the legacy `<project>.appspot.com` bucket's, the
/// Google managed buckets' and the buckets' mounted by a Cloud Run service
/// in their region (not priced).
///
/// Google's free tier page says US regions only (us-east1, us-west1,
/// us-central1); the estimate follows the Catalog tier, on a global SKU.
const cloudStorageFreeMonthlyDownloadGib = 100;

/// The no-cost storage level of the legacy default Firebase Storage bucket
/// `<project>.appspot.com`, in GiB stored, taken off that bucket's Standard
/// storage (the GiB-months of this level over the hours of the month so
/// far), not an account free tier.
///
/// Firebase's pricing page (`firebase.google.com/pricing`, read 2026-12-01),
/// Blaze plan: "For the default `*.appspot.com` bucket, fees are processed
/// as" App Engine usage fees, no-cost up to 5 GB stored, 1 GB downloaded a
/// day, 20K upload operations a day and 50K download operations a day, then
/// $0.026/GB, $0.12/GB, $0.05/10K and $0.004/10K ("No-cost limits are
/// enforced daily and refreshed at midnight"); its storage changes FAQ:
/// "Any `*.appspot.com` default bucket will maintain its current no-cost
/// level of usage even on the Blaze pricing plan". The `*.firebasestorage.app`
/// default bucket and the other buckets are priced as Cloud Storage. The GB
/// are taken as GiB (the Catalog's `Network Data Transfer GAE/Firebase
/// Storage` is free up to 1 GiB a day). The operations are priced at the
/// Cloud Storage prices, past their daily no-cost levels
/// ([firebaseAppspotBucketFreeDailyUploads],
/// [firebaseAppspotBucketFreeDailyDownloads]).
const firebaseAppspotBucketFreeGib = 5;

/// The no-cost download level of the legacy default Firebase Storage bucket
/// `<project>.appspot.com`, in GiB a day (see [firebaseAppspotBucketFreeGib]):
/// the days of the month so far (today included) times this level are taken
/// off its data sent, priced at `Network Data Transfer GAE/Firebase
/// Storage`. The data sent is a month total: a day above the level next to
/// quiet days is not seen, the free part may be overstated.
const firebaseAppspotBucketFreeDailyDownloadGib = 1;

/// The no-cost upload operations of the legacy default Firebase Storage
/// bucket `<project>.appspot.com` a day (Firebase's "20K/day", see
/// [firebaseAppspotBucketFreeGib]): the Pacific days of the month so far
/// (today included) times this level are taken off its class A operations,
/// never below 0. An approximation: uploads are taken as the class A
/// operations (writes, but lists and the other class A ones too), and the
/// count is a month total, a day above the level next to quiet days is not
/// seen.
const firebaseAppspotBucketFreeDailyUploads = 20000;

/// The no-cost download operations of the legacy default Firebase Storage
/// bucket `<project>.appspot.com` a day (Firebase's "50K/day", see
/// [firebaseAppspotBucketFreeGib]): the Pacific days of the month so far
/// (today included) times this level are taken off its class B operations,
/// never below 0. An approximation: downloads are taken as the class B
/// operations (reads, but the metadata gets too), and the count is a month
/// total, as [firebaseAppspotBucketFreeDailyUploads].
const firebaseAppspotBucketFreeDailyDownloads = 50000;

/// The price keys of a storage class: its storage and its operations.
typedef _StorageClassKeys = ({
  UsagePriceKey storage,
  UsagePriceKey classA,
  UsagePriceKey classB,
});

/// The price keys of the storage classes priced, by
/// [CloudStorageBucketUsage.gibMonths] key; a legacy class
/// (`DURABLE_REDUCED_AVAILABILITY`) has none: no price found.
const _storageClassKeys = <String, _StorageClassKeys>{
  'STANDARD': (
    storage: UsagePriceKey.cloudStorageStandardStorage,
    classA: UsagePriceKey.cloudStorageStandardClassA,
    classB: UsagePriceKey.cloudStorageStandardClassB,
  ),
  'NEARLINE': (
    storage: UsagePriceKey.cloudStorageNearlineStorage,
    classA: UsagePriceKey.cloudStorageNearlineClassA,
    classB: UsagePriceKey.cloudStorageNearlineClassB,
  ),
  'COLDLINE': (
    storage: UsagePriceKey.cloudStorageColdlineStorage,
    classA: UsagePriceKey.cloudStorageColdlineClassA,
    classB: UsagePriceKey.cloudStorageColdlineClassB,
  ),
  'ARCHIVE': (
    storage: UsagePriceKey.cloudStorageArchiveStorage,
    classA: UsagePriceKey.cloudStorageArchiveClassA,
    classB: UsagePriceKey.cloudStorageArchiveClassB,
  ),
};

/// True for a single region bucket location (`europe-west6`).
bool _isCloudStorageRegion(String location) =>
    cloudStorageLocationType(location) == CloudStorageLocationType.region;

/// The storage class with the most GiB months of [bucket], whose operation
/// prices its operations are priced at; `STANDARD` when it has none.
String _mainStorageClass(CloudStorageBucketUsage bucket) {
  var main = 'STANDARD';
  var most = 0.0;
  for (var MapEntry(key: storageClass, value: gibMonths)
      in bucket.gibMonths.entries) {
    if (gibMonths > most) {
      main = storageClass;
      most = gibMonths;
    }
  }
  return main;
}

/// `1.50 GiB-months`.
String _gibMonthsText(double gibMonths) =>
    '${gibMonths.toStringAsFixed(2)} GiB-months';

/// True when the data sent by [bucket] of [projectId] stays inside Google,
/// not priced: a Google managed bucket ([isGoogleManagedBucket]), or a bucket
/// mounted by one of [services] (the Cloud Run services of the project)
/// whose region is the bucket's location (a multi-region or dual-region
/// bucket never is).
bool _isSentWithinGoogle(
  String projectId,
  CloudStorageBucketUsage bucket,
  List<CloudRunServiceUsage> services,
) =>
    isGoogleManagedBucket(bucket.name, projectId) ||
    services.any(
      (service) =>
          service.location == bucket.location &&
          service.mountedBuckets.contains(bucket.name),
    );

_Product _cloudStorageProduct(
  String projectId,
  List<CloudStorageBucketUsage> buckets,
  List<CloudRunServiceUsage> services,
  List<SkuPrice> prices,
  _Month month,
) {
  var gibMonths = 0.0;
  var classA = 0;
  var classB = 0;
  var sentBytes = 0;
  // The part of [sentBytes] not priced.
  var withinGoogleBytes = 0;
  var items = <_Item>[];
  for (var bucket in buckets) {
    gibMonths += bucket.gibMonths.values.fold(0.0, (sum, value) => sum + value);
    classA += bucket.classAOperations;
    classB += bucket.classBOperations;
    sentBytes += bucket.sentBytes;
    var withinGoogle = _isSentWithinGoogle(projectId, bucket, services);
    if (withinGoogle) {
      withinGoogleBytes += bucket.sentBytes;
    }
    items.add(
      _cloudStorageBucketItem(
        projectId,
        bucket,
        prices,
        month,
        sentWithinGoogle: withinGoogle,
      ),
    );
  }
  // `sent 3.00 GiB (1.00 GiB within Google)`, `sent 3.00 GiB` when none.
  var withinGoogleText = withinGoogleBytes == 0
      ? ''
      : ' (${_gibText(withinGoogleBytes / _bytesPerGib)} within Google)';
  return _Product(
    usageProductCloudStorage,
    _texts([
      _plural(buckets.length, 'bucket', 'buckets'),
      _gibMonthsText(gibMonths),
      'class A ${_count(classA)}',
      'class B ${_count(classB)}',
      'sent ${_gibText(sentBytes / _bytesPerGib)}$withinGoogleText',
    ]),
    items,
  );
}

/// A bucket of [projectId]: its storage per class in its location, its
/// operations at the prices of its main class, its data sent (not priced
/// when [sentWithinGoogle]).
_Item _cloudStorageBucketItem(
  String projectId,
  CloudStorageBucketUsage bucket,
  List<SkuPrice> prices,
  _Month month, {
  required bool sentWithinGoogle,
}) {
  var name = bucket.name;
  var location = bucket.location;
  // No location reported: no price.
  var region = location.isEmpty ? null : location;
  var appspot = name == '$projectId.appspot.com';
  // `Firebase Storage (<bucket>)` for the default Firebase Storage bucket.
  var title = isFirebaseStorageBucket(name, projectId)
      ? 'Firebase Storage ($name)'
      : name;
  var texts = <String>[
    '$title ${location.isEmpty ? '(location unknown)' : location}',
    if (bucket.sizeBytes case var sizeBytes?)
      _gibText(sizeBytes / _bytesPerGib),
  ];
  var parts = <_Part>[];

  // The storage of each class; the appspot.com bucket's no-cost level, the
  // GiB-months of 5 GiB over the hours so far, off its Standard storage.
  var freeGibMonths = appspot
      ? firebaseAppspotBucketFreeGib *
            _bytesPerGib *
            month.hours *
            3600 /
            cloudStorageByteSecondsPerGibMonth
      : 0.0;
  for (var MapEntry(key: storageClass, value: gibMonths)
      in bucket.gibMonths.entries) {
    var free = storageClass == 'STANDARD' ? min(gibMonths, freeGibMonths) : 0.0;
    texts.add(
      '${storageClass.toLowerCase()} ${_gibMonthsText(gibMonths)}'
      '${free > 0 ? ' (${free.toStringAsFixed(2)} free)' : ''}',
    );
    var keys = _storageClassKeys[storageClass];
    parts.add(
      keys == null
          ? _unpriced(gibMonths)
          : _price(prices, keys.storage, gibMonths - free, region: region),
    );
  }

  // The operations, at the prices of the main class; the appspot.com
  // bucket's daily no-cost uploads (class A) and downloads (class B) times
  // the Pacific days so far taken off.
  var classA = bucket.classAOperations;
  var classB = bucket.classBOperations;
  var freeClassA = appspot
      ? min(classA, firebaseAppspotBucketFreeDailyUploads * month.daysSoFar)
      : 0;
  var freeClassB = appspot
      ? min(classB, firebaseAppspotBucketFreeDailyDownloads * month.daysSoFar)
      : 0;
  String operations(String name, int count, int free) =>
      '$name ${_count(count)}${free > 0 ? ' (${_count(free)} free)' : ''}';
  texts
    ..add(operations('class A', classA, freeClassA))
    ..add(operations('class B', classB, freeClassB));
  if (bucket.unknownMethods.isNotEmpty) {
    texts.add(
      'unknown methods counted as class A: '
      '${bucket.unknownMethods.join(', ')}',
    );
  }
  var mainKeys = _storageClassKeys[_mainStorageClass(bucket)];
  var billedClassA = classA - freeClassA;
  var billedClassB = classB - freeClassB;
  parts
    ..add(
      mainKeys == null
          ? _unpriced(billedClassA)
          : _price(prices, mainKeys.classA, billedClassA, region: region),
    )
    ..add(
      mainKeys == null
          ? _unpriced(billedClassB)
          : _price(prices, mainKeys.classB, billedClassB, region: region),
    );

  // The data sent: global prices, whatever the location; none for a managed
  // bucket or one mounted in its region (read inside Google).
  var sentGib = bucket.sentBytes / _bytesPerGib;
  if (sentWithinGoogle) {
    texts.add('${_gibText(sentGib)} sent within Google, not priced');
  } else if (appspot) {
    var free = min(
      sentGib,
      (firebaseAppspotBucketFreeDailyDownloadGib * month.daysSoFar).toDouble(),
    );
    texts.add(
      'sent ${_gibText(sentGib)}'
      '${free > 0 ? ' (${_gibText(free)} free)' : ''}',
    );
    parts.add(
      _price(
        prices,
        UsagePriceKey.cloudStorageFirebaseDownload,
        sentGib - free,
        region: location,
      ),
    );
  } else {
    texts.add('sent ${_gibText(sentGib)}');
    parts.add(
      _price(
        prices,
        UsagePriceKey.cloudStorageDownload,
        sentGib,
        region: location,
      ),
    );
  }
  return _Item('$location/$name', _texts(texts), parts);
}
