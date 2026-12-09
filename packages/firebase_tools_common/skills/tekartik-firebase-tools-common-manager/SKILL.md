---
name: tekartik-firebase-tools-common-manager
description: >-
  Use when managing the Firebase projects of an account from dart (cli, menu,
  Flutter app, web) with tekartik_firebase_tools_common: FirebaseManagerClient
  listing the projects, their hosting sites, the hosting release storage
  setting (maxVersions, number of previous releases kept) and setting or
  limiting it for many projects at once, the hosting versions and their
  size, the hosting storage usage from cloud monitoring, the usage of a
  project this month and its cost estimate (getFirestoreUsage per database
  and Pacific day, getCloudRunUsage, getCloudSchedulerJobs,
  getArtifactRegistryRepositories, getCloudStorageUsage per bucket,
  getBillingInfo, the Cloud Billing Catalog
  prices with getCatalogSkus, pickSkuPrice and SkuPrice.unitPrice,
  estimateProjectCost, estimateAccounts with the billing account free tiers
  taken off once, isGoogleServiceDisabled), the Artifact Registry cleanup
  policy of the functions images (setFirebaseCleanupPolicy,
  firebaseCleanupPolicyId, firebaseCleanupPolicyRefusal), the exact amount
  billed from the Cloud Billing detailed usage cost export in BigQuery
  (findBillingExportTables, getBillingExportCosts, BilledCosts and its sums
  projectTotal, productTotals, cloudRunServiceTotal, otherServices,
  accountTotals, billingInvoiceMonth), the service accounts of a project
  and their keys (listServiceAccounts, getFirebaseAdminSdkServiceAccount,
  listServiceAccountKeys, createServiceAccountKey for the json of a new
  key, deleteServiceAccountKey), and the access
  token providers (Firebase CLI
  login, gcloud, application default credentials, a custom token).
---

# Managing Firebase projects with tekartik_firebase_tools_common

`FirebaseManagerClient` calls the Google REST APIs (Firebase Management v1beta1,
Firebase Hosting v1beta1, Cloud Monitoring v3, Firestore Admin, Cloud Run
Admin v2, Cloud Scheduler, Artifact Registry, Cloud Billing, BigQuery) with an
OAuth access token. It holds the projects; the hosting and the usage are
extensions on it, so new areas can be added the same way.

## Guidelines

* Import `package:tekartik_firebase_tools_common/firebase_manager.dart` in code
  that must run on the web (a Flutter app), and
  `package:tekartik_firebase_tools_common/firebase_manager_io.dart` for the io
  token providers. Nothing here bundles credentials.
* Pick a `GoogleAccessTokenProvider`:
  * `FirebaseCliAccessTokenProvider`: the account of `firebase login`, read
    from `~/.config/configstore/firebase-tools.json` (never written).
    `FIREBASE_TOKEN` takes precedence. Refreshing needs the OAuth client of
    the Firebase CLI, which the caller supplies (`clientId`,
    `clientSecret`, or `FIREBASE_CLIENT_ID` / `FIREBASE_CLIENT_SECRET`):
    without it only the cached CLI token works, for an hour at most, unless
    `refreshWithCli: true` lets the CLI refresh it (`firebase projects:list
    --json` once the token expired, then the configuration read again;
    `firebase` must be on the PATH).
  * Their commands (gcloud, the CLI refresh) run in a background isolate,
    with the `shellEnvironment` of the caller, once for concurrent calls:
    safe from the UI isolate of a desktop app.
  * `GcloudAccessTokenProvider()`: `gcloud auth print-access-token`;
    `GcloudAccessTokenProvider(applicationDefault: true)` uses the application
    default credentials and sends their quota project as
    `x-goog-user-project`, which the Firebase APIs require for user ADC.
  * `GoogleAccessTokenProvider.function(() async => token)` for anything
    else (a web sign-in, tests).
  * `googleAccessTokenProviderFromName('firebase' | 'gcloud' | 'adc')` maps a
    command line option (`firebaseCliRefresh: true` for `refreshWithCli`).
