import '../usage/usage_record.dart' show UsageClass;
import 'codex/codex_service.dart';
import 'image_api.dart';
import 'model_provider.dart';
import 'model_runtime.dart';
import 'upstream.dart';

Future<List<RemoteModel>> listUpstreamModels(
  ModelProvider provider,
  String? key,
) async => throw const UpstreamException('Not available on the web.');

Future<Map<String, String>> providerLaunchEnvironment(
  ModelProvider provider,
  String model,
) async => throw const UpstreamException('Not available on the web.');

Future<List<GeneratedImage>> generateImages(
  ModelProvider provider,
  ProviderModel model,
  ImageRequest request, {
  String? session,
  void Function(ProviderAccount account)? onAccount,
}) async => throw const UpstreamException('Not available on the web.');

Future<CodexProxyGrant> openCodexProxyGrant(
  ModelProvider provider, {
  String? sessionId,
  String? parentSessionId,
  String? workerId,
  String? workerName,
  UsageClass purpose = UsageClass.main,
}) async => throw const UpstreamException('Not available on the web.');

void revokeCodexProxyGrant(String grantId) {}

bool updateCodexProxyGrantSession(
  String grantId, {
  String? sessionId,
  String? parentSessionId,
  String? workerId,
  String? workerName,
}) => false;

Future<void> stopModelProxy() async {}

final CodexService codexService = CodexUnavailable();
