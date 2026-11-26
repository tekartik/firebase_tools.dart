import 'firebase_manager_client.dart';

/// Cloud Resource Manager API url (v1).
const googleCloudResourceManagerUrl =
    'https://cloudresourcemanager.googleapis.com/v1';

/// Google OAuth token information url, the account of an access token.
const googleTokenInfoUrl = 'https://oauth2.googleapis.com/tokeninfo';

/// A Google Cloud project as Cloud Resource Manager lists it: its parent
/// (organization or folder).
class GoogleCloudProjectInfo {
  /// Project id.
  final String projectId;

  /// Parent type, `organization` or `folder`, null when the project has no
  /// parent.
  final String? parentType;

  /// Parent id (a number), null when the project has no parent.
  final String? parentId;

  /// A project and its parent.
  GoogleCloudProjectInfo({
    required this.projectId,
    this.parentType,
    this.parentId,
  });

  /// From a v1 `projects` item (`projectId`, `parent: {type, id}`).
  factory GoogleCloudProjectInfo.fromJson(Map<String, Object?> json) {
    var parent = (json['parent'] as Map?)?.cast<String, Object?>();
    return GoogleCloudProjectInfo(
      projectId: json['projectId'] as String,
      parentType: parent?['type'] as String?,
      parentId: parent?['id']?.toString(),
    );
  }

  /// `organization/<id>` or `folder/<id>`, null when the project has no
  /// parent.
  String? get parent =>
      parentType == null || parentId == null ? null : '$parentType/$parentId';

  @override
  String toString() => '$projectId${parent == null ? '' : ' ($parent)'}';
}

/// An organization the account can see.
class GoogleCloudOrganizationInfo {
  /// Organization id (a number).
  final String id;

  /// Display name (its domain, `example.com`), null when unknown.
  final String? displayName;

  /// An organization.
  GoogleCloudOrganizationInfo({required this.id, this.displayName});

  /// From a v1 `organizations:search` item (`name: organizations/<id>`,
  /// `displayName`).
  factory GoogleCloudOrganizationInfo.fromJson(Map<String, Object?> json) =>
      GoogleCloudOrganizationInfo(
        id: (json['name'] as String).split('/').last,
        displayName: json['displayName'] as String?,
      );

  @override
  String toString() => '$id${displayName == null ? '' : ' $displayName'}';
}

/// The access of an account to a project, from the IAM policy of the
/// project.
class GoogleCloudProjectAccess {
  /// The roles granted to the account itself, without their `roles/` prefix
  /// (`owner`, `editor`, `firebase.admin`), sorted. A role coming from a
  /// group, a domain or the organization is not listed.
  final List<String> roles;

  /// The members of the owner role (`user:<email>`,
  /// `serviceAccount:<email>`, `group:<email>`, `domain:<domain>`).
  final List<String> owners;

  /// An access.
  GoogleCloudProjectAccess({required this.roles, required this.owners});

  /// From an IAM policy (`bindings: [{role, members}]`) for [account] (an
  /// email, null when unknown: no role found).
  factory GoogleCloudProjectAccess.fromPolicy(
    Map<String, Object?> policy, {
    required String? account,
  }) {
    var accountMember = account == null ? null : 'user:$account'.toLowerCase();
    var roles = <String>{};
    var owners = <String>[];
    for (var binding in (policy['bindings'] as List?) ?? const []) {
      var map = (binding as Map).cast<String, Object?>();
      var role = map['role'] as String?;
      if (role == null || map['condition'] != null) {
        continue;
      }
      var members = ((map['members'] as List?) ?? const []).cast<String>();
      if (accountMember != null &&
          members.any((member) => member.toLowerCase() == accountMember)) {
        roles.add(
          role.startsWith('roles/') ? role.substring('roles/'.length) : role,
        );
      }
      if (role == 'roles/owner') {
        owners.addAll(members);
      }
    }
    return GoogleCloudProjectAccess(
      roles: roles.toList()..sort(),
      owners: owners,
    );
  }

  /// True when the account is owner of the project.
  bool get isOwner => roles.contains('owner');

  /// The domains of the [owners] other than [account] (an email), sorted
  /// and unique: the domain of an email (`example.com`), `service account`
  /// for a service account.
  List<String> otherOwnerDomains(String? account) {
    var domains = <String>{};
    for (var member in owners) {
      var separator = member.indexOf(':');
      var kind = separator < 0 ? '' : member.substring(0, separator);
      var value = member.substring(separator + 1);
      // deleted:user:<email>?uid=<id>
      if (kind == 'deleted') {
        continue;
      }
      if (kind == 'user' &&
          account != null &&
          value.toLowerCase() == account.toLowerCase()) {
        continue;
      }
      if (kind == 'serviceAccount') {
        domains.add('service account');
      } else if (value.contains('@')) {
        domains.add(value.split('@').last.toLowerCase());
      } else {
        domains.add(value.toLowerCase());
      }
    }
    return domains.toList()..sort();
  }

  @override
  String toString() => 'roles $roles owners ${owners.length}';
}

/// Cloud Resource Manager REST API (v1): the parents of the projects and the
/// access of the account. Its quota per minute is low for a shared OAuth
/// client (the Firebase CLI one): expect a [FirebaseRestException] 429 when
/// reading many projects at once.
extension FirebaseManagerClientResourceManagerExt on FirebaseManagerClient {
  /// The active Google Cloud projects of the account, with their parent.
  Future<List<GoogleCloudProjectInfo>> listCloudProjects() async {
    var projects = await listAll(
      '$googleCloudResourceManagerUrl/projects?filter=lifecycleState%3AACTIVE',
      'projects',
    );
    return projects.map(GoogleCloudProjectInfo.fromJson).toList();
  }

  /// The organizations the account can see (the first page).
  Future<List<GoogleCloudOrganizationInfo>> searchOrganizations() async {
    var json = await sendJson(
      'POST',
      '$googleCloudResourceManagerUrl/organizations:search',
      body: const {},
    );
    return ((json['organizations'] as List?) ?? const [])
        .map(
          (item) => GoogleCloudOrganizationInfo.fromJson(
            (item as Map).cast<String, Object?>(),
          ),
        )
        .toList();
  }

  /// The access of [account] (an email, see [getAccountEmail]) to
  /// [projectId], from its IAM policy (needs the
  /// `resourcemanager.projects.getIamPolicy` permission, viewers have it).
  Future<GoogleCloudProjectAccess> getProjectAccess(
    String projectId, {
    required String? account,
  }) async {
    var policy = await sendJson(
      'POST',
      '$googleCloudResourceManagerUrl/projects/$projectId:getIamPolicy',
      body: const {},
    );
    return GoogleCloudProjectAccess.fromPolicy(policy, account: account);
  }

  /// The email of the account of the access token, null when the token does
  /// not tell (no email scope).
  Future<String?> getAccountEmail() async {
    var token = await tokenProvider.getAccessToken();
    var json = await sendJson(
      'GET',
      '$googleTokenInfoUrl?access_token=${Uri.encodeQueryComponent(token)}',
    );
    return json['email'] as String?;
  }
}
