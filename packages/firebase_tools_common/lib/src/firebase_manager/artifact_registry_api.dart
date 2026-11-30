import 'package:pool/pool.dart';

import 'firebase_manager_client.dart';

/// Artifact Registry API url (v1).
const _artifactRegistryUrl = 'https://artifactregistry.googleapis.com/v1';

/// Id of the repository Cloud Functions stores its images in.
const _functionsRepositoryId = 'gcf-artifacts';

/// Id of the cleanup policy the Firebase CLI sets (`firebase
/// functions:artifacts:setpolicy`), `CLEANUP_POLICY_ID` in firebase-tools
/// `lib/functions/artifacts.js`: the one `setFirebaseCleanupPolicy` sets.
/// A repository has that policy when its
/// [ArtifactRegistryRepositoryInfo.cleanupPolicyIds] contains it (its
/// [ArtifactRegistryRepositoryInfo.firebaseCleanupDays] can be null with an
/// unreadable `olderThan`).
const firebaseCleanupPolicyId = 'firebase-functions-cleanup';

/// Label the Firebase CLI puts on a repository whose owner opted out of its
/// cleanup policy (`OPT_OUT_LABEL_KEY`), removed when the policy is set.
const _firebaseCleanupOptOutLabel = 'firebase-functions-cleanup-opted-out';

const _secondsInDay = 24 * 60 * 60;

/// A repository name, `projects/<p>/locations/<l>/repositories/<id>`, the id
/// is the group 1.
final _repositoryNameRegExp = RegExp(
  r'^projects/[^/]+/locations/[^/]+/repositories/([^/]+)$',
);

/// An Artifact Registry repository of a project.
class ArtifactRegistryRepositoryInfo {
  /// Full resource name, `projects/<p>/locations/<l>/repositories/<id>`.
  final String name;

  /// Repository id (the last segment of [name]), `gcf-artifacts`.
  final String id;

  /// Location of the repository, `europe-west1`.
  final String location;

  /// Format of the artifacts (`DOCKER`...), null when not reported.
  final String? format;

  /// Size of the stored artifacts in bytes (0 when not reported, a new
  /// repository).
  final int sizeBytes;

  /// Ids of the cleanup policies of the repository (the keys of its
  /// `cleanupPolicies`), in the order reported.
  final List<String> cleanupPolicyIds;

  /// True when the cleanup policies only log what they would delete (the
  /// repository `cleanupPolicyDryRun`): setting `cleanupPolicyDryRun` to
  /// false would start all of them.
  final bool cleanupPolicyDryRun;

  /// Days of the Firebase CLI policy (`firebase-functions-cleanup`, images
  /// older than that are deleted), null when the repository has no such
  /// policy or its `olderThan` is not a whole number of seconds.
  final int? firebaseCleanupDays;

  /// A repository.
  ArtifactRegistryRepositoryInfo({
    required this.name,
    required this.id,
    required this.location,
    this.format,
    this.sizeBytes = 0,
    this.cleanupPolicyIds = const [],
    this.cleanupPolicyDryRun = false,
    this.firebaseCleanupDays,
  });

