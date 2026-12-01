import 'billing_export_api.dart';
import 'cloud_billing_api.dart';
import 'cloud_run_api.dart';
import 'usage_estimate.dart';

/// The product ([usageProductFirestore], [usageProductCloudRun],
/// [usageProductScheduler], [usageProductArtifactRegistry] or
/// [usageProductCloudStorage]) of each Catalog service id the estimate
/// prices (`95FF-2EF5-5EA1` is Cloud Storage); several [UsagePriceKey]
/// share a service id, mapped once.
final _productByServiceId = <String, String>{
  for (var key in UsagePriceKey.values) key.serviceId: _productOf(key),
};

/// The product a price key belongs to.
String _productOf(UsagePriceKey key) => switch (key) {
  UsagePriceKey.firestoreReads ||
  UsagePriceKey.firestoreWrites ||
  UsagePriceKey.firestoreDeletes ||
  UsagePriceKey.firestoreStorage => usageProductFirestore,
  UsagePriceKey.runRequests ||
  UsagePriceKey.runCpuRequestBased ||
  UsagePriceKey.runMemoryRequestBased ||
  UsagePriceKey.runCpuInstanceBased ||
  UsagePriceKey.runMemoryInstanceBased => usageProductCloudRun,
  UsagePriceKey.schedulerJobDays => usageProductScheduler,
  UsagePriceKey.artifactRegistryStorage => usageProductArtifactRegistry,
  UsagePriceKey.cloudStorageStandardStorage ||
  UsagePriceKey.cloudStorageNearlineStorage ||
  UsagePriceKey.cloudStorageColdlineStorage ||
  UsagePriceKey.cloudStorageArchiveStorage ||
  UsagePriceKey.cloudStorageStandardClassA ||
  UsagePriceKey.cloudStorageStandardClassB ||
  UsagePriceKey.cloudStorageNearlineClassA ||
  UsagePriceKey.cloudStorageNearlineClassB ||
  UsagePriceKey.cloudStorageColdlineClassA ||
  UsagePriceKey.cloudStorageColdlineClassB ||
  UsagePriceKey.cloudStorageArchiveClassA ||
  UsagePriceKey.cloudStorageArchiveClassB ||
  UsagePriceKey.cloudStorageDownload ||
  UsagePriceKey.cloudStorageFirebaseDownload => usageProductCloudStorage,
};

/// Below this absolute amount a net is shown as `0.00`.
const _zeroAmount = 0.005;

/// Sums of the amounts billed ([BilledCostRow.net]) of a [BilledCosts].
///
/// A row without project ([BilledCostRow.projectId] null: support, taxes,
/// account level fees) is never part of a project's amount, and always in
/// the account's `other` of [accountTotals].
extension BilledCostsSumsExt on BilledCosts {
  Iterable<BilledCostRow> _projectRows(String projectId) =>
      rows.where((row) => row.projectId == projectId);

  /// True when [rows] holds a row of the project [projectId]: its billed
  /// amount is known (possibly `0.00`), whatever the products.
  bool hasProject(String projectId) =>
      rows.any((row) => row.projectId == projectId);

  /// Everything billed to the project [projectId] this month ([rows] net
  /// of credits, every service); 0 for a project without row.
  double projectTotal(String projectId) =>
      _projectRows(projectId).fold(0.0, (sum, row) => sum + row.net);

  /// The amount billed to the project [projectId] per estimated product,
  /// keyed by [usageProductFirestore], [usageProductCloudRun],
  /// [usageProductScheduler], [usageProductArtifactRegistry] and
  /// [usageProductCloudStorage] (by Catalog service id). A product without
  /// row of the project has no key; the other services are in
  /// [otherServices].
  Map<String, double> productTotals(String projectId) {
    var totals = <String, double>{};
    for (var row in _projectRows(projectId)) {
      var product = _productByServiceId[row.serviceId];
      if (product == null) continue;
      totals[product] = (totals[product] ?? 0) + row.net;
    }
    return totals;
  }

  /// The amount billed to the Cloud Run [service] of the project
  /// [projectId], null when no Cloud Run row of the project is about it.
  ///
  /// A row is the service's when its [BilledCostRow.resourceGlobalName] holds
  /// `/locations/<location>/services/<name>` at its end or followed by `/`
  /// (`.../services/<name>/revisions/<revision>`; a namesake in another
  /// location, or `<name>2`, is not counted); a row without global name is
  /// matched on its [BilledCostRow.resourceName] alone.
  double? cloudRunServiceTotal(String projectId, CloudRunServiceUsage service) {
    var suffix = '/locations/${service.location}/services/${service.name}';
    var cloudRunServiceId = UsagePriceKey.runRequests.serviceId;
    double? total;
    for (var row in _projectRows(projectId)) {
      if (row.serviceId != cloudRunServiceId) continue;
      var globalName = row.resourceGlobalName;
      var matches = globalName == null || globalName.isEmpty
          ? row.resourceName == service.name
          : globalName.endsWith(suffix) || globalName.contains('$suffix/');
      if (matches) total = (total ?? 0) + row.net;
    }
    return total;
  }

  /// The amount billed to the project [projectId] for the services the
  /// estimate does not price, summed by [BilledCostRow.serviceDescription],
  /// biggest first; a service at `0.00` is left out.
  List<({String serviceDescription, double net})> otherServices(
    String projectId,
  ) {
    var totals = <String, double>{};
    for (var row in _projectRows(projectId)) {
      if (_productByServiceId.containsKey(row.serviceId)) continue;
      totals[row.serviceDescription] =
          (totals[row.serviceDescription] ?? 0) + row.net;
    }
    var list = [
      for (var entry in totals.entries)
        if (entry.value.abs() >= _zeroAmount)
          (serviceDescription: entry.key, net: entry.value),
    ];
    list.sort((a, b) {
      var byNet = b.net.compareTo(a.net);
      return byNet != 0
          ? byNet
          : a.serviceDescription.compareTo(b.serviceDescription);
    });
    return list;
  }

  /// The amounts billed on the billing account: `shown` for the projects of
  /// [shownProjectIds], `other` for every other row (the other projects and
  /// the rows without project).
  ({double shown, double other}) accountTotals(Set<String> shownProjectIds) {
    var shown = 0.0;
    var other = 0.0;
    for (var row in rows) {
      if (shownProjectIds.contains(row.projectId)) {
        shown += row.net;
      } else {
        other += row.net;
      }
    }
    return (shown: shown, other: other);
  }
}