* `GoogleAccessTokenClient(tokenProvider, quotaProjectId: ...)` is an http
  `Client` sending the provider's token (and its quota project as
  `x-goog-user-project`) with every request: hand it to the rest
  implementations of firebase (`firebaseRest.initializeAppWithClient(client,
  projectId: ...)` of tekartik_firebase_rest) to read and write a project as
  a user owning it, no service account needed. The token of `gcloud auth
  login` needs a quota project for some apis (auth users): pass the project
  itself. Closing it leaves an http client passed to it open.
* Errors come as `FirebaseRestException` (status code and the API message).
  A project without hosting or without the Monitoring API enabled fails on
  its own: catch per project when looping over many.
* `listProjects()` returns the active projects sorted by id
  (`FirebaseProjectInfo`, with `toJson`/`fromJson` to cache them).
  `listHostingSites(projectId)` puts the default site first.
* `FirebaseHostingSiteConfig.maxVersions` is the console "number of previous
  releases to keep": `null` means unlimited (the default of a new site). The
  versions past it are deleted on the next deploy, not right away.
  `setHostingSiteMaxVersions(site, n)` takes `n >= 1` and only touches that
  field (`updateMask=maxVersions`).
* `firebaseHostingProjectsMaxVersions(client, projectIds:)` reads every site of
  the projects (concurrently, results in `projectIds` order); with
  `maxVersions:` it sets them, `limit: true` only lowers the unlimited or
  greater values, `dryRun: true` reports without writing. Show a dry run and
  ask before writing to many projects. `firebaseHostingProjectsMaxVersionsLog`
  writes one line per site and a summary.
* `listHostingVersions(site)` lists every version, most recent first, deleted
  ones included: `FirebaseHostingVersionsSummary` counts and sums the
  finalized ones (the ones kept in storage). A site with an unlimited setting
  can have hundreds, which costs one call per hundred.
* `getHostingUsage(projectId)` returns the storage per site id from Cloud
  Monitoring (`firebasehosting.googleapis.com/storage/total_bytes`, measured a
  few times a day) and the bytes sent this month when reported (often not).

### Usage of a project and its cost estimate

Days and months are Pacific time (`America/Los_Angeles`, US daylight saving):
the Firestore free quotas reset at Pacific midnight, Monitoring daily buckets
end on it and so does the billing month. `now:` (UTC) on the readers is for
tests. The helpers `pacificDay(utc)` (`2026-11-29`), `pacificMonthStart(utc)`
and `pacificMidnightAfter(utc)` return Pacific days and midnights (UTC
instants), also for the 23 and 25 hour days of the daylight saving changes.

* **Not used is not an error**: `isGoogleServiceDisabled(error)` is true for
  the 403 of an API not enabled (`SERVICE_DISABLED`, `has not been used in
  project`). The readers return `null` for it (`getFirestoreUsage` also for a
  project without database), so a product reads as "not used", no error and
  no amount. Any other error is thrown: catch per product, one failing
  product must not hide the others. Exception: a Cloud Monitoring API not
  enabled is a `StateError` from `getFirestoreUsage`, `getCloudRunUsage` and
  `getCloudStorageUsage` (the usage cannot be read, which is not "not used").
* `getFirestoreUsage(projectId)`: `FirestoreUsage` with `days` (every Pacific
  day of the month to date and of the last 7 days, today last, zeros for a
  quiet day), `today`, `peak7Days`, `monthTotals` and `storageBytes`, all of
  the `(default)` database, the only one with the free quotas
  (`firestoreFreeDailyReads` 50000, `firestoreFreeDailyWrites` 20000,
  `firestoreFreeDailyDeletes` 20000, `firestoreFreeStorageBytes` 1 GiB). The
  other databases are `otherDatabases` (`FirestoreDatabaseUsage`, billed in
  full), per database, never summed with `(default)`. `listFirestoreDatabases`
  gives the databases and their location.
