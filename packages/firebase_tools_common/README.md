# tekartik_firebase_tools_common

Firebase developer tools for dart, on the firebase abstractions only:

- the **emulator suite** of a firebase folder (starting it, querying its
  status) — the same api as `tekartik_firebase_emulator`;
- the **`firebase` cli deploy commands** of a firebase project (functions,
  firestore rules and indexes, storage rules, serve) — the firebase part of
  `tekartik_firebase_build`;
- an **explorer** for the auth users, the firestore database and the storage
  bucket of a project;
- the **`gcloud firestore export`** of a project, to a cloud storage bucket,
  and the import back;
- a **REST manager** of the projects of an account: the hosting sites, the
  number of versions they keep, their versions and storage usage — works on
  the web too;
- the **`dev_build` console menus** built on top of the first four.

Nothing here picks a firebase implementation, so nothing here can reach a real
project on its own. **[`tekartik_firebase_tools`](../firebase_tools) binds all
of this to the admin sdk and adds the main dev menu — that is the package to
depend on unless you are supplying your own implementation.**

Reading a project past its rules, and listing or creating its auth users, needs
privileged credentials. That belongs in a dev tool, never in an app.

## Setup

A git dependency (not on pub.dev), a dev dependency of an app (its `tool/`
scripts and tests):

```yaml
dev_dependencies:
  tekartik_firebase_tools_common:
    git:
      url: https://github.com/tekartik/firebase_tools.dart
      path: packages/firebase_tools_common
```

Platforms: the emulator, the deploy commands and the export start the
`firebase` and `gcloud` command lines, Dart VM only (Linux, macOS, Windows).
`firebase_explorer.dart` runs wherever its firebase implementation runs, and
`firebase_manager.dart` on the web too.

## Entry points

| Import | Holds |
| --- | --- |
| `package:tekartik_firebase_tools_common/firebase_tools_common.dart` | everything but the menus |
| `package:tekartik_firebase_tools_common/firebase_emulator.dart` | `FirebaseEmulatorService`, `FirebaseEmulator`, `FirebaseEmulatorOptions`, `firebaseEmulatorRunUntilEnter` (a `tool/start_emulator.dart` script) |
| `package:tekartik_firebase_tools_common/firebase_project.dart` | `FirebaseProjectBuilder`, `FirebaseProjectOptions`, `firebaseFolderProjectId` |
| `package:tekartik_firebase_tools_common/firebase_explorer.dart` | `FirebaseToolsContext` and the three explorers, plus the path helpers |
| `package:tekartik_firebase_tools_common/firestore_export.dart` | `FirestoreExporter`, `FirestoreExportOptions` |
| `package:tekartik_firebase_tools_common/firebase_manager.dart` | `FirebaseManagerClient`, its hosting and usage extensions, `GoogleAccessTokenProvider` (web compatible) |
| `package:tekartik_firebase_tools_common/firebase_manager_io.dart` | the same plus the Firebase CLI login and gcloud token providers |
| `package:tekartik_firebase_tools_common/menu.dart` | the `dev_build` menus |

## Starting the emulators

`FirebaseEmulatorService` runs `firebase emulators:start` in a firebase folder
(`firebase.json` and `.firebaserc`) and returns once every emulator is ready:

```dart
import 'package:tekartik_firebase_tools_common/firebase_emulator.dart';

Future<void> main() async {
  var service = FirebaseEmulatorService(path: 'emulator');
  var emulator = await service.start(
    options: FirebaseEmulatorOptions(
      projectId: 'demo-my-app', // a demo- id: no real project behind it
      onlyAuth: true,
      onlyFirestore: true,
    ),
  );
  try {
    // ... talk to localhost:9099 (auth) and localhost:8080 (firestore)
  } finally {
    await emulator.stop();
  }
}
```

`start` holds a machine wide lock (`firebaseEmulatorLockName`) until `stop`:
another process or isolate starting the emulators waits for it (10 minutes at
most) instead of clashing on the ports, so always `stop` it. An emulator hub
already running on `localhost:4400` with the requested services is reused
rather than started again.

## Exploring a project

A `FirebaseToolsContext` names the project and builds its services on first
use — declaring a menu over one costs no network call and no credential
lookup. A failed build (no credentials yet, no network) is not kept: the next
use builds again.

This package only knows how to build one over services you already have:

```dart
import 'package:tekartik_firebase_tools_common/firebase_explorer.dart';

var context = FirebaseToolsContext.services(
  FirebaseToolsServices(
    firebaseApp: firebaseApp,
    authService: authService,
    firestoreService: firestoreService,
    storageService: storageService,
  ),
);
```

Reaching a real project is `tekartik_firebase_tools`'
`newFirebaseToolsContextAdminSdk(projectId: 'my_project')` and friends.

### Auth users

