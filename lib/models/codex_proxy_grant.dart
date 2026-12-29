/// A revocable, per-session authorization grant allowing a local trusted
/// Codex CLI plugin session to call `POST /codex/v1/responses` (and
/// `/codex/v1/responses/compact`) on `ModelProxy` for a single configured
/// [providerId].
class CodexProxyGrant {
  const CodexProxyGrant({
    required this.id,
    required this.baseUrl,
    required this.token,
    required this.providerId,
    required this.providerBaseUrl,
    this.providerEndpointUrl,
    this.noProxy,
  });

  final String id;
  final String baseUrl;
  final String token;
  final String providerId;
  final String providerBaseUrl;
  final String? providerEndpointUrl;
  final String? noProxy;
}