  /// From a `repositories.list` or `repositories.get` item (`name`,
  /// `format`, `sizeBytes`, `cleanupPolicies`...) or from [toJson].
  factory ArtifactRegistryRepositoryInfo.fromJson(Map<String, Object?> json) {
    var name = json['name'] as String;
    var parts = name.split('/');
    // projects/<p>/locations/<l>/repositories/<id>
    var id = parts.last;
    var location = parts.length >= 4 ? parts[parts.length - 3] : '';
    var ids = json['cleanupPolicyIds'];
    if (ids is List) {
      // [toJson] form.
      return ArtifactRegistryRepositoryInfo(
        name: name,
        id: id,
        location: location,
        format: json['format'] as String?,
        sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
        cleanupPolicyIds: ids.cast<String>(),
        cleanupPolicyDryRun: json['cleanupPolicyDryRun'] as bool? ?? false,
        firebaseCleanupDays: (json['firebaseCleanupDays'] as num?)?.toInt(),
      );
    }
    var policies =
        (json['cleanupPolicies'] as Map?)?.cast<String, Object?>() ??
        const <String, Object?>{};
    var firebasePolicy = (policies[firebaseCleanupPolicyId] as Map?)
        ?.cast<String, Object?>();
    var olderThan =
        (firebasePolicy?['condition'] as Map?)?['olderThan'] as String?;
    return ArtifactRegistryRepositoryInfo(
      name: name,
      id: id,
      location: location,
      format: json['format'] as String?,
      // An int64, sent as a string.
      sizeBytes: int.tryParse('${json['sizeBytes']}') ?? 0,
      cleanupPolicyIds: policies.keys.toList(),
      cleanupPolicyDryRun: json['cleanupPolicyDryRun'] == true,
      firebaseCleanupDays: _daysFromOlderThan(olderThan),
    );
  }

  /// Json form read back by [ArtifactRegistryRepositoryInfo.fromJson].
  Map<String, Object?> toJson() => {
    'name': name,
    'format': ?format,
    'sizeBytes': sizeBytes,
    'cleanupPolicyIds': cleanupPolicyIds,
    'cleanupPolicyDryRun': cleanupPolicyDryRun,
    'firebaseCleanupDays': ?firebaseCleanupDays,
  };

  /// True for the repository of the Cloud Functions images, `gcf-artifacts`.
  bool get isFunctionsRepository => id == _functionsRepositoryId;

  @override
  String toString() => '$location/$id $sizeBytes bytes';
}

/// Whole days of an `olderThan` duration (`86400s` is 1), as the Firebase
/// CLI reads it (`parseDaysFromPolicy`), null when it is not `<n>s`.
int? _daysFromOlderThan(String? olderThan) {
  var match = RegExp(r'^(\d+)s$').firstMatch(olderThan ?? '');
  if (match == null) {
    return null;
  }
  var seconds = int.tryParse(match.group(1)!);
  return seconds == null ? null : seconds ~/ _secondsInDay;
}

/// Why the Firebase CLI cleanup policy must not be set on [repository], null
/// when it can be.
///
/// Setting it turns `cleanupPolicyDryRun` off (as the CLI does), which would
/// start every other policy of a repository in dry run mode: refused rather
/// than a silent change.
String? firebaseCleanupPolicyRefusal(
  ArtifactRegistryRepositoryInfo repository,
) {
  if (repository.cleanupPolicyDryRun &&
      repository.cleanupPolicyIds.any((id) => id != firebaseCleanupPolicyId)) {
    return 'Other cleanup policies are in dry run: setting this policy would '
        'start them. Change it in the console.';
  }
  return null;
}

/// The body of the `repositories.patch` that sets the Firebase CLI cleanup
/// policy on the repository [repositoryJson] (an API answer), as the CLI's
/// `setCleanupPolicy` builds it: the policy `firebase-functions-cleanup`
/// (delete the images of any tag state older than [days] days) added or
/// replaced, the other policies kept, `cleanupPolicyDryRun` false, the
/// `firebase-functions-cleanup-opted-out` label removed and the other labels
/// kept.
///
/// [days] must be at least 1 (0 would delete every image).
Map<String, Object?> firebaseCleanupPolicyPatchBody(
  Map<String, Object?> repositoryJson, {
  int days = 1,
}) {
  if (days < 1) {
    throw ArgumentError.value(days, 'days', 'must be at least 1');
  }
  var labels = {...?(repositoryJson['labels'] as Map?)?.cast<String, Object?>()}
    ..remove(_firebaseCleanupOptOutLabel);
  return {
    'name': repositoryJson['name'],
    'cleanupPolicies': {
      ...?(repositoryJson['cleanupPolicies'] as Map?)?.cast<String, Object?>(),
      firebaseCleanupPolicyId: {
        'id': firebaseCleanupPolicyId,
        'condition': {
          'tagState': 'ANY',
          'olderThan': '${days * _secondsInDay}s',
        },
        'action': 'DELETE',
      },
    },
    'cleanupPolicyDryRun': false,
    'labels': labels,
  };
}