```dart
var auth = await context.authExplorer;
var user = await auth.findUserByEmail('alex@example.com');
for (var user in await auth.listUsers(maxResults: 100)) {
  print(firebaseUserText(user)); // alex@example.com (uid)
}
```

`listUsers` needs an implementation that can enumerate users; ask
`supportsListUsers` first, or catch the `StateError` it throws otherwise.

### Firestore

The explorer keeps a current path the way a shell keeps a current directory.
Paths alternate collection and document segments, so the root and every
document hold collections while every collection holds documents.

```dart
var firestore = await context.firestoreExplorer;
firestore.cd('app/my_app');           // relative, `/…` absolute, `..` up
var listing = await firestore.list(); // its sub collections
var document = await firestore.getDocument();
```

Entering a document that does not exist works and is the point: firestore
keeps a document id alive as soon as something hangs below it, so
`app/my_app` routinely has sub collections while the document itself was never
written. `getDocument` reports it with `exists` false and lists its
collections all the same.

Bringing those ids into a *collection* listing needs a `listDocuments` call,
which the tekartik abstraction does not cover — so it needs a
`FirestoreCollectionDocumentIdsLister`, passed either directly or through a
`FirestoreDocumentIdsListerResolver` on the context. `tekartik_firebase_tools`
supplies one backed by the admin sdk native instance; check
`supportsMissingDocuments` to know whether one is in place.

### Storage

A bucket stores flat file names that happen to contain `/`, so the directories
are inferred from those names — an empty one simply does not exist.

```dart
var storage = await context.storageExplorer;
storage.cd('image');

// One level deep: sub directories and the files directly in it.
var listing = await storage.list(filter: '*.png');
for (var entry in listing.entries) {
  print(entry.path);                     // full: image/thumb/a.png
  print(entry.relativeTo(storage.path)); // relative: thumb/a.png
}

// Or the flat, recursive view.
var files = await storage.listAll(filter: 'thumb');
```

A filter holding `*` or `?` is an anchored glob, any other filter is a
case-insensitive *contains*; both match names, not whole paths. The helpers
behind all of this are exported too and work on plain strings, no bucket
needed: `storagePathJoin`, `storagePathRelative`, `storagePathResolve`,
`storageNameMatchesFilter`, `storageDirectoryNamesFromPaths`, …

## Deploying a project

`FirebaseProjectBuilder` runs the `firebase` cli commands of one firebase
folder: `deployFunctions`, `deployFirestoreRules`, `deployFirestoreIndexes`,
`deployStorageRules`, `deployHosting`, `deploy` for everything, and `serve`
for the emulators.

```dart
import 'package:tekartik_firebase_tools_common/firebase_project.dart';

var builder = FirebaseProjectBuilder(
  options: FirebaseProjectOptions.firebaseFolder(path: 'my_app_dartff'),
);
await builder.deployFunctions(functions: ['commanddartv2dev']);
```

The builder is a `CommonAppBuilder` of `tekartik_common_build`, so
`generateVersion` and `bumpVersion` apply to the firebase folder package.
Deploying or compiling the functions regenerates `lib/src/version.dart` first,
in the firebase folder package and in the functions package, for those that
have one — a bumped `pubspec.yaml` is never deployed with a stale version file.
`ffBumpVersion` bumps the patch of the functions package and regenerates its
version file (`bump functions version` in the menu).

## Exporting a firestore database

`FirestoreExporter` runs the `gcloud firestore export` and `gcloud firestore
import` of one project — the managed export of the firestore admin api, a
consistent snapshot only firestore reads back, billed one read per exported
document. It needs the `gcloud` cli logged in, not the admin sdk.

```dart
import 'package:tekartik_firebase_tools_common/firestore_export.dart';

var exporter = FirestoreExporter(
  options: FirestoreExportOptions(projectId: 'my_project'),
);
// gs://my_project-backup/firestore-export/2026-09-22T10-30-00Z
var uri = await exporter.export();
```

The bucket defaults to `<projectId>-backup` and the folder in it to
`firestore-export`; `bucket:` and `bucketPath:` name another one. Each export
goes in a new dated sub folder, so nothing is ever overwritten, and `export`
returns its uri — the one `importFrom` takes back.

**Firestore only exports to a bucket in the location of the database**, which
the bucket of the app usually is not: firebase creates it wherever the project
was set up, so a `europe-west9` database and a `us-west1` app bucket is the
normal case, and the export is refused. Hence a bucket of its own, and
`checkBucket()`:

```dart
// Creates gs://my_project-backup in the location of the database when it is
// missing, and throws when an existing bucket is in the wrong one.
await exporter.checkBucket();
var uri = await exporter.export();
```

