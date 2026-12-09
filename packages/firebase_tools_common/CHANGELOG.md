## Unreleased

- `firebase_manager_io.dart`: `GcloudAccessTokenProvider` and
  `FirebaseCliAccessTokenProvider.refreshWithCli` run their command in a
  background isolate (a desktop app's window no longer stalls on the fork),
  once for concurrent calls.
- `firebase_manager.dart`: `GoogleAccessTokenClient`, an http client sending
  the token of a `GoogleAccessTokenProvider` (and its quota project) with
  each request, to use the rest apis of a project as a user owning it.
- `firebase_manager_io.dart`: `FirebaseCliAccessTokenProvider.refreshWithCli`
  (`firebaseCliRefresh` of `googleAccessTokenProviderFromName`): without the
  OAuth client of the Firebase CLI, an expired token is refreshed by the CLI
  itself (`firebase projects:list`).
- `firebase_manager.dart`: the service accounts of a project and their keys
  (IAM API, `FirebaseManagerClientIamExt`): `listServiceAccounts`,
  `getFirebaseAdminSdkServiceAccount`, `listServiceAccountKeys`,
  `createServiceAccountKey` (the json of a new key, as the console's
  "Generate new private key") and `deleteServiceAccountKey`
  (`GoogleServiceAccountInfo`, `GoogleServiceAccountKeyInfo`).
- `firebase_manager.dart`: `findBillingExportTables` finds the Cloud Billing
  detailed usage cost export tables in the BigQuery datasets of projects
  (`BillingExportScan`, `BillingExportTable`, `billingExportTablePrefix`).
- `firebase_manager.dart`: `getBillingExportCosts` reads the costs of an
  invoice month from such a table, a read only query with named parameters
  billing at most 1 GiB (`BilledCosts`, `BilledCostRow`,
  `billingExportCostsQuery`, `billingInvoiceMonth`,
  `previousBillingInvoiceMonth`).
- `firebase_manager.dart`: the sums of the billed costs (`BilledCostsSumsExt`
  on `BilledCosts`): `projectTotal`, `productTotals`, `cloudRunServiceTotal`,
  `otherServices`, `accountTotals` (rows without project in `other`) and
  `hasProject`: the exact amount billed per project, product and Cloud Run
  service, next to the usage estimate (documented in the README and the
  package skill).
- `firebase_manager.dart`: the usage of a project this month and its cost
  estimate: `getFirestoreUsage` (per database and Pacific day),
  `getCloudRunUsage`, `getCloudSchedulerJobs`,
  `getArtifactRegistryRepositories` and `setFirebaseCleanupPolicy` (the
  Firebase CLI's cleanup policy, `firebaseCleanupPolicyId`),
  `getBillingInfo`, the Cloud Billing Catalog prices (`getCatalogSkus`,
  `pickSkuPrice`), `estimateProjectCost` (`ProjectEstimate.isPartial`) and
  `estimateAccounts` (the billing account free tiers taken off once,
  `partialCount`).
- `firebase_manager.dart`: `getCloudStorageUsage` reads the usage of every
  Cloud Storage bucket of a project this Pacific month (`CloudStorageBucketUsage`:
  GiB months per storage class from the hourly means of `total_byte_seconds`,
  class A and B operations by `cloudStorageOperationClass`, bytes sent, size;
  a `StateError` when Cloud Monitoring is not enabled, as the Firestore and
  Cloud Run readers), with `isGoogleManagedBucket` (`run-sources-` buckets
  included) and `isFirebaseStorageBucket`; `getMetricTimeSeries` takes a
  `pageToken`.
- `firebase_manager.dart`: `CloudRunServiceUsage.mountedBuckets`, the
  buckets a service mounts as volumes (`template.volumes[].gcs.bucket`;
  empty in a json cached before it).
- `firebase_manager.dart`: the estimate prices Cloud Storage
  (`usageProductCloudStorage`, `ProjectUsage.cloudStorage`): one detail per
  bucket, its storage per class and location, its operations at the prices
  of its main class, its data sent as downloads (not the Google managed
  buckets', nor a bucket's mounted by a Cloud Run service in its region;
  the line says the part sent within Google; the legacy
  `<project>.appspot.com` bucket at `Network Data
  Transfer GAE/Firebase Storage`, its no-cost levels taken off:
  `firebaseAppspotBucketFreeGib`, `firebaseAppspotBucketFreeDailyDownloadGib`,
  `firebaseAppspotBucketFreeDailyUploads`,
  `firebaseAppspotBucketFreeDailyDownloads`);
  the Cloud Storage `UsagePriceKey`s (Catalog service `95FF-2EF5-5EA1`,
  `SkuPrice.serviceRegions`, `cloudStorageLocationType`), the account free
  tiers taken off once (`cloudStorageFreeMonthlyGibMonths` in
  `cloudStorageFreeTierRegions` only, `cloudStorageFreeMonthlyClassAOperations`,
  `cloudStorageFreeMonthlyClassBOperations`,
  `cloudStorageFreeMonthlyDownloadGib`), and its billed rows counted in
  `productTotals`, no longer in `otherServices`.

## 0.1.9

- `FirebaseEmulatorService.start` holds a machine wide lock (`GlobalLock`
  of synchronized 3.6.0, `firebaseEmulatorLockName`) until
  `FirebaseEmulator.stop`, an emulator already running included: another
  isolate or process starting the emulator waits for it (at most
  `lockTimeout`, 10 minutes by default) instead of clashing on its ports or
  having its emulator stopped.

## 0.1.8

- `FirebaseEmulator.stop` waits for the firebase cli to exit (killed after
  30s): it returned once the interrupt was sent, while the emulators were
  still shutting down, and a start right after took them as running then
  failed talking to them (connection refused).

## 0.1.7

- `FirebaseProjectBuilder.ffBumpVersion`: bumps the patch of the functions
  package and regenerates its `lib/src/version.dart`; a `bump functions
  version` menu item.

## 0.1.6

- `firebase_manager.dart` (web compatible) and `firebase_manager_io.dart`:
  `FirebaseManagerClient` on the Google REST APIs, the projects of the
  account, their hosting sites, configuration (`maxVersions`, the number of
  versions kept) and versions, the hosting storage usage from Cloud
  Monitoring, `firebaseHostingProjectsMaxVersions` to view, set or limit the
  versions kept of many projects at once. Access tokens from the Firebase CLI
  login (its OAuth client supplied by the caller), gcloud or any function.

## 0.1.5

- `FirebaseProjectBuilder.deployHosting` (`firebaseHostingDeployOnly`): the
  hosting sites of a firebase folder, or only some targets; a `deploy hosting`
  menu item.
- `FirebaseEmulatorOptions.onlyHosting` (`--only ...,hosting`), and the
  hosting port in `EmulatorServiceRunningStatus`.

## 0.1.4

- `FirestoreExporter` / `FirestoreExportOptions`: the `gcloud firestore
  export` and `import` of a project, to a dated folder of a cloud storage
  bucket, `<projectId>-backup` unless another is named.
  `menuFirestoreExportContent` declares them in a `dev_build` menu, and the
  command lines are built by `firestoreExportCommand` /
  `firestoreImportCommand`.
- `checkBucket` / `ensureBucket` / `databaseLocation` / `bucketLocation`:
  firestore only exports to a bucket in the location of the database, so the
  backup bucket is created there on first use and a mismatch is reported
  before the export rather than by `gcloud` after it
  (`firestoreExportLocationMatches`).
- `listExportNames` / `latestExportName` / `sizeOf` / `usageOf`: the exports
  already in the bucket, and the size and file count of one (`gcloud storage
  ls`, `gcloud storage du`), with `storageSizeText` for a readable byte count.
- `exportOperation` / `listExportOperations`: the document count and the state
  of an export, from `gcloud firestore operations list` — the bucket holds no
  record count.
- Agent skill `tekartik-firebase-tools-common-export`.

## 0.1.3

- `compileAndDeployFunctions` removed: `firebase deploy` compiles the dart
  functions itself (`dart pub get`, `build_runner`, `dart compile exe`), no
  compile step is needed before `deployFunctions`. `compileFunctions` stays as
  a local compilation check, documented as such.

## 0.1.2

- `FirebaseProjectBuilder` is a `CommonAppBuilder` of `tekartik_common_build`;
  `deployFunctions` and `compileFunctions` regenerate the generated
  `lib/src/version.dart` of the firebase folder package and of the functions
  package first (`generateFunctionsVersionIfNeeded`).
- Agent skills in `skills/`: emulator, deploy, explorer.

## 0.1.1

- `force` option (`firebase deploy --force`) on the `FirebaseProjectBuilder`
  deploy methods, `firebaseDeployCommand` helper.

## 0.1.0

- Initial version, aggregating `tekartik_firebase_emulator` and the firebase
  parts of `tekartik_firebase_build`, plus an explorer for auth users,
  firestore and storage on the firebase abstractions only.
