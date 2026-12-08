import 'dart:convert';

import 'firebase_manager_client.dart';

/// IAM API url (v1): the service accounts of a project and their keys.
const googleIamUrl = 'https://iam.googleapis.com/v1';

/// The start of the email of the service account Firebase creates for the
/// Admin SDK in each project: `firebase-adminsdk-fbsvc@<project>.iam...`
/// (`firebase-adminsdk-<5 letters>@` in the projects of before 2025).
const firebaseAdminSdkServiceAccountPrefix = 'firebase-adminsdk-';

/// The most user managed keys a service account can have; creating one more
/// fails until one is deleted.
const googleServiceAccountMaxKeys = 10;

/// A service account of a project (IAM API).
class GoogleServiceAccountInfo {
  /// Email, the id of the account
  /// (`firebase-adminsdk-fbsvc@my-project.iam.gserviceaccount.com`).
  final String email;

  /// Project id of the account.
  final String projectId;

  /// Unique numeric id, the `client_id` of its keys.
  final String? uniqueId;

  /// Display name, null when none.
  final String? displayName;

  /// Description, null when none.
  final String? description;

  /// True when the account is disabled.
  final bool disabled;

  /// A service account.
  GoogleServiceAccountInfo({
    required this.email,
    required this.projectId,
    this.uniqueId,
    this.displayName,
    this.description,
    this.disabled = false,
  });

  /// From a `serviceAccounts.list` item or from [toJson].
  factory GoogleServiceAccountInfo.fromJson(Map<String, Object?> json) =>
      GoogleServiceAccountInfo(
        email: json['email'] as String,
        projectId: json['projectId'] as String? ?? '',
        uniqueId: json['uniqueId'] as String?,
        displayName: json['displayName'] as String?,
        description: json['description'] as String?,
        disabled: json['disabled'] as bool? ?? false,
      );

  /// The REST json (the fields known here).
  Map<String, Object?> toJson() => {
    'email': email,
    'projectId': projectId,
    'uniqueId': ?uniqueId,
    'displayName': ?displayName,
    'description': ?description,
    if (disabled) 'disabled': true,
  };

  /// True for the account Firebase creates for the Admin SDK (its email
  /// starts with [firebaseAdminSdkServiceAccountPrefix]), the one of the
  /// "Generate new private key" button of the Firebase console.
  bool get isFirebaseAdminSdk =>
      email.startsWith(firebaseAdminSdkServiceAccountPrefix);

  /// The page of the Google Cloud console listing the keys of the account,
  /// where one is deleted (the accounts of the project when [uniqueId] is
  /// not known).
  String get keysConsoleUrl => uniqueId == null
      ? googleServiceAccountsConsoleUrl(projectId)
      : 'https://console.cloud.google.com/iam-admin/serviceaccounts/details/'
            '$uniqueId/keys?project=$projectId';

  @override
  String toString() =>
      '$email${displayName == null ? '' : ' ($displayName)'}'
      '${disabled ? ' disabled' : ''}';
}

/// A key of a service account (IAM API), never its private part.
class GoogleServiceAccountKeyInfo {
  /// Key id, the `private_key_id` of the json of the key.
  final String id;

  /// Email of the service account of the key.
  final String email;

  /// `USER_MANAGED` (a key made by a user, downloaded once) or
  /// `SYSTEM_MANAGED` (rotated by Google, used by its services).
  final String keyType;

  /// Start of validity, null when not reported.
  final DateTime? validAfterTime;

  /// End of validity (year 9999 for a user managed key), null when not
  /// reported.
  final DateTime? validBeforeTime;

  /// True when the key is disabled.
  final bool disabled;

  /// A key.
  GoogleServiceAccountKeyInfo({
    required this.id,
    required this.email,
    required this.keyType,
    this.validAfterTime,
    this.validBeforeTime,
    this.disabled = false,
  });

  /// From a `keys.list` item
  /// (`name: projects/<p>/serviceAccounts/<email>/keys/<id>`) or from
  /// [toJson].
  factory GoogleServiceAccountKeyInfo.fromJson(Map<String, Object?> json) {
    var name = json['name'] as String;
    var parts = name.split('/');
    var isResourceName = parts.length >= 6 && parts[parts.length - 2] == 'keys';
    return GoogleServiceAccountKeyInfo(
      id: isResourceName ? parts.last : name,
      email: isResourceName
          ? parts[parts.length - 3]
          : json['email'] as String? ?? '',
      keyType: json['keyType'] as String? ?? 'KEY_TYPE_UNSPECIFIED',
      validAfterTime: DateTime.tryParse(
        json['validAfterTime'] as String? ?? '',
      ),
      validBeforeTime: DateTime.tryParse(
        json['validBeforeTime'] as String? ?? '',
      ),
      disabled: json['disabled'] as bool? ?? false,
    );
  }

  /// Json form read back by [GoogleServiceAccountKeyInfo.fromJson].
  Map<String, Object?> toJson() => {
    'name': id,
    'email': email,
    'keyType': keyType,
    'validAfterTime': ?validAfterTime?.toUtc().toIso8601String(),
    'validBeforeTime': ?validBeforeTime?.toUtc().toIso8601String(),
    if (disabled) 'disabled': true,
  };

  /// True for a key made by a user ([keyType] `USER_MANAGED`).
  bool get isUserManaged => keyType == 'USER_MANAGED';