`databaseLocation()` and `bucketLocation()` (null when the bucket does not
exist) report each side, `ensureBucket()` only creates, and
`bucketLocation:` in the options overrides the location a created bucket goes
in — a multi region (`eu`) to spread the backups of a regional database wider.

### What is already in the bucket

Exports are named after their date, so sorting them puts the latest last:

```dart
var names = await exporter.listExportNames(); // empty when there is none
var name = await exporter.latestExportName(); // or just the last one
if (name != null) {
  var uri = exporter.exportUri(name);
  var usage = await exporter.usageOf(uri); // file count and total size
  print('$uri: ${usage.fileCount} file(s), '
      '${usage.size} bytes (${storageSizeText(usage.size)})');
}
```

`usageOf` and `sizeOf` (the total alone) work on any `gs://` uri, so the whole
export folder (`options.uri`) is a bucket total. They walk the object listing,
so they take as long as there are objects under the uri, and they read nothing
from firestore — no billed read.

**How many documents an export holds is not in the bucket**: an export writes
a handful of opaque output files whatever the database holds. That count lives
in the firestore export operation:

```dart
var operation = await exporter.exportOperation(uri);
// null when firestore no longer lists that export
print(operation?.documentCount); // 201
print(operation?.state);         // SUCCESSFUL
```

Firestore only keeps its operations for a while, so an old export legitimately
has none — report it as unknown rather than as zero.
`listExportOperations()` gives them all.

`collectionIds:` restricts an export to some collection groups, `async: true`
returns as soon as the operation is started rather than waiting for it, and
`FirestoreExportOptions.firebaseFolder(path:)` reads the project id from a
`.firebaserc`. An import writes into the live database: every exported
document overwrites the one that has its id, and what is not in the export is
left alone — it is never a rollback.

## Managing projects (REST)

`FirebaseManagerClient` calls the Google REST APIs with an access token:
Firebase Management (projects), Firebase Hosting (sites, configuration,
versions) and Cloud Monitoring (usage). No credentials are bundled, the token
comes from a `GoogleAccessTokenProvider`:

- `FirebaseCliAccessTokenProvider` (io): the account of `firebase login`. Its
  refresh token can only be refreshed by the OAuth client of the Firebase CLI,
  which you supply (`clientId`/`clientSecret` or `FIREBASE_CLIENT_ID`/
  `FIREBASE_CLIENT_SECRET`);
- `GcloudAccessTokenProvider` (io): `gcloud auth print-access-token`, or the
  application default credentials (their quota project is sent as
  `x-goog-user-project`);
- `GoogleAccessTokenProvider.function`: any other source, a web sign-in for
  instance.

```dart
import 'package:tekartik_firebase_tools_common/firebase_manager_io.dart';

var client = FirebaseManagerClient(
  tokenProvider: GcloudAccessTokenProvider(),
);
for (var project in await client.listProjects()) {
  for (var site in await client.listHostingSites(project.projectId)) {
    var config = await client.getHostingSiteConfig(site);
    print('$site ${firebaseHostingMaxVersionsText(config.maxVersions)}');
  }
}
client.close();
```

