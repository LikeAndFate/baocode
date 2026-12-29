import 'dart:async';

import 'package:bao_agent/bao_agent.dart' show ForeignBrief, SessionStore;

import '../../models/model_runtime.dart' show revokeCodexProxyGrant;
import '../claude_code/claude_code_transport.dart';
import 'kernel_plugin_manager.dart';
import 'kernel_plugin_manager_io.dart';
import 'plugin_claude_transport.dart';
import 'plugin_process.dart';

export 'plugin_claude_transport.dart'
    show
        RemoteMcpCallResult,
        RemoteMcpCallStart,
        RemotePermissionDecision,
        RemoteWorkspaceConfig,
        RemoteWorkspaceHostCallbacks;

/// Starts a desktop [PluginClaudeTransport] for [ClaudeLaunch.pluginId].
Future<ClaudeCodeTransport> startPlugin(ClaudeLaunch launch) async {
  final pluginId = launch.pluginId;
  if (pluginId == null || pluginId.isEmpty) {
    throw const ClaudeUnavailable('No plugin selected.');
  }
  return startPluginTransport(pluginId, launch);
}

/// Starts a [ClaudeCodeTransport] for [pluginId], either locally or on
/// [remoteHost] via `KernelPluginManager.remoteBridge`.
///
/// Desktop callers (and tests) may optionally pass [processOverride], [store],
/// or [brief] directly.
Future<ClaudeCodeTransport> startPluginTransport(
  String pluginId,
  ClaudeLaunch launch, {
  String? remoteHost,
  PluginProcess? processOverride,
  SessionStore? store,
  ForeignBrief? brief,
  RemoteWorkspaceConfig? remoteWorkspace,
  Future<Map<String, Object?>?> Function()? briefLoader,
  Future<List<Map<String, Object?>>> Function()? mcpServersLoader,
  FutureOr<void> Function(Map<String, Object?> settings)? onFlagSettingsChanged,
}) async {
  if (pluginId.isEmpty) {
    throw const ClaudeUnavailable('No plugin selected.');
  }
  final manager = KernelPluginManager.current;
  if (manager is! IoKernelPluginManager) {
    throw const ClaudeUnavailable('Plugins are only available on desktop.');
  }
  await manager.ready;
  final record = manager.findByKernelId(pluginId);
  if (record == null) {
    throw ClaudeUnavailable(
      'Plugin "$pluginId" is not installed.',
      detail: 'Install it in Plugins.',
    );
  }
  if (!record.enabled) {
    throw ClaudeUnavailable(
      '${record.manifest.label} is disabled.',
      detail: 'Enable it in Plugins.',
    );
  }
  final canonicalId = record.id;
  final isRemote = remoteHost != null && remoteHost.isNotEmpty;
  void revokeGrant() {
    if (launch.codexGrantId case final grantId? when grantId.isNotEmpty) {
      revokeCodexProxyGrant(grantId);
    }
  }

  PluginProcess? runningLocalProcess() {
    try {
      return manager.runningLocalProcessOf(canonicalId);
    } on NoSuchMethodError {
      return null;
    }
  }

  PluginProcess? verifiedProcess;
  if (launch.pluginProviderRoute != null) {
    if (isRemote) {
      revokeGrant();
      throw const ClaudeUnavailable(
        'Codex relay routing is only supported on local workspaces.',
      );
    }
    if (!record.isTrustedCodexRelay ||
        !record.manifest.supportsModelRouting('openai-responses')) {
      revokeGrant();
      throw ClaudeUnavailable(
        '${record.manifest.label} does not support local OpenAI Responses routing.',
      );
    }
    if (processOverride == null) {
      final confirmed = await manager.verifyModelRouting(
        canonicalId,
        'openai-responses',
      );
      if (!confirmed) {
        revokeGrant();
        throw ClaudeUnavailable(
          '${record.manifest.label} runtime did not confirm OpenAI Responses routing. Update or reload the Codex plugin.',
        );
      }
      verifiedProcess = runningLocalProcess();
    } else if (!processOverride.modelRouting.contains('openai-responses')) {
      revokeGrant();
      throw ClaudeUnavailable(
        '${record.manifest.label} runtime did not confirm OpenAI Responses routing.',
      );
    }
  }
  if (isRemote && processOverride == null) {
    final bridge = manager.remoteBridge;
    if (bridge == null) {
      throw const ClaudeUnavailable(
        'Remote plugins are not configured on this host.',
      );
    }
    final custom = await bridge.startTransport(remoteHost, canonicalId, launch);
    if (custom != null) return custom;
  }
  return PluginClaudeTransport.start(
    launch,
    pluginId: canonicalId,
    label: record.manifest.label,
    protocolMode: record.manifest.protocolMode,
    legacyKernelIds: record.manifest.legacyKernelIds,
    handoffDir: manager.handoffDir,
    store: store,
    brief: brief,
    remoteWorkspace: remoteWorkspace,
    briefLoader: briefLoader,
    mcpServersLoader: mcpServersLoader,
    onFlagSettingsChanged: onFlagSettingsChanged,
    isRemote: isRemote,
    createKernel: (context) {
      final current = manager.installedById(canonicalId);
      if (current == null) {
        if (launch.pluginProviderRoute != null) revokeGrant();
        throw ClaudeUnavailable('Plugin "$pluginId" is not installed.');
      }
      if (!current.enabled) {
        if (launch.pluginProviderRoute != null) revokeGrant();
        throw ClaudeUnavailable(
          '${current.manifest.label} is disabled.',
          detail: 'Enable it in Plugins.',
        );
      }
      if (launch.pluginProviderRoute != null) {
        if (isRemote ||
            !current.isTrustedCodexRelay ||
            !current.manifest.supportsModelRouting('openai-responses')) {
          revokeGrant();
          throw ClaudeUnavailable(
            '${current.manifest.label} is no longer trusted for local OpenAI Responses routing.',
          );
        }
        final boundProcess = processOverride ?? verifiedProcess;
        if (processOverride != null &&
            !processOverride.modelRouting.contains('openai-responses')) {
          revokeGrant();
          throw ClaudeUnavailable(
            '${current.manifest.label} runtime no longer confirms OpenAI Responses routing.',
          );
        }
        if (processOverride == null && verifiedProcess != null) {
          final liveProcess = runningLocalProcess();
          if (!identical(liveProcess, verifiedProcess) ||
              !verifiedProcess.modelRouting.contains('openai-responses')) {
            revokeGrant();
            throw ClaudeUnavailable(
              '${current.manifest.label} runtime changed before session creation; restart to re-verify routing.',
            );
          }
        }
        final session = manager.createSession(
          canonicalId,
          context,
          process: boundProcess,
          remoteHost: null,
        );
        if (session == null) {
          revokeGrant();
          throw ClaudeUnavailable('Plugin "$pluginId" is not installed.');
        }
        return session;
      }
      final session = manager.createSession(
        canonicalId,
        context,
        process: processOverride,
        remoteHost: isRemote ? remoteHost : null,
      );
      if (session == null) {
        throw ClaudeUnavailable('Plugin "$pluginId" is not installed.');
      }
      return session;
    },
    onModelsChanged: (models, efforts, {contexts = const {}, fast = const {}}) {
      manager.recordPluginModels(
        canonicalId,
        models,
        efforts: efforts,
        contexts: contexts,
        fast: fast,
        host: isRemote ? remoteHost : null,
      );
    },
  );
}
