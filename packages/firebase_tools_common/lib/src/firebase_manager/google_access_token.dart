import 'package:http/http.dart' as http;

/// Provides a Google OAuth2 access token for the Google REST APIs (Firebase
/// management, hosting, cloud monitoring).
///
/// The io implementations (Firebase CLI login, gcloud) are in
/// `firebase_manager_io.dart`, a web app supplies its own token with
/// [GoogleAccessTokenProvider.function].
abstract class GoogleAccessTokenProvider {
  /// A valid access token, refreshed when needed.
  Future<String> getAccessToken();

  /// Project billed for the calls (`x-goog-user-project` header), null when
  /// not needed.
  String? get quotaProjectId;

  /// Account description for display (email or credentials source).
  Future<String> getAccountDescription();

  /// Provider calling [getAccessToken] for each token, which should cache
  /// it.
  factory GoogleAccessTokenProvider.function(
    Future<String> Function() getAccessToken, {
    String description,
    String? quotaProjectId,
  }) = _GoogleAccessTokenProviderFunction;
}

class _GoogleAccessTokenProviderFunction implements GoogleAccessTokenProvider {
  final Future<String> Function() _getAccessToken;
  final String description;
  @override
  final String? quotaProjectId;

  _GoogleAccessTokenProviderFunction(
    this._getAccessToken, {
    this.description = 'access token',
    this.quotaProjectId,
  });

  @override
  Future<String> getAccessToken() => _getAccessToken();

  @override
  Future<String> getAccountDescription() async => description;
}

/// An http client authorizing each request with a token of [tokenProvider]
/// (`Authorization: Bearer`), for a library that takes a client rather than
/// a token: the Firebase REST apis as a user (`firebase login`, gcloud), no
/// service account.
///
/// The token is asked for each request, the provider caches and refreshes
/// it, so the client lasts as long as the login. The `x-goog-user-project`
/// header names [quotaProjectId], else the one of [tokenProvider], when not
/// set already: the project billed for the calls, which some apis want for
/// a user of the application default credentials or of gcloud.
///
/// ```dart
/// var client = GoogleAccessTokenClient(
///   googleAccessTokenProviderFromName('firebase'),
/// );
/// var app = firebaseRest.initializeAppWithClient(client, projectId: 'my-project');
/// ```
class GoogleAccessTokenClient extends http.BaseClient {
  /// Where the tokens come from.
  final GoogleAccessTokenProvider tokenProvider;

  /// The project billed for the calls, the one of [tokenProvider] when null.
  final String? quotaProjectId;

  final http.Client _inner;
  final bool _ownInner;

  /// Client sending through [client] (a new one, closed by [close], when
  /// null) with the tokens of [tokenProvider].
  GoogleAccessTokenClient(
    this.tokenProvider, {
    http.Client? client,
    this.quotaProjectId,
  }) : _inner = client ?? http.Client(),
       _ownInner = client == null;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    request.headers['Authorization'] =
        'Bearer ${await tokenProvider.getAccessToken()}';
    var quotaProjectId = this.quotaProjectId ?? tokenProvider.quotaProjectId;
    if (quotaProjectId != null &&
        !request.headers.containsKey(_quotaProjectHeader)) {
      request.headers[_quotaProjectHeader] = quotaProjectId;
    }
    return _inner.send(request);
  }

  /// Closes the client given to the constructor only when it made it.
  @override
  void close() {
    if (_ownInner) {
      _inner.close();
    }
  }
}

const _quotaProjectHeader = 'x-goog-user-project';

/// An access token and its expiration time.
class GoogleAccessToken {
  /// The token.
  final String token;

  /// Expiration time.
  final DateTime expiresAt;

  /// An access token and its expiration time.
  GoogleAccessToken(this.token, this.expiresAt);

  /// True if still valid for at least a minute.
  bool get isValid =>
      DateTime.now().add(const Duration(minutes: 1)).isBefore(expiresAt);
}