The release storage setting of the console ("number of previous releases to
keep") is the site `maxVersions`: unlimited by default, the oldest versions
past it are deleted on the next deploy. `setHostingSiteMaxVersions` changes
it, `firebaseHostingProjectsMaxVersions` reads or updates every site of many
projects at once (`limit: true` only lowers the unlimited or greater values,
`dryRun: true` writes nothing). `listHostingVersions` and
`FirebaseHostingVersionsSummary` give the versions kept and their size,
`getHostingUsage` the storage measured by Cloud Monitoring (a few times a
day) per site.

The usage of a project this month (Firestore, Cloud Run, Cloud Scheduler,
Artifact Registry, Cloud Storage), the Cloud Billing Catalog prices and a
cost estimate (`estimateProjectCost`, `estimateAccounts`) are extensions too,
described in the package skill (`skills/tekartik-firebase-tools-common-manager`).
The estimate is approximate: it leaves out gen 1 functions, Hosting, the
egress of the other products and discounts, and prices the Firestore backups
and point in time recovery storage at the data storage price (an
overstatement on a project with backups). Cloud Storage: the data sent is
priced as downloads to Europe and the Americas; the data sent by the Google
managed buckets (functions sources, images, Cloud Build) is not priced. A
bucket mounted by a Cloud Run service in its own region is taken as read
inside Google: its data sent is not priced either.

### The amount billed (Cloud Billing export)

The estimate is not the bill. The exact amount Google billed is in the Cloud
Billing **detailed usage cost** export, a BigQuery table
(`gcp_billing_export_resource_v1_<billing account id>`, `-` written `_`) that
the account owner turns on in the console (Billing, Billing export, BigQuery
export, Detailed usage cost; no API sets it up). The readers are extensions
too, read only (the only BigQuery job is a `SELECT`, billing at most 1 GiB):

```dart
import 'package:tekartik_firebase_tools_common/firebase_manager.dart';

Future<void> printBilled(
  FirebaseManagerClient client,
  List<String> projectIds,
) async {
  // The tables in the BigQuery datasets of the projects (a disabled BigQuery
  // API is "no table", a project failing is in failedProjectIds).
  var scan = await client.findBillingExportTables(projectIds);
  for (var table in scan.tables) {
    // The Pacific month of the invoice, `202611`.
    var month = billingInvoiceMonth(DateTime.now().toUtc());
    var costs = await client.getBillingExportCosts(table, month: month);
    // No row yet in the first hours of a month: read
    // `previousBillingInvoiceMonth(month)` and say its month.
    print('${table.billingAccountId}: ${costs.rows.length} rows, to '
        '${costs.usageEndTime}');
    for (var projectId in {for (var row in costs.rows) ?row.projectId}) {
      print('  $projectId ${costs.projectTotal(projectId).toStringAsFixed(2)} '
          '${costs.currency}');
    }
    // The rows without project (support, taxes) are never a project's.
    print('  other: ${costs.accountTotals({}).other.toStringAsFixed(2)}');
  }
}
```

- `findBillingExportTables(projectIds)` lists the datasets and tables of the
  projects (4 at a time, one retry after a 429) and returns a
  `BillingExportScan` (`tables`, `projectCount`, `failedProjectIds`); the
  standard export (`gcp_billing_export_v1_`) and the pricing export are not
  matched, they lack the resource. Scan the Cloud projects of the account, not
  only the Firebase ones: the dataset may live in any of them. Several tables
  for one account (a leftover dataset) are possible: use the one with the
  latest `BilledCosts.usageEndTime`, never add them up.
- `getBillingExportCosts(table, month:)` returns `BilledCosts` (`rows`, one
  `BilledCostRow` per project, service, resource and currency, `usageEndTime`
  the usage exported up to, the export being a few hours to a day late,
  `currency`, null when the rows differ). A row's `net` is the cost plus its
  credits (the free tiers are credits). Months are the Pacific month
  (`billingInvoiceMonth`), as the invoice. Errors are
  `FirebaseRestException`s as BigQuery answers them (a 403 `Access Denied` on
  a table you cannot read).
- The sums are an extension on `BilledCosts`: `projectTotal`, `productTotals`
  (per estimated product, by Catalog service id), `cloudRunServiceTotal`,
  `otherServices` (what the estimate does not price, biggest first),
  `hasProject` and `accountTotals(shownProjectIds)`: the amounts of the shown
  projects and of every other row (the other projects and the rows without
  project), whose sum is the account's amount whatever projects are shown.

## Menus

`menuFirebaseExplorerContent` declares the auth, firestore and storage
submenus over a context; `menuFirebaseEmulatorContent`,
`menuFirebaseProjectBuilderContent` and `menuFirestoreExportContent` do the
same for the emulator, the deploy commands and the export. The three explorer
submenus can also be declared on their own
(`menuFirebaseAuthExplorerContent`, `menuFirestoreExplorerContent`,
`menuStorageExplorerContent`), sharing a `FirebaseExplorerMenuState` so the
selected user and the name filter carry across them.

For the whole thing in one call, see `firebaseToolsMenuMain` in
`tekartik_firebase_tools`.

## Pitfalls

* An emulator started on a real project id runs the functions with the
  services that are not emulated reaching **that project** (the firebase cli
  warns "calls to these services ... will affect production"). Use a `demo-`
  project id for anything that only needs the emulators.
* A test or script reaching the emulators through an admin sdk needs the
  emulator hosts in its process environment (`FIRESTORE_EMULATOR_HOST`,
  `FIREBASE_AUTH_EMULATOR_HOST`, ...), set before it starts.
* A running emulator hub is reused when it serves the requested `only*`
  services; with no `only*` option nothing is checked, and the hub does not
  tell which project it emulates.
* `StorageExplorer.list(maxResults:)` groups the first `maxResults` objects
  of a recursive listing (the menu passes its limit, 100): a directory with
  many files deeper down can hide what sorts after them.
* `FirebaseProjectBuilder` deploys to `options.projectId`; build the options
  with `FirebaseProjectOptions.firebaseFolder(path:)` to deploy where the
  folder's `.firebaserc` points, nowhere else.

## Agent skills

The `skills/` folder holds the agent skills of this package, one per area:
`tekartik-firebase-tools-common-emulator`,
`tekartik-firebase-tools-common-deploy`,
`tekartik-firebase-tools-common-explorer`,
`tekartik-firebase-tools-common-export` and
`tekartik-firebase-tools-common-manager`. `dart run skills@ get` installs the
skills of every dependency into `.agents/skills/`.
