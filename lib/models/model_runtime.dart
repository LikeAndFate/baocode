// What the providers need of the machine: asking an upstream for its
// models, the local proxy, and the environment a session on a provider
// starts with. None of it on the web.

import '../usage/usage_record.dart' show UsageClass;
import 'codex/codex_service.dart';
import 'codex_proxy_grant.dart';
import 'image_api.dart';
import 'model_provider.dart';
import 'model_runtime_stub.dart'
    if (dart.library.io) 'model_runtime_io.dart'
    as platform;
import 'upstream.dart';

export 'codex_proxy_grant.dart' show CodexProxyGrant;

/// [provider]'s models, as it lists them (`GET /v1/models`), asked with
/// [key]. Throws [UpstreamException].
Future<List<RemoteModel>> listUpstreamModels(
  ModelProvider provider,
  String? key,
) => platform.listUpstreamModels(provider, key);

/// The environment (Claude Code's `--settings` `env`) for a session on
/// [provider] that asks for [model] ([requestedModel]): the proxy started
/// for it, if it needs one, and its key read.
Future<Map<String, String>> providerLaunchEnvironment(
  ModelProvider provider,
  String model,
) => platform.providerLaunchEnvironment(provider, model);

/// [request]'s pictures, made by [model] (an image model) of [provider]:
/// the bytes of each (fetched where it answered with a link). Throws
/// [UpstreamException].
Future<List<GeneratedImage>> generateImages(
  ModelProvider provider,
  ProviderModel model,
  ImageRequest request, {
  String? session,
  void Function(ProviderAccount account)? onAccount,
}) => platform.generateImages(
  provider,
  model,
  request,
  session: session,
  onAccount: onAccount,
);

/// The ChatGPT (Codex) providers' accounts: signing in, their quota.
CodexService get codexService => platform.codexService;

/// Opens a revocable, per-session Codex Responses proxy grant for [provider].
Future<CodexProxyGrant> openCodexProxyGrant(
  ModelProvider provider, {
  String? sessionId,
  String? parentSessionId,
  String? workerId,
  String? workerName,
  UsageClass purpose = UsageClass.main,
}) => platform.openCodexProxyGrant(
  provider,
  sessionId: sessionId,
  parentSessionId: parentSessionId,
  workerId: workerId,
  workerName: workerName,
  purpose: purpose,
);

/// Revokes an active [CodexProxyGrant].
void revokeCodexProxyGrant(String grantId) =>
    platform.revokeCodexProxyGrant(grantId);

/// Updates session attribution on an active [CodexProxyGrant].
bool updateCodexProxyGrantSession(
  String grantId, {
  String? sessionId,
  String? parentSessionId,
  String? workerId,
  String? workerName,
}) => platform.updateCodexProxyGrantSession(
  grantId,
  sessionId: sessionId,
  parentSessionId: parentSessionId,
  workerId: workerId,
  workerName: workerName,
);

/// Stops the local proxy, as the app quits.
Future<void> stopModelProxy() => platform.stopModelProxy();

class UpstreamException implements Exception {
  const UpstreamException(this.message);

  final String message;

  @override
  String toString() => message;
}
