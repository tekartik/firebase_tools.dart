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

const _billingAccountName = 'billingAccounts/000000-000000-000000';

/// The recorded Catalog SKUs (EUR, 2026-11-29), raw, per service id: the
/// picked ones and a few near misses the rules must reject.
Map<String, List<Map<String, Object?>>> _readRecordedSkus() {
  var json =
      jsonDecode(
            File(
              'test/data/cloud_billing_catalog_skus.json',
            ).readAsStringSync(),
          )
          as Map<String, Object?>;
  return json.map(
    (serviceId, skus) => MapEntry(
      serviceId,
      (skus as List)
          .map((sku) => (sku as Map).cast<String, Object?>())
          .toList(),
    ),
  );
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
        },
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
      });
      expect(UsagePriceKey.firestoreStorage.usageUnit, 'GiBy.mo');
      expect(UsagePriceKey.runCpuRequestBased.usageUnit, 's');
      expect(UsagePriceKey.runMemoryInstanceBased.usageUnit, 'GiBy.s');
      expect(UsagePriceKey.schedulerJobDays.usageUnit, 'count');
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

    test('errors are thrown', () async {
      var c = client((request) async => _denied());
      await expectLater(
        c.getCatalogSkus(_firestoreServiceId, currencyCode: 'EUR'),
        throwsA(isA<FirebaseRestException>()),
      );
    });
  });
}