* `getCloudRunUsage(projectId)`: the services of every location (gen 2
  Cloud Functions are services) with this month's `requests` and
  `billableSeconds`, `cpuSeconds` and `gibSeconds` (billable time x limit),
  `requestBased` or instance based CPU (request based only with `cpuIdle:
  true` on the first container, or no `resources` at all: the Run v2 answer
  leaves a false `cpuIdle` out), `mountedBuckets` (the buckets of its
  `template.volumes[].gcs.bucket`, empty in a json cached before it). A
  service deleted this month but
  still billed comes last with `deleted: true`, its limits (`cpuLimit`,
  `memoryBytes`, so `cpuSeconds`, `gibSeconds`) unknown (`null`).
* `getCloudSchedulerJobs(projectId)` reads the jobs of every location
  (schedule, state, last attempt); `job.failed` and `job.statusCodeName`
  (`NOT_FOUND`) give a failed last run.
* `getArtifactRegistryRepositories(projectId)` reads the repositories of every
  location with `sizeBytes`, `cleanupPolicyIds`, `cleanupPolicyDryRun`,
  `firebaseCleanupDays` and `isFunctionsRepository` (`gcf-artifacts`, the
  images of the Cloud Functions).
* `getCloudStorageUsage(projectId, now:)` reads every bucket seen by Cloud
  Monitoring this Pacific month (`CloudStorageBucketUsage`: `gibMonths` per
  storage class, `classAOperations`, `classBOperations`, `sentBytes`,
  `location` lower case); `[]` without bucket, a `StateError` when the
  Monitoring API is not enabled. `isFirebaseStorageBucket`
  (`<project>.appspot.com` or `<project>.firebasestorage.app`) and
  `isGoogleManagedBucket` (functions sources, Cloud Run source deploys
  `run-sources-`, images, Cloud Build: their data sent is not priced) name
  them.
* `getBillingInfo(projectId)`: `GoogleBillingInfo` (`enabled`, billing
  account, `currencyCode`). `null` when the billing is not readable (403: not
  a billing viewer), `enabled: false` for a project without billing (Spark),
  `currencyCode` null when only the account is not readable: no amount in
  those cases, never a guessed currency.
* **Prices** come from the Cloud Billing Catalog, never from constants:
  `getCatalogSkus(serviceId, currencyCode: 'EUR')` for each
  `UsagePriceKey.serviceId` (every page, only the SKUs the keys can pick),
  then `pickSkuPrice(skus, UsagePriceKey.runRequests, region: 'europe-west1')`
  (`null`: "no price found"; the Firestore region is the database location
  id, `eur3`; the Cloud Storage one the bucket location, `europe-west6`,
  `eu`, `eur4`, its storage picked on `SkuPrice.serviceRegions`). Cache the
  SKUs (`SkuPrice.toJson`/`fromJson`), they change rarely: a week is fine,
  but read them again when `UsagePriceKey.values` holds a service id the
  cache lacks (a price cached without `serviceRegions` never prices a
  Cloud Storage storage).
