import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';
import 'package:test/test.dart';

const _firestoreServiceId = 'EE2C-7FAC-5E08';
const _cloudRunServiceId = '152E-C115-5142';
const _schedulerServiceId = '1F14-4801-0E16';
const _artifactRegistryServiceId = '149C-F9EC-3994';
const _cloudStorageServiceId = '95FF-2EF5-5EA1';

const _billingAccountName = 'billingAccounts/000000-000000-000000';

/// The recorded Catalog SKUs (EUR, 2026-11-29, Cloud Storage 2026-11-30),
/// raw, per service id: the picked ones and a few near misses the rules must
/// reject.
Map<String, List<Map<String, Object?>>> _readRecordedSkus() {
  return {
    for (var path in [
      'test/data/cloud_billing_catalog_skus.json',
      'test/data/cloud_storage_catalog_skus.json',
    ])
      ...(jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>)
          .map(
            (serviceId, skus) => MapEntry(
              serviceId,
              (skus as List)
                  .map((sku) => (sku as Map).cast<String, Object?>())
                  .toList(),
            ),
          ),
  };
}

/// A `projects.getBillingInfo` answer (recorded shape, anonymised).
Map<String, Object?> _billingInfo({
  bool enabled = true,
  String accountName = _billingAccountName,
}) => {
  'name': 'projects/my-project/billingInfo',
  'projectId': 'my-project',
  'billingAccountName': accountName,
  'billingEnabled': enabled,
};

/// A `billingAccounts.get` answer (recorded shape, anonymised).
Map<String, Object?> _billingAccount({String currencyCode = 'EUR'}) => {
  'name': _billingAccountName,
  'open': true,
  'displayName': 'My Billing Account',
  'masterBillingAccount': '',
  'parent': 'organizations/123',
  'currencyCode': currencyCode,
};

http.Response _denied() => http.Response(
  jsonEncode({
    'error': {
      'code': 403,
      'message': 'The caller does not have permission',
      'status': 'PERMISSION_DENIED',
    },
  }),
  403,
);

