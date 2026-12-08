/// Managing Firebase projects through the Google REST APIs: the projects
/// (Firebase Management), the hosting sites (configuration, versions,
/// number of versions kept), their usage and the storage of the projects
/// (Cloud Monitoring), the parents and the access of the projects (Cloud
/// Resource Manager), the service accounts and their keys (IAM).
///
/// Works on the web too. The credentials come from a
/// [GoogleAccessTokenProvider], the io ones (Firebase CLI login, gcloud) are
/// in `firebase_manager_io.dart`.
library;

import 'src/firebase_manager/google_access_token.dart';

export 'src/firebase_manager/artifact_registry_api.dart'
    show
        ArtifactRegistryRepositoryInfo,
        FirebaseManagerClientArtifactRegistryExt,
        firebaseCleanupPolicyId,
        firebaseCleanupPolicyRefusal,
        firebaseCleanupPolicyPatchBody;
export 'src/firebase_manager/billed_costs.dart' show BilledCostsSumsExt;
export 'src/firebase_manager/billing_export_api.dart'
    show
        BillingExportTable,
        BillingExportScan,
        BilledCostRow,
        BilledCosts,
        FirebaseManagerClientBillingExportExt,
        billingExportTablePrefix,
        billingAccountIdFromExportTableId,
        billingExportCostsQuery,
        billingInvoiceMonth,
        previousBillingInvoiceMonth;
export 'src/firebase_manager/cloud_billing_api.dart'
    show
        GoogleBillingInfo,
        SkuTier,
        SkuPrice,
        UsagePriceKey,
        FirebaseManagerClientCloudBillingExt,
        pickSkuPrice;
export 'src/firebase_manager/cloud_resource_manager_api.dart'
    show
        GoogleCloudProjectInfo,
        GoogleCloudOrganizationInfo,
        GoogleCloudProjectAccess,
        FirebaseManagerClientResourceManagerExt,
        googleCloudResourceManagerUrl,
        googleTokenInfoUrl;
export 'src/firebase_manager/cloud_run_api.dart'
    show CloudRunServiceUsage, FirebaseManagerClientCloudRunExt;
export 'src/firebase_manager/cloud_scheduler_api.dart'
    show CloudSchedulerJobInfo, FirebaseManagerClientCloudSchedulerExt;
export 'src/firebase_manager/cloud_storage_usage_api.dart'
    show
        CloudStorageBucketUsage,
        CloudStorageLocationType,
        CloudStorageOperationClass,
        FirebaseManagerClientCloudStorageExt,
        cloudStorageByteSecondsPerGibMonth,
        cloudStorageLocationType,
        cloudStorageOperationClass,
        isFirebaseStorageBucket,
        isGoogleManagedBucket;
export 'src/firebase_manager/firebase_hosting_api.dart'
    show
        FirebaseHostingSiteInfo,
        FirebaseHostingSiteConfig,
        FirebaseHostingVersionInfo,
        FirebaseHostingVersionsSummary,
        FirebaseManagerClientHostingExt,
        firebaseHostingMaxVersionsText;
export 'src/firebase_manager/firebase_hosting_max_versions.dart'
    show
        FirebaseHostingSiteMaxVersions,
        firebaseHostingMaxVersionsTarget,
        firebaseHostingProjectsMaxVersions,
        firebaseHostingProjectsMaxVersionsLog,
        firebaseHostingMaxVersionsSummary;
export 'src/firebase_manager/firebase_manager_client.dart'
    show
        FirebaseManagerClient,
        FirebaseProjectInfo,
        FirebaseRestException,
        isGoogleServiceDisabled;
export 'src/firebase_manager/firebase_usage_api.dart'
    show
        FirebaseHostingSiteUsage,
        FirebaseProjectStorageUsage,
        FirebaseManagerClientUsageExt,
        firebaseHostingStorageMetricType,
        cloudStorageStorageMetricType,
        firestoreStorageMetricTypes,
        firebaseDatabaseStorageMetricType,
        artifactRegistryStorageMetricType;
export 'src/firebase_manager/firestore_usage_api.dart'
    show
        FirestoreDatabaseInfo,
        FirestoreDatabaseUsage,
        FirestoreDailyOps,
        FirestoreUsage,
        FirebaseManagerClientFirestoreUsageExt,
        firestoreFreeDailyReads,
        firestoreFreeDailyWrites,
        firestoreFreeDailyDeletes,
        firestoreFreeStorageBytes;
export 'src/firebase_manager/google_access_token.dart'
    show GoogleAccessTokenClient, GoogleAccessTokenProvider, GoogleAccessToken;
export 'src/firebase_manager/iam_api.dart'
    show
        GoogleServiceAccountInfo,
        GoogleServiceAccountKeyInfo,
        FirebaseManagerClientIamExt,
        firebaseAdminSdkServiceAccountIn,
        firebaseAdminSdkServiceAccountPrefix,
        googleIamUrl,
        googleServiceAccountsConsoleUrl,
        googleServiceAccountMaxKeys;
export 'src/firebase_manager/usage_estimate.dart'
    show
        ProjectUsage,
        EstimateLine,
        ProjectEstimate,
        AccountEstimate,
        estimateProjectCost,
        estimateAccounts,
        usageProductFirestore,
        usageProductCloudRun,
        usageProductScheduler,
        usageProductArtifactRegistry,
        usageProductCloudStorage,
        usageProductBilling,
        cloudRunFreeMonthlyRequests,
        cloudRunFreeMonthlyCpuSeconds,
        cloudRunFreeMonthlyGibSeconds,
        cloudRunFreeMonthlyInstanceCpuSeconds,
        cloudRunFreeMonthlyInstanceGibSeconds,
        cloudSchedulerFreeMonthlyJobDays,
        artifactRegistryFreeGib,
        cloudStorageFreeMonthlyGibMonths,
        cloudStorageFreeTierRegions,
        cloudStorageFreeMonthlyClassAOperations,
        cloudStorageFreeMonthlyClassBOperations,
        cloudStorageFreeMonthlyDownloadGib,
        firebaseAppspotBucketFreeGib,
        firebaseAppspotBucketFreeDailyDownloadGib,
        firebaseAppspotBucketFreeDailyUploads,
        firebaseAppspotBucketFreeDailyDownloads;
export 'src/firebase_manager/usage_time.dart'
    show pacificMidnightAfter, pacificMonthStart, pacificDay;