/// Artifact Registry repositories and their cleanup policy.
extension FirebaseManagerClientArtifactRegistryExt on FirebaseManagerClient {
  /// The Artifact Registry repositories of [projectId] in every location the
  /// service offers (about 45 locations, read 8 at a time), ordered by
  /// location then as listed.
  ///
  /// Null when the Artifact Registry API is not enabled (see
  /// [isGoogleServiceDisabled]), other errors are thrown.
  Future<List<ArtifactRegistryRepositoryInfo>?> getArtifactRegistryRepositories(
    String projectId,
  ) async {
    List<Map<String, Object?>> locations;
    try {
      locations = await listAll(
        '$_artifactRegistryUrl/projects/$projectId/locations',
        'locations',
      );
    } on FirebaseRestException catch (e) {
      if (isGoogleServiceDisabled(e)) {
        return null;
      }
      rethrow;
    }
    var pool = Pool(8);
    try {
      var perLocation = await Future.wait([
        for (var location in locations)
          pool.withResource(
            () => listAll(
              '$_artifactRegistryUrl/projects/$projectId/locations/'
                  '${Uri.encodeComponent(location['locationId'] as String)}/repositories',
              'repositories',
            ),
          ),
      ]);
      return [
        for (var repositories in perLocation)
          for (var repository in repositories)
            ArtifactRegistryRepositoryInfo.fromJson(repository),
      ];
    } finally {
      await pool.close();
    }
  }

  /// Sets the Firebase CLI cleanup policy on the repository
  /// [repositoryName] (`projects/<p>/locations/<l>/repositories/gcf-artifacts`,
  /// the Cloud Functions images repository): the images older than [days]
  /// days (1 by default, at least 1) are deleted from then on.
  ///
  /// Throws an [ArgumentError], before any request, for a name that is not
  /// that of a repository, for a repository whose id is not exactly
  /// `gcf-artifacts` (`my-gcf-artifacts` is refused too) and for a [days]
  /// below 1. Reads the repository first and throws a [StateError] holding
  /// [firebaseCleanupPolicyRefusal] when it refuses, before any write; else
  /// sends one `PATCH` with [firebaseCleanupPolicyPatchBody] and
  /// `updateMask=cleanupPolicies,cleanupPolicyDryRun,labels`. This is the
  /// only write of the usage api and it deletes images: callers ask first.
  Future<void> setFirebaseCleanupPolicy(
    String repositoryName, {
    int days = 1,
  }) async {
    var match = _repositoryNameRegExp.firstMatch(repositoryName);
    if (match == null) {
      throw ArgumentError.value(
        repositoryName,
        'repositoryName',
        'expected projects/<p>/locations/<l>/repositories/<id>',
      );
    }
    if (match.group(1) != _functionsRepositoryId) {
      throw ArgumentError.value(
        repositoryName,
        'repositoryName',
        'the cleanup policy is only set on a $_functionsRepositoryId '
            'repository (the Cloud Functions images), not on ${match.group(1)}',
      );
    }
    if (days < 1) {
      throw ArgumentError.value(days, 'days', 'must be at least 1');
    }
    var url = '$_artifactRegistryUrl/$repositoryName';
    var json = await sendJson('GET', url);
    var refusal = firebaseCleanupPolicyRefusal(
      ArtifactRegistryRepositoryInfo.fromJson(json),
    );
    if (refusal != null) {
      throw StateError(refusal);
    }
    await sendJson(
      'PATCH',
      '$url?updateMask=cleanupPolicies,cleanupPolicyDryRun,labels',
      body: firebaseCleanupPolicyPatchBody(json, days: days),
    );
  }
}