  @override
  String toString() =>
      '$id $keyType'
      '${validAfterTime == null ? '' : ' since ${validAfterTime!.toUtc().toIso8601String()}'}'
      '${disabled ? ' disabled' : ''}';
}

/// The Firebase Admin SDK service account among [accounts] (those of a
/// project, [GoogleServiceAccountInfo.isFirebaseAdminSdk]), the `-fbsvc` one
/// first when there are several; null when none is.
GoogleServiceAccountInfo? firebaseAdminSdkServiceAccountIn(
  Iterable<GoogleServiceAccountInfo> accounts,
) {
  var adminSdk = accounts.where((account) => account.isFirebaseAdminSdk);
  return adminSdk
          .where(
            (account) => account.email.startsWith(
              '${firebaseAdminSdkServiceAccountPrefix}fbsvc@',
            ),
          )
          .firstOrNull ??
      adminSdk.firstOrNull;
}

/// The page of the Google Cloud console listing the service accounts of
/// [projectId] (a click on one, then Keys, shows its keys).
String googleServiceAccountsConsoleUrl(String projectId) =>
    'https://console.cloud.google.com/iam-admin/serviceaccounts'
    '?project=$projectId';

String _accountUrl(String projectId, String email) =>
    '$googleIamUrl/projects/$projectId/serviceAccounts/'
    '${Uri.encodeComponent(email)}';

/// Service accounts and their keys (IAM API).
///
/// The token needs the `cloud-platform` scope (the Firebase CLI login,
/// gcloud and the application default credentials have it). Creating a key
/// needs the `iam.serviceAccountKeys.create` permission on the project
/// (Owner, or Service Account Key Admin), and fails in an organization
/// whose policy `iam.disableServiceAccountKeyCreation` is enforced.
extension FirebaseManagerClientIamExt on FirebaseManagerClient {
  /// The service accounts of [projectId], sorted by email.
  Future<List<GoogleServiceAccountInfo>> listServiceAccounts(
    String projectId,
  ) async {
    var accounts = (await listAll(
      '$googleIamUrl/projects/$projectId/serviceAccounts',
      'accounts',
    )).map(GoogleServiceAccountInfo.fromJson).toList();
    accounts.sort((a, b) => a.email.compareTo(b.email));
    return accounts;
  }

  /// The Firebase Admin SDK service account of [projectId]
  /// ([GoogleServiceAccountInfo.isFirebaseAdminSdk]), the `-fbsvc` one
  /// first when there are several; null when the project has none (not a
  /// Firebase project, or the account was deleted).
  Future<GoogleServiceAccountInfo?> getFirebaseAdminSdkServiceAccount(
    String projectId,
  ) async =>
      firebaseAdminSdkServiceAccountIn(await listServiceAccounts(projectId));

  /// The keys of the service account [email] of [projectId], the user
  /// managed ones only when [userManagedOnly], oldest first.
  Future<List<GoogleServiceAccountKeyInfo>> listServiceAccountKeys(
    String projectId,
    String email, {
    bool userManagedOnly = true,
  }) async {
    var map = await sendJson(
      'GET',
      '${_accountUrl(projectId, email)}/keys'
          '${userManagedOnly ? '?keyTypes=USER_MANAGED' : ''}',
    );
    var keys = ((map['keys'] as List?) ?? const [])
        .map(
          (item) => GoogleServiceAccountKeyInfo.fromJson(
            (item as Map).cast<String, Object?>(),
          ),
        )
        .toList();
    keys.sort((a, b) {
      var aTime = a.validAfterTime, bTime = b.validAfterTime;
      if (aTime == null || bTime == null) {
        return a.id.compareTo(b.id);
      }
      return aTime.compareTo(bTime);
    });
    return keys;
  }

  /// Creates a key of the service account [email] of [projectId] and returns
  /// the json of its credentials (`type: service_account`, `project_id`,
  /// `private_key_id`, `private_key`, `client_email`...), the file the
  /// Firebase console downloads with "Generate new private key".
  ///
  /// The private key is in the answer only: Google does not keep it, it
  /// cannot be read again. Each call creates one more key, valid until
  /// deleted (at most [googleServiceAccountMaxKeys] per account). Never log
  /// the result.
  Future<Map<String, Object?>> createServiceAccountKey(
    String projectId,
    String email,
  ) async {
    var map = await sendJson(
      'POST',
      '${_accountUrl(projectId, email)}/keys',
      body: {
        'privateKeyType': 'TYPE_GOOGLE_CREDENTIALS_FILE',
        'keyAlgorithm': 'KEY_ALG_RSA_2048',
      },
    );
    var data = map['privateKeyData'];
    if (data is! String || data.isEmpty) {
      throw FirebaseRestException(200, 'The key created has no private data');
    }
    var json = jsonDecode(utf8.decode(base64.decode(data)));
    if (json is! Map) {
      throw FirebaseRestException(200, 'The key created is not a json object');
    }
    return json.cast<String, Object?>();
  }

  /// Deletes the key [keyId] of the service account [email] of [projectId]:
  /// whatever uses it stops working.
  Future<void> deleteServiceAccountKey(
    String projectId,
    String email,
    String keyId,
  ) async {
    await sendJson(
      'DELETE',
      '${_accountUrl(projectId, email)}/keys/${Uri.encodeComponent(keyId)}',
    );
  }
}