* **Price a usage with `SkuPrice.unitPrice`**, not `priceOf`. A Catalog price
  keeps its tiers and the free part is the start of the first paid tier,
  per aggregation period (per project and day for Firestore, per billing
  account and month for the others). `unitPrice` is the price of one unit past
  that free part: use it on a usage whose free part was already taken off (the
  Firestore daily quota per day, the account's free tier once). `priceOf`
  over a month of a project would give the free tier to every project and
  every month again.
* `estimateProjectCost(usage, prices)` takes a `ProjectUsage` (the products
  read, `null` for one not used or failed, its message in `errors` by
  `usageProduct...` key, `billing`, `readTime`) and the Catalog SKUs, and
  returns a `ProjectEstimate` (`lines` per product with `details` per item,
  `total`, `currencyCode`), or `null` when there is no amount to compute
  (billing not readable, disabled, account not readable). It is accrued to the
  usage's read time (each project in its own Pacific month and days so far),
  uses only the SKUs in the currency of the billing account, and a usage
  without price gives an `amount` of `null`. `isPartial` is true when its
  `total` leaves out part of the usage (a priced product in `errors`, or a
  line or detail without amount): say so next to the amount
  (`≈ €0.42 (partial)`). It does **not** take off the free
  tiers of the billing account (Cloud Run requests, vCPU and GiB seconds,
  Scheduler 93 job-days, Artifact Registry 0.5 GiB, Cloud Storage 5 GiB-months
  of Standard storage in us-east1, us-west1 and us-central1, 5000 class A and
  50000 class B regional Standard operations, 100 GiB of downloads:
  `cloudRunFree...`, `cloudSchedulerFreeMonthlyJobDays`,
  `artifactRegistryFreeGib`, `cloudStorageFree...`), only the per day
  Firestore quotas and the no-cost levels of the legacy `<project>.appspot.com`
  bucket (5 GiB stored, 1 GiB downloaded, 20000 class A and 50000 class B
  operations a day: `firebaseAppspotBucketFree...`).
  Cloud Storage has one detail per bucket (`<location>/<bucket>`, the Firebase
  one's usage text starting `Firebase Storage (<bucket>)`) and no line for an
  empty bucket list. The data sent by a Google managed bucket, or by a bucket
  a Cloud Run service of the project mounts in the bucket's own region
  (`CloudRunServiceUsage.mountedBuckets`, read inside Google), is not priced
  (`sent within Google, not priced`); the line says `sent <x> GiB (<y> GiB
  within Google)`, `x` every bucket's, `y` the part not priced.
* `estimateAccounts([(usage, estimate), ...], now:)` adds the projects per
  billing account and currency and takes the free tiers off **once per
  account** (`AccountEstimate.gross` before, `total` after, `projectCount`).
  Each estimate stays at its own read time; the ones of another Pacific month
  than `now` are left out of the sums (`staleCount`); `partialCount` counts
  the projects added whose estimate `isPartial`. It covers the projects
  given: the total of an account is complete only if every project of the
  account is given, read this month and not partial.
* **The estimate is approximate**: the products it prices are Firestore,
  Cloud Run (gen 2 functions included), Cloud Scheduler (every job, paused
  ones too), Artifact Registry and Cloud Storage (every bucket); not gen 1
  functions, Hosting, the egress of the other products or discounts. The
  Firestore backups and point in time recovery storage (in `storageBytes`)
  are priced at the data storage price, an overstatement on a project with
  backups. Cloud Storage: the data sent is priced as downloads to Europe and
  the Americas; the data sent by the Google managed buckets (functions
  sources, images, Cloud Build) is not priced, nor the data of a bucket
  mounted by a Cloud Run service in its own region (taken as read inside
  Google); a bucket's operations are priced at its main storage class.
  Present it as `≈` with what it leaves out.
* `setFirebaseCleanupPolicy(repositoryName, days:)` sets the policy of
  `firebase functions:artifacts:setpolicy` (id `firebaseCleanupPolicyId`,
  `firebase-functions-cleanup`, the images of any tag older than `days` days,
  1 by default, are deleted; a repository has it when its `cleanupPolicyIds`
  contains that id) on a
  `gcf-artifacts` repository (`projects/<p>/locations/<l>/repositories/gcf-artifacts`),
  keeping its other policies and its labels but the CLI's opt-out one. It is
  the only write of the usage api and **it deletes images for good: never call
  it without asking the user first**, showing the repository and the days, and
  never on a project they marked as not to touch. It throws an
  `ArgumentError` (before any request) for another repository or `days < 1`,
  and a `StateError` when `firebaseCleanupPolicyRefusal(repository)` is not
  null: the repository's other policies are in dry run
  (`cleanupPolicyDryRun`), setting the policy turns the dry run off and would
  start them. Call `firebaseCleanupPolicyRefusal` first, to explain instead of
  catching.

### The amount billed (Cloud Billing export)

The estimate is not the bill: the exact amount is in the Cloud Billing
**detailed usage cost** export, a BigQuery table
`gcp_billing_export_resource_v1_<billing account id>` (`-` written `_`) that
the owner of the billing account turns on in the console (no API does it; a
multi-region dataset is backfilled from the previous month, up to five days).
Everything here is read only.

* `findBillingExportTables(projectIds)` finds the tables in the BigQuery
  datasets of those projects (`datasets.list`, `tables.list`; 4 projects at a
  time, one retry after a 429) as a `BillingExportScan`: `tables`
  (`BillingExportTable`: `projectId`, `datasetId`, `tableId`,
  `billingAccountId`, `location`, `path`), `projectCount` and
  `failedProjectIds`. A project whose BigQuery API is not enabled
  (`isGoogleServiceDisabled`) holds no table, it is not a failure; any other
  error puts the project in `failedProjectIds` and the scan goes on, so say
  "no export found" only with the unreadable projects counted. Give it every
  Cloud project the account sees (Cloud Resource Manager), not only the
  Firebase ones: the dataset may be in any of them. Cache the scan (it is
  slow); the standard export (`gcp_billing_export_v1_`) and
  `cloud_pricing_export` are not matched, they lack the resource.
* `getBillingExportCosts(table, month: '202611')` runs one `SELECT` in the
  table's project and location (named query parameters, a partition filter,
  at most 1 GiB billed so a wrong filter fails instead of scanning the table)
  and returns `BilledCosts`: `rows` (`BilledCostRow`: `projectId`,
  `serviceId`, `serviceDescription`, `resourceName`, `resourceGlobalName`,
  `currency`, `cost`, `credits`, `net` = cost + credits), `usageEndTime` (the
  usage exported up to: the export is hours to a day late, show it),
  `readTime`, `currency` (null for rows in several currencies: never add
  them). `toJson`/`fromJson` cache it. Errors are `FirebaseRestException`
  (a 403 `Access Denied` on a table that is not readable by this account),
  `FormatException` (other columns) or `StateError` (job never complete).
* **The month is the invoice month**, the Pacific month:
  `billingInvoiceMonth(utc)` (`202611`), `previousBillingInvoiceMonth`. In
  the first hours of a month it has no row yet: read the previous month and
  say its month (`€0.71 billed in October`), never show it as this month's.
  An export turned on this month has no row for the previous one either:
  "no data yet".
* The sums are the extension `BilledCostsSumsExt` on `BilledCosts`:
  `hasProject(id)`, `projectTotal(id)`, `productTotals(id)` (by
  `usageProductFirestore`, `usageProductCloudRun`, `usageProductScheduler`,
  `usageProductArtifactRegistry`, `usageProductCloudStorage`, from the
  Catalog service ids),
  `cloudRunServiceTotal(id, service)` (a `CloudRunServiceUsage`, matched on
  the global name's location and name, null without row),
  `otherServices(id)` (the services the estimate does not price, biggest
  first) and `accountTotals(shownProjectIds)` (`shown` and `other`). A row
  without project (support, taxes, account level fees) is never a project's:
  it is in `other`. A row of a project without resource stays in that
  project's total and product, as the console counts it. Never add the
  tables of two accounts, nor two tables of one account: use the one with the
  latest `usageEndTime`.
* The billed amount is the bill (credits taken off, rounded by Google at the
  invoice), the estimate is live: show both, the billed one with the time it
  is exported to, and write it without `≈`.

### Service accounts and their keys (IAM)

* `listServiceAccounts(projectId)` (`GoogleServiceAccountInfo`: `email`,
  `uniqueId`, `displayName`, `disabled`, `keysConsoleUrl`), sorted by email.
  `getFirebaseAdminSdkServiceAccount(projectId)` (or
  `firebaseAdminSdkServiceAccountIn(accounts)`) picks the account Firebase
  made for the Admin SDK (`firebase-adminsdk-fbsvc@<project>...`, the older
  projects `firebase-adminsdk-<5 letters>@`), the one of the console's
  "Generate new private key".
* `listServiceAccountKeys(projectId, email)` lists the keys made by users
  (`userManagedOnly: false` adds the ones Google rotates), oldest first,
  never their private part (`GoogleServiceAccountKeyInfo`: `id`, the
  `private_key_id` of the key json, `validAfterTime`).
* `createServiceAccountKey(projectId, email)` makes a key and returns the
  key json (`type: service_account`, `private_key`...), the downloaded file
  of the console: the only copy, Google keeps none. Each call adds a key,
  valid until `deleteServiceAccountKey`, and an account has at most
  `googleServiceAccountMaxKeys` (10). Never log the result; check the key
  count first, and ask before creating or deleting one.
* The token needs the `cloud-platform` scope (the three io providers have
  it) and the permission to manage the keys (Owner, Service Account Key
  Admin); an organization policy `iam.disableServiceAccountKeyCreation`
  refuses the creation (a 400 `FAILED_PRECONDITION`).

## Examples

### Limit every site of the account to 2 versions

```dart
import 'dart:io';

import 'package:tekartik_firebase_tools_common/firebase_manager_io.dart';

Future<void> main(List<String> args) async {
  var client = FirebaseManagerClient(
    tokenProvider: googleAccessTokenProviderFromName('gcloud'),
  );
  try {
    var projectIds = (await client.listProjects())
        .map((project) => project.projectId)
        .toList();
    // Without --apply, only show what would change.
    await firebaseHostingProjectsMaxVersionsLog(
      client,
      projectIds: projectIds,
      maxVersions: 2,
      limit: true,
      dryRun: !args.contains('--apply'),
      log: stdout.writeln,
    );
  } finally {
    client.close();
  }
}
```

### Sites, setting, versions and storage of one project

```dart
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';

Future<void> dumpHosting(FirebaseManagerClient client, String projectId) async {
  var usage = await client.getHostingUsage(projectId);
  for (var site in await client.listHostingSites(projectId)) {
    var config = await client.getHostingSiteConfig(site);
    var versions = FirebaseHostingVersionsSummary(
      await client.listHostingVersions(site),
    );
    print(
      '$site kept: ${firebaseHostingMaxVersionsText(config.maxVersions)}, '
      'versions: ${versions.finalizedCount} '
      '(${versions.finalizedBytes} bytes), '
      'storage: ${usage[site.siteId]?.storageBytes ?? '?'} bytes',
    );
  }
}
```

### Web app with its own token

```dart
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';

FirebaseManagerClient webClient(Future<String> Function() signInToken) =>
    FirebaseManagerClient(
      tokenProvider: GoogleAccessTokenProvider.function(
        signInToken,
        description: 'google sign-in',
      ),
    );
```

### Usage and cost estimate of some projects, per billing account

```dart
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';

/// Reads a product, `null` when not used or failed (the error is kept).
Future<T?> _read<T>(
  Map<String, String> errors,
  String product,
  Future<T?> Function() reader,
) async {
  try {
    return await reader();
  } catch (e) {
    errors[product] = '$e';
    return null;
  }
}

Future<ProjectUsage> readUsage(
  FirebaseManagerClient client,
  String projectId,
) async {
  var errors = <String, String>{};
  var readTime = DateTime.now().toUtc();
  var (billing, firestore, cloudRun, scheduler, repositories) = await (
    _read(errors, usageProductBilling, () => client.getBillingInfo(projectId)),
    _read(
      errors,
      usageProductFirestore,
      () => client.getFirestoreUsage(projectId, now: readTime),
    ),
    _read(
      errors,
      usageProductCloudRun,
      () => client.getCloudRunUsage(projectId, now: readTime),
    ),
    _read(
      errors,
      usageProductScheduler,
      () => client.getCloudSchedulerJobs(projectId),
    ),
    _read(
      errors,
      usageProductArtifactRegistry,
      () => client.getArtifactRegistryRepositories(projectId),
    ),
  ).wait;
  return ProjectUsage(
    projectId: projectId,
    readTime: readTime,
    billing: billing,
    firestore: firestore,
    cloudRun: cloudRun,
    scheduler: scheduler,
    artifactRegistry: repositories,
    errors: errors,
  );
}

Future<void> printEstimates(
  FirebaseManagerClient client,
  List<String> projectIds,
) async {
  var projects = <(ProjectUsage, ProjectEstimate)>[];
  var prices = <String, List<SkuPrice>>{};
  for (var projectId in projectIds) {
    var usage = await readUsage(client, projectId);
    var currencyCode = usage.billing?.currencyCode;
    if (currencyCode == null) {
      // Spark, or billing not readable: usage only, no amount.
      print('$projectId: no estimate');
      continue;
    }
    // One read of the Catalog per currency (cache it for a week).
    var skus = prices[currencyCode] ??= [
      for (var serviceId in {
        for (var key in UsagePriceKey.values) key.serviceId,
      })
        ...await client.getCatalogSkus(serviceId, currencyCode: currencyCode),
    ];
    var estimate = estimateProjectCost(usage, skus);
    if (estimate == null) {
      continue;
    }
    projects.add((usage, estimate));
    print('$projectId: ≈ ${estimate.total.toStringAsFixed(2)} $currencyCode');
    for (var line in estimate.lines) {
      // A null amount is "no price found".
      print(
        '  ${line.product}: ${line.amount?.toStringAsFixed(2)} ${line.usage}',
      );
    }
  }
  // The free tiers of each billing account are taken off once.
  for (var account in estimateAccounts(projects, now: DateTime.now().toUtc())) {
    print(
      '${account.billingAccountName}: ≈ ${account.total.toStringAsFixed(2)} '
      '${account.currencyCode} for ${account.projectCount} projects '
      '(${account.gross.toStringAsFixed(2)} before the free tiers)',
    );
  }
}
```

### The amount billed per project this month

```dart
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';

/// The amount billed this month to each project of the Cloud projects given,
/// per billing account with an export.
Future<void> printBilled(
  FirebaseManagerClient client,
  List<String> projectIds,
) async {
  var scan = await client.findBillingExportTables(projectIds);
  if (scan.tables.isEmpty) {
    print('no billing export found (${scan.failedProjectIds.length} projects '
        'not readable)');
    return;
  }
  var month = billingInvoiceMonth(DateTime.now().toUtc());
  for (var table in scan.tables) {
    try {
      var costs = await client.getBillingExportCosts(table, month: month);
      for (var projectId in {for (var row in costs.rows) ?row.projectId}) {
        print(
          '${table.billingAccountId} $projectId '
          '${costs.projectTotal(projectId).toStringAsFixed(2)} '
          '${costs.currency} (to ${costs.usageEndTime})',
        );
      }
      print('other: ${costs.accountTotals({}).other.toStringAsFixed(2)}');
    } on FirebaseRestException catch (e) {
      // One account not readable never hides the others.
      print('${table.billingAccountId}: $e');
    }
  }
}
```

### Set the cleanup policy of the functions images, after asking

`confirm` is a stub for the caller's own question to the user (a prompt, a dialog).

```dart
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';

Future<bool> confirm(String question) async => false;

/// Sets the cleanup policy of the functions images, after asking.
Future<void> cleanFunctionsImages(
  FirebaseManagerClient client,
  String projectId,
) async {
  var repositories =
      await client.getArtifactRegistryRepositories(projectId) ?? const [];
  for (var repository in repositories.where((r) => r.isFunctionsRepository)) {
    // By its id: its days can be unreadable (null) with the policy set.
    if (repository.cleanupPolicyIds.contains(firebaseCleanupPolicyId)) {
      continue; // Already has the policy.
    }
    var refusal = firebaseCleanupPolicyRefusal(repository);
    if (refusal != null) {
      print('${repository.name}: $refusal');
      continue;
    }
    if (await confirm(
      'Delete the images older than 1 day of ${repository.name} '
      '(${repository.sizeBytes} bytes)?',
    )) {
      await client.setFirebaseCleanupPolicy(repository.name, days: 1);
    }
  }
}
```

### The keys of the Admin SDK service account, then a new one

```dart
import 'dart:convert';
import 'dart:io';

import 'package:tekartik_firebase_tools_common/firebase_manager_io.dart';

Future<void> main() async {
  var client = FirebaseManagerClient(
    tokenProvider: googleAccessTokenProviderFromName('gcloud'),
  );
  try {
    var account = await client.getFirebaseAdminSdkServiceAccount('my-project');
    if (account == null) {
      return; // Not a Firebase project.
    }
    var keys = await client.listServiceAccountKeys('my-project', account.email);
    print('${account.email}: ${keys.length} key(s), ${account.keysConsoleUrl}');
    if (keys.length < googleServiceAccountMaxKeys) {
      var json = await client.createServiceAccountKey(
        'my-project',
        account.email,
      );
      // The only copy of the private key: owner only, never printed.
      var file = File('.local/service_account.json');
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(json));
    }
  } finally {
    client.close();
  }
}
```