void main() {
  late List<Uri> urls;

  FirebaseManagerClient client(
    Future<http.Response> Function(http.Request request) answer,
  ) {
    urls = [];
    return FirebaseManagerClient(
      tokenProvider: GoogleAccessTokenProvider.function(() async => 'token'),
      client: MockClient((request) async {
        urls.add(request.url);
        return answer(request);
      }),
    );
  }

  group('billing info', () {
    /// Answers [billingInfo] for the project and [account] for the billing
    /// account (null: not answered).
    FirebaseManagerClient billingClient({
      http.Response? billingInfo,
      http.Response? account,
    }) => client((request) async {
      var path = request.url.path;
      if (path == '/v1/projects/my-project/billingInfo') {
        return billingInfo ?? http.Response(jsonEncode(_billingInfo()), 200);
      }
      if (path == '/v1/$_billingAccountName') {
        return account ?? http.Response(jsonEncode(_billingAccount()), 200);
      }
      return http.Response('{"error":{"message":"unexpected $path"}}', 404);
    });

    test('billing enabled, account readable', () async {
      var c = billingClient();
      var info = (await c.getBillingInfo('my-project'))!;
      expect(info.enabled, isTrue);
      expect(info.billingAccountName, _billingAccountName);
      expect(info.currencyCode, 'EUR');
      expect(urls.map((url) => url.toString()), [
        'https://cloudbilling.googleapis.com/v1/projects/my-project/billingInfo',
        'https://cloudbilling.googleapis.com/v1/$_billingAccountName',
      ]);
    });

    test('another currency', () async {
      var c = billingClient(
        account: http.Response(
          jsonEncode(_billingAccount(currencyCode: 'USD')),
          200,
        ),
      );
      expect((await c.getBillingInfo('my-project'))!.currencyCode, 'USD');
    });

    test('account not readable: currency null', () async {
      var c = billingClient(account: _denied());
      var info = (await c.getBillingInfo('my-project'))!;
      expect(info.enabled, isTrue);
      expect(info.billingAccountName, _billingAccountName);
      expect(info.currencyCode, isNull);
    });

    test('billing disabled: the account is not read', () async {
      var c = billingClient(
        billingInfo: http.Response(
          jsonEncode(_billingInfo(enabled: false, accountName: '')),
          200,
        ),
      );
      var info = (await c.getBillingInfo('my-project'))!;
      expect(info.enabled, isFalse);
      expect(info.billingAccountName, isNull);
      expect(info.currencyCode, isNull);
      expect(urls, hasLength(1));
    });

    test('billing info not readable: null', () async {
      var c = billingClient(billingInfo: _denied());
      expect(await c.getBillingInfo('my-project'), isNull);
      expect(urls, hasLength(1));
    });

    test('other errors are thrown', () async {
      var c = billingClient(
        billingInfo: http.Response('{"error":{"message":"boom"}}', 500),
      );
      await expectLater(
        c.getBillingInfo('my-project'),
        throwsA(
          isA<FirebaseRestException>().having(
            (e) => e.statusCode,
            'statusCode',
            500,
          ),
        ),
      );
      c = billingClient(
        account: http.Response('{"error":{"message":"boom"}}', 500),
      );
      await expectLater(
        c.getBillingInfo('my-project'),
        throwsA(isA<FirebaseRestException>()),
      );
    });

    test('json round trip', () {
      for (var info in [
        GoogleBillingInfo(
          enabled: true,
          billingAccountName: _billingAccountName,
          currencyCode: 'EUR',
        ),
        GoogleBillingInfo(
          enabled: true,
          billingAccountName: _billingAccountName,
        ),
        GoogleBillingInfo(enabled: false),
      ]) {
        var json =
            jsonDecode(jsonEncode(info.toJson())) as Map<String, Object?>;
        var back = GoogleBillingInfo.fromJson(json);
        expect(back.enabled, info.enabled);
        expect(back.billingAccountName, info.billingAccountName);
        expect(back.currencyCode, info.currencyCode);
        expect(back.toJson(), info.toJson());
      }
    });
  });

  group('sku prices', () {
    late Map<String, List<Map<String, Object?>>> recorded;
    late Map<String, SkuPrice> byId;

    setUpAll(() {
      recorded = _readRecordedSkus();
      byId = {
        for (var skus in recorded.values)
          for (var json in skus)
            json['skuId'] as String: SkuPrice.fromJson(json),
      };
    });

    test('a Catalog sku', () {
      var requests = byId['2DA5-55D3-E679']!;
      expect(requests.skuId, '2DA5-55D3-E679');
      expect(requests.serviceId, _cloudRunServiceId);
      expect(requests.description, 'Requests');
      expect(requests.usageUnit, 'count');
      expect(requests.currencyCode, 'EUR');
      expect(requests.regions, ['global']);
      expect(requests.tiers.map((tier) => tier.startAmount), [0, 2000000]);
      expect(requests.tiers.map((tier) => tier.unitPrice), [0, 3.59e-7]);
      expect(requests.freeAmount, 2000000);
      expect(requests.unitPrice, 3.59e-7);
    });

    test('regions: the service regions, or the geo taxonomy ones', () {
      // Request based, served in the tier 1 regions.
      expect(byId['4856-B847-F1EB']!.regions, contains('europe-west1'));
      expect(byId['4856-B847-F1EB']!.regions, isNot(contains('europe-west2')));
      // Firestore, served from `global`, its location in the taxonomy.
      expect(byId['1EE6-6347-FE28']!.regions, [
        'europe-west1',
        'europe-west4',
        'europe-north1',
      ]);
      expect(byId['57FA-46FB-A1E3']!.regions, ['europe-west1']);
    });

    test('service regions, kept apart from the geo taxonomy ones', () {
      // Standard Storage Europe Multi-region: sold in `europe`, its taxonomy
      // lists the European regions.
      var europe = byId['EC40-8747-D6FF']!;
      expect(europe.serviceId, _cloudStorageServiceId);
      expect(europe.serviceRegions, ['europe']);
      expect(europe.regions, contains('europe-west1'));
      expect(europe.regions, isNot(contains('europe')));
      // A dual-region, `eur4`.
      expect(byId['E67D-A4FA-4CF3']!.serviceRegions, ['eur4']);
      // A global SKU.
      expect(byId['2DA5-55D3-E679']!.serviceRegions, ['global']);
      // Standard Storage US Regional, 5 GiB-months free (the account tier).
      var usRegional = byId['E5F0-6A5D-7BAD']!;
      expect(usRegional.serviceRegions, [
        'us-west1',
        'us-central1',
        'us-east1',
      ]);
      expect(usRegional.usageUnit, 'GiBy.mo');
      expect(usRegional.freeAmount, 5);
      expect(usRegional.unitPrice, closeTo(0.017961999, 1e-12));
      // Regional Standard Class A Operations, 5000 free (the account tier).
      var classA = byId['4DBF-185F-A415']!;
      expect(classA.freeAmount, 5000);
      expect(classA.unitPrice, closeTo(0.00000449, 1e-15));
    });

    test('a price cached without service regions', () {
      var json = byId['EC40-8747-D6FF']!.toJson()..remove('serviceRegions');
      var cached = SkuPrice.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, Object?>,
      );
      expect(cached.serviceRegions, isEmpty);
      expect(cached.regions, byId['EC40-8747-D6FF']!.regions);
    });

    test('priceOf across tiers, freeAmount, unitPrice', () {
      var requests = byId['2DA5-55D3-E679']!;
      expect(requests.priceOf(1500000), 0);
      expect(requests.priceOf(2000000), 0);
      expect(requests.priceOf(2500000), closeTo(500000 * 3.59e-7, 1e-12));
      expect(
        requests.priceOf(1000000, alreadyUsed: 1500000),
        closeTo(500000 * 3.59e-7, 1e-12),
      );
      expect(
        requests.priceOf(1000000, alreadyUsed: 3000000),
        closeTo(1000000 * 3.59e-7, 1e-12),
      );
      expect(requests.priceOf(0), 0);

      var storage = byId['8502-299A-ABAF']!;
      expect(storage.freeAmount, 0.5);
      expect(storage.unitPrice, closeTo(0.089809999, 1e-12));
      expect(storage.priceOf(0.4), 0);
      expect(storage.priceOf(2.5), closeTo(2 * 0.089809999, 1e-12));

      // A single paid tier from 0.
      var cpu = byId['4856-B847-F1EB']!;
      expect(cpu.freeAmount, 0);
      expect(cpu.unitPrice, closeTo(0.000021554, 1e-15));
      expect(cpu.priceOf(1000), closeTo(0.021554, 1e-12));

      // Nothing paid.
      var free = SkuPrice(
        skuId: '0000-0000-0000',
        serviceId: _firestoreServiceId,
        description: 'Free',
        usageUnit: 'count',
        tiers: [SkuTier(startAmount: 0, unitPrice: 0)],
      );
      expect(free.freeAmount, 0);
      expect(free.unitPrice, 0);
      expect(free.priceOf(1000), 0);

      // Several paid tiers: the first one.
      var volume = SkuPrice(
        skuId: '0000-0000-0001',
        serviceId: _artifactRegistryServiceId,
        description: 'Volume',
        usageUnit: 'GiBy',
        tiers: [
          SkuTier(startAmount: 0, unitPrice: 0),
          SkuTier(startAmount: 10, unitPrice: 0.2),
          SkuTier(startAmount: 100, unitPrice: 0.1),
        ],
      );
      expect(volume.freeAmount, 10);
      expect(volume.unitPrice, 0.2);
      expect(volume.priceOf(200), closeTo(90 * 0.2 + 100 * 0.1, 1e-12));
      expect(
        volume.priceOf(50, alreadyUsed: 80),
        closeTo(20 * 0.2 + 30 * 0.1, 1e-12),
      );
    });

    test('json round trip', () {
      for (var sku in byId.values) {
        var json = jsonDecode(jsonEncode(sku.toJson())) as Map<String, Object?>;
        var back = SkuPrice.fromJson(json);
        expect(back.skuId, sku.skuId);
        expect(back.serviceId, sku.serviceId);
        expect(back.description, sku.description);
        expect(back.usageUnit, sku.usageUnit);
        expect(back.currencyCode, sku.currencyCode);
        expect(back.regions, sku.regions);
        expect(back.serviceRegions, sku.serviceRegions);
        expect(back.tiers.map((tier) => tier.toJson()), [
          for (var tier in sku.tiers) tier.toJson(),
        ]);
        expect(back.toJson(), sku.toJson());
      }
      var tier = SkuTier(startAmount: 0.5, unitPrice: 0.089809999);
      var tierBack = SkuTier.fromJson(
        jsonDecode(jsonEncode(tier.toJson())) as Map<String, Object?>,
      );
      expect(tierBack.startAmount, 0.5);
      expect(tierBack.unitPrice, 0.089809999);
    });
  });

  group('pickSkuPrice', () {
    late List<SkuPrice> skus;

    setUpAll(() {
      skus = [
        for (var list in _readRecordedSkus().values)
          for (var json in list) SkuPrice.fromJson(json),
      ];
    });

    String? pick(UsagePriceKey key, String region, [List<SkuPrice>? from]) =>
        pickSkuPrice(from ?? skus, key, region: region)?.skuId;

    test('europe-west1, every key', () {
      expect(
        {for (var key in UsagePriceKey.values) key: pick(key, 'europe-west1')},
        {
          // Belgium, not Europe 3.
          UsagePriceKey.firestoreReads: '57FA-46FB-A1E3',
          UsagePriceKey.firestoreWrites: '292D-9E5C-9971',
          UsagePriceKey.firestoreDeletes: '9BCC-F447-5CA1',
          UsagePriceKey.firestoreStorage: '9F6D-50E3-2F9F',
          UsagePriceKey.runRequests: '2DA5-55D3-E679',
          UsagePriceKey.runCpuRequestBased: '4856-B847-F1EB',
          UsagePriceKey.runMemoryRequestBased: '02A2-9231-36A6',
          UsagePriceKey.runCpuInstanceBased: '4C19-DF1E-81AB',
          UsagePriceKey.runMemoryInstanceBased: 'A1D5-F449-FAFC',
          UsagePriceKey.schedulerJobDays: 'A5D6-43A2-28A7',
          UsagePriceKey.artifactRegistryStorage: '8502-299A-ABAF',
          // Belgium, not Belgium Dual-region nor Europe Multi-region.
          UsagePriceKey.cloudStorageStandardStorage: 'A703-5CB6-E0BF',
          UsagePriceKey.cloudStorageNearlineStorage: 'D78D-ECDE-752A',
          // Not recorded.
          UsagePriceKey.cloudStorageColdlineStorage: null,
          UsagePriceKey.cloudStorageArchiveStorage: null,
          // The regional operations.
          UsagePriceKey.cloudStorageStandardClassA: '4DBF-185F-A415',
          UsagePriceKey.cloudStorageStandardClassB: '7870-010B-2763',
          UsagePriceKey.cloudStorageNearlineClassA: '9559-D2EC-1D33',
          UsagePriceKey.cloudStorageNearlineClassB: '36B5-7D3A-C3EE',
          UsagePriceKey.cloudStorageColdlineClassA: '8C3E-BC32-E512',
          UsagePriceKey.cloudStorageColdlineClassB: 'B2C2-1D02-E27F',
          UsagePriceKey.cloudStorageArchiveClassA: 'F3A8-B939-4A19',
          UsagePriceKey.cloudStorageArchiveClassB: '1DBA-E3C9-B2A8',
          UsagePriceKey.cloudStorageDownload: '22EB-AAE8-FBCD',
          UsagePriceKey.cloudStorageFirebaseDownload: '07A4-C7D5-D204',
        },
      );
    });

    test('cloud storage: a regional bucket at its city', () {
      // Zurich, never the Autoclass nor the Early Delete twins.
      expect(
        pick(UsagePriceKey.cloudStorageStandardStorage, 'europe-west6'),
        '91B5-8ABC-06EC',
      );
      expect(
        pick(UsagePriceKey.cloudStorageNearlineStorage, 'europe-west6'),
        '361C-27C1-D7CE',
      );
      expect(
        pick(UsagePriceKey.cloudStorageColdlineStorage, 'europe-west6'),
        'B7BF-2911-04C8',
      );
      expect(
        pick(UsagePriceKey.cloudStorageArchiveStorage, 'europe-west6'),
        'ED7A-CB32-823B',
      );
      // Netherlands: neither its Dual-region twin (same region), nor Europe
      // Multi-region nor Finland/Netherlands (their taxonomy lists it).
      expect(
        pick(UsagePriceKey.cloudStorageStandardStorage, 'europe-west4'),
        '89D8-0CF9-9F2E',
      );
      // US Regional (us-west1, us-central1, us-east1), not Iowa Dual-region.
      for (var region in ['us-central1', 'us-east1', 'us-west1']) {
        expect(
          pick(UsagePriceKey.cloudStorageStandardStorage, region),
          'E5F0-6A5D-7BAD',
          reason: region,
        );
      }
      // Asia Regional is the asia-east1 one, Tokyo has its own (Asia
      // Regional's taxonomy lists both).
      expect(
        pick(UsagePriceKey.cloudStorageStandardStorage, 'asia-east1'),
        'BAE2-255B-64A7',
      );
      expect(
        pick(UsagePriceKey.cloudStorageStandardStorage, 'asia-northeast1'),
        '1845-1496-2891',
      );
    });

    test('cloud storage: a multi-region or a dual-region bucket', () {
      // `eu` is the SKU region `europe`.
      expect(
        pick(UsagePriceKey.cloudStorageStandardStorage, 'eu'),
        'EC40-8747-D6FF',
      );
      expect(
        pick(UsagePriceKey.cloudStorageNearlineStorage, 'eu'),
        '4CF0-069A-15D9',
      );
      // Not the Autoclass twin.
      expect(
        pick(UsagePriceKey.cloudStorageStandardStorage, 'us'),
        '0D5D-6E23-4250',
      );
      expect(
        pick(UsagePriceKey.cloudStorageStandardStorage, 'eur4'),
        'E67D-A4FA-4CF3',
      );
      expect(pick(UsagePriceKey.cloudStorageColdlineStorage, 'eu'), isNull);
    });

    test('cloud storage: the operations by location type', () {
      for (var (region, classA, classB) in [
        ('europe-west6', '4DBF-185F-A415', '7870-010B-2763'),
        ('us-central1', '4DBF-185F-A415', '7870-010B-2763'),
        ('eu', '9ADA-9AED-1B24', '8AE7-5BBD-8F38'),
        ('us', '9ADA-9AED-1B24', '8AE7-5BBD-8F38'),
        ('eur4', '52BA-29B5-BE3B', '25CC-1111-816F'),
      ]) {
        expect(
          pick(UsagePriceKey.cloudStorageStandardClassA, region),
          classA,
          reason: region,
        );
        expect(
          pick(UsagePriceKey.cloudStorageStandardClassB, region),
          classB,
          reason: region,
        );
      }
      expect(
        pick(UsagePriceKey.cloudStorageNearlineClassA, 'eu'),
        'C31D-D5AC-885F',
      );
      expect(
        pick(UsagePriceKey.cloudStorageNearlineClassB, 'eu'),
        '5693-D6A3-C16C',
      );
      // Not recorded.
      expect(pick(UsagePriceKey.cloudStorageNearlineClassA, 'eur4'), isNull);
    });

    test('cloud storage: the data sent, any location', () {
      for (var region in ['europe-west6', 'eu', 'us-central1', 'eur4']) {
        expect(
          pick(UsagePriceKey.cloudStorageDownload, region),
          '22EB-AAE8-FBCD',
          reason: region,
        );
        expect(
          pick(UsagePriceKey.cloudStorageFirebaseDownload, region),
          '07A4-C7D5-D204',
          reason: region,
        );
      }
    });

    test('cloud storage: no sku, no location', () {
      // Dammam, not recorded.
      expect(
        pick(UsagePriceKey.cloudStorageStandardStorage, 'me-central2'),
        isNull,
      );
      // A Catalog region is not a bucket location.
      expect(pick(UsagePriceKey.cloudStorageStandardStorage, 'europe'), isNull);
      for (var key in [
        UsagePriceKey.cloudStorageStandardStorage,
        UsagePriceKey.cloudStorageStandardClassA,
      ]) {
        expect(pick(key, ''), isNull, reason: '$key');
      }
    });

    test('cloud storage: a price cached without service regions', () {
      List<SkuPrice> cached(List<String> skuIds) => [
        for (var skuId in skuIds)
          SkuPrice.fromJson(
            skus.firstWhere((sku) => sku.skuId == skuId).toJson()
              ..remove('serviceRegions'),
          ),
      ];
      var storage = cached([
        '91B5-8ABC-06EC',
        'EC40-8747-D6FF',
        'E67D-A4FA-4CF3',
      ]);
      for (var region in ['europe-west6', 'europe-west1', 'eu', 'eur4']) {
        expect(
          pick(UsagePriceKey.cloudStorageStandardStorage, region, storage),
          isNull,
          reason: region,
        );
      }
      // The global ones are still found.
      expect(
        pick(
          UsagePriceKey.cloudStorageDownload,
          'europe-west6',
          cached(['22EB-AAE8-FBCD']),
        ),
        '22EB-AAE8-FBCD',
      );
    });

    test('firestore eur3', () {
      expect(pick(UsagePriceKey.firestoreReads, 'eur3'), '1EE6-6347-FE28');
      expect(pick(UsagePriceKey.firestoreWrites, 'eur3'), '0001-48D2-BE14');
      expect(pick(UsagePriceKey.firestoreDeletes, 'eur3'), '8291-255C-50FF');
      expect(pick(UsagePriceKey.firestoreStorage, 'eur3'), '0DBC-A2CA-1BB8');
    });

    test('firestore europe-west1 prices', () {
      SkuPrice price(UsagePriceKey key) =>
          pickSkuPrice(skus, key, region: 'europe-west1')!;
      expect(price(UsagePriceKey.firestoreReads).unitPrice, 2.96e-7);
      expect(price(UsagePriceKey.firestoreReads).freeAmount, 50000);
      expect(price(UsagePriceKey.firestoreWrites).unitPrice, 8.89e-7);
      expect(price(UsagePriceKey.firestoreDeletes).unitPrice, 9.8e-8);
      expect(
        price(UsagePriceKey.firestoreStorage).unitPrice,
        closeTo(0.148186499, 1e-12),
      );
      expect(price(UsagePriceKey.firestoreStorage).usageUnit, 'GiBy.mo');
    });

    test('the other multi-regions, label case ignored', () {
      expect(pick(UsagePriceKey.firestoreReads, 'nam5'), '8DF6-F08F-F58A');
      // "Nam7 (with free tier)" preferred over "nam7".
      expect(pick(UsagePriceKey.firestoreStorage, 'nam7'), 'F002-1652-8D70');
      expect(
        pick(
          UsagePriceKey.firestoreStorage,
          'nam7',
          skus.where((sku) => sku.skuId != 'F002-1652-8D70').toList(),
        ),
        '78C4-6FED-81A0',
      );
    });

    test('the free tier variant preferred, else the other one', () {
      var withoutFreeTier = skus
          .where((sku) => sku.skuId != '0001-48D2-BE14')
          .toList();
      expect(
        pick(UsagePriceKey.firestoreWrites, 'eur3', withoutFreeTier),
        '895B-8A9B-00FC',
      );
      expect(
        pick(UsagePriceKey.firestoreWrites, 'europe-west1', withoutFreeTier),
        '292D-9E5C-9971',
      );
    });

    test('cloud run tier 2 region, region from the sku not its text', () {
      expect(
        pick(UsagePriceKey.runCpuRequestBased, 'europe-west2'),
        '085C-A237-027A',
      );
      expect(
        pick(UsagePriceKey.runMemoryRequestBased, 'europe-west2'),
        '600C-3782-6708',
      );
      // "Services CPU (Instance-based billing) in in asia-northeast1".
      expect(
        pick(UsagePriceKey.runCpuInstanceBased, 'asia-northeast1'),
        '490F-75A9-E3F1',
      );
      expect(
        pick(UsagePriceKey.runCpuInstanceBased, 'europe-west4'),
        'B1AA-55C7-3911',
      );
      // Global ones in any region.
      expect(pick(UsagePriceKey.runRequests, 'us-central1'), '2DA5-55D3-E679');
      expect(
        pick(UsagePriceKey.artifactRegistryStorage, 'us-central1'),
        '8502-299A-ABAF',
      );
      expect(
        pick(UsagePriceKey.schedulerJobDays, 'us-central1'),
        'A5D6-43A2-28A7',
      );
    });

    test('no sku: null', () {
      // Not recorded.
      expect(
        pick(UsagePriceKey.runMemoryInstanceBased, 'europe-west2'),
        isNull,
      );
      expect(pick(UsagePriceKey.firestoreReads, 'asia-east1'), isNull);
      expect(pick(UsagePriceKey.firestoreWrites, 'nam5'), isNull);
      // An unknown multi-region.
      expect(pick(UsagePriceKey.firestoreReads, 'eur9'), isNull);
      // A Run region is not a Firestore one.
      expect(pick(UsagePriceKey.firestoreReads, 'europe-west4'), isNull);
      expect(pick(UsagePriceKey.runRequests, 'europe-west1', []), isNull);
    });

    test('a sku of another service or unit is never picked', () {
      var requests = skus.firstWhere((sku) => sku.skuId == '2DA5-55D3-E679');
      SkuPrice copy({String? serviceId, String? usageUnit}) => SkuPrice(
        skuId: requests.skuId,
        serviceId: serviceId ?? requests.serviceId,
        description: requests.description,
        usageUnit: usageUnit ?? requests.usageUnit,
        currencyCode: requests.currencyCode,
        regions: requests.regions,
        tiers: requests.tiers,
      );
      expect(
        pick(UsagePriceKey.runRequests, 'europe-west1', [
          copy(serviceId: _schedulerServiceId),
        ]),
        isNull,
      );
      expect(
        pick(UsagePriceKey.runRequests, 'europe-west1', [copy(usageUnit: 'h')]),
        isNull,
      );
      expect(
        pick(UsagePriceKey.runRequests, 'europe-west1', [copy()]),
        '2DA5-55D3-E679',
      );
    });

    test('UsagePriceKey service ids and units', () {
      expect(UsagePriceKey.values.map((key) => key.serviceId).toSet(), {
        _firestoreServiceId,
        _cloudRunServiceId,
        _schedulerServiceId,
        _artifactRegistryServiceId,
        _cloudStorageServiceId,
      });
      expect(UsagePriceKey.firestoreStorage.usageUnit, 'GiBy.mo');
      expect(UsagePriceKey.runCpuRequestBased.usageUnit, 's');
      expect(UsagePriceKey.runMemoryInstanceBased.usageUnit, 'GiBy.s');
      expect(UsagePriceKey.schedulerJobDays.usageUnit, 'count');
      expect(UsagePriceKey.cloudStorageArchiveStorage.usageUnit, 'GiBy.mo');
      expect(UsagePriceKey.cloudStorageNearlineClassB.usageUnit, 'count');
      expect(UsagePriceKey.cloudStorageFirebaseDownload.usageUnit, 'GiBy');
    });
  });

  group('getCatalogSkus', () {
    late Map<String, List<Map<String, Object?>>> recorded;

    setUpAll(() {
      recorded = _readRecordedSkus();
    });

    /// Answers the recorded skus of each service, [pageSize] per page.
    FirebaseManagerClient catalogClient({int pageSize = 10}) => client((
      request,
    ) async {
      var segments = request.url.pathSegments;
      // /v1/services/<serviceId>/skus
      var all = recorded[segments[2]] ?? const [];
      var token = request.url.queryParameters['pageToken'];
      var start = token == null ? 0 : int.parse(token);
      var end = start + pageSize > all.length ? all.length : start + pageSize;
      return http.Response(
        jsonEncode({
          'skus': all.sublist(start, end),
          'nextPageToken': end < all.length ? '$end' : '',
        }),
        200,
      );
    });

    test('every page, only the skus a rule can pick', () async {
      var c = catalogClient();
      var skus = await c.getCatalogSkus(
        _firestoreServiceId,
        currencyCode: 'EUR',
      );
      // Enterprise reads, TTL deletes, Enterprise storage dropped.
      expect(skus.map((sku) => sku.skuId), [
        '1EE6-6347-FE28',
        '0001-48D2-BE14',
        '8291-255C-50FF',
        '0DBC-A2CA-1BB8',
        '60EE-EF9D-4B76',
        '895B-8A9B-00FC',
        '57FA-46FB-A1E3',
        '292D-9E5C-9971',
        '9BCC-F447-5CA1',
        '9F6D-50E3-2F9F',
        'EE67-CF10-6229',
        '8DF6-F08F-F58A',
        'F002-1652-8D70',
        '78C4-6FED-81A0',
      ]);
      expect(urls, hasLength(2));
      expect(urls.first.path, '/v1/services/$_firestoreServiceId/skus');
      expect(urls.first.queryParameters['currencyCode'], 'EUR');
      expect(urls.last.queryParameters['pageToken'], '10');
      expect(skus.every((sku) => sku.currencyCode == 'EUR'), isTrue);
    });

    test('cloud run, scheduler, artifact registry', () async {
      var c = catalogClient(pageSize: 100);
      expect(
        (await c.getCatalogSkus(
          _cloudRunServiceId,
          currencyCode: 'EUR',
        )).map((sku) => sku.skuId),
        [
          '2DA5-55D3-E679',
          '4856-B847-F1EB',
          '02A2-9231-36A6',
          '085C-A237-027A',
          '600C-3782-6708',
          '4C19-DF1E-81AB',
          'A1D5-F449-FAFC',
          '490F-75A9-E3F1',
          // Min instance, "Instances", Jobs dropped; europe-west4 kept.
          'B1AA-55C7-3911',
        ],
      );
      expect(
        (await c.getCatalogSkus(
          _schedulerServiceId,
          currencyCode: 'EUR',
        )).map((sku) => sku.skuId),
        ['A5D6-43A2-28A7'],
      );
      // Egress dropped.
      expect(
        (await c.getCatalogSkus(
          _artifactRegistryServiceId,
          currencyCode: 'EUR',
        )).map((sku) => sku.skuId),
        ['8502-299A-ABAF'],
      );
    });

    test('cloud storage', () async {
      var c = catalogClient(pageSize: 100);
      expect(
        (await c.getCatalogSkus(
          _cloudStorageServiceId,
          currencyCode: 'EUR',
        )).map((sku) => sku.skuId),
        [
          '91B5-8ABC-06EC',
          'A703-5CB6-E0BF',
          'EC40-8747-D6FF',
          '89D8-0CF9-9F2E',
          'E67D-A4FA-4CF3',
          'E5F0-6A5D-7BAD',
          '0D5D-6E23-4250',
          'BAE2-255B-64A7',
          '1845-1496-2891',
          '361C-27C1-D7CE',
          'D78D-ECDE-752A',
          '4CF0-069A-15D9',
          'B7BF-2911-04C8',
          'ED7A-CB32-823B',
          // The Dual-region twins are kept (a key matches them), never
          // picked for a single region.
          '0548-E341-C883',
          'FDBF-9FEC-415F',
          '141D-1A1B-38E1',
          // Autoclass and Early Delete dropped.
          '4DBF-185F-A415',
          '7870-010B-2763',
          '9ADA-9AED-1B24',
          '8AE7-5BBD-8F38',
          '52BA-29B5-BE3B',
          '25CC-1111-816F',
          '9559-D2EC-1D33',
          '36B5-7D3A-C3EE',
          'C31D-D5AC-885F',
          '5693-D6A3-C16C',
          '8C3E-BC32-E512',
          'B2C2-1D02-E27F',
          'F3A8-B939-4A19',
          '1DBA-E3C9-B2A8',
          // Autoclass, Tagging and HNS operations dropped.
          '22EB-AAE8-FBCD',
          '07A4-C7D5-D204',
          // Download APAC and the transfers between regions dropped.
        ],
      );
    });

    test('errors are thrown', () async {
      var c = client((request) async => _denied());
      await expectLater(
        c.getCatalogSkus(_firestoreServiceId, currencyCode: 'EUR'),
        throwsA(isA<FirebaseRestException>()),
      );
    });
  });
}
