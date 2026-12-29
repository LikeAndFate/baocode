import 'dart:async';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show SessionStore;
import 'package:baocode/chat/chat_models.dart' show AssistantTextItem;
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart'
    show IoKernelPluginManager;
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/kernel/plugins/plugin_kernel.dart';
import 'package:baocode/kernel/plugins/plugin_process.dart';
import 'package:baocode/kernel/plugins/plugin_transport_factory_io.dart'
    show startPluginTransport;
import 'package:baocode/l10n/app_localizations_en.dart';
import 'package:baocode/link/link_quota.dart';
import 'package:baocode/models/auxiliary_model_menu.dart';
import 'package:baocode/models/codex/codex_service.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/orchestrator/orchestrator_host.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePluginManager extends KernelPluginManager {
  _FakePluginManager(this._installed, {this.cached = const {}});

  final List<InstalledPluginRecord> _installed;
  final Map<String, List<KernelOption>> cached;

  @override
  List<InstalledPluginRecord> get installed => _installed;

  @override
  List<CatalogEntry> get catalog => const [];

  @override
  Map<String, PluginCliProbe> get cliProbes => const {};

  @override
  bool get initialized => true;

  @override
  BunRuntime get bun => throw UnimplementedError();

  @override
  List<KernelOption> cachedModelsOf(String pluginId, {String? host}) =>
      cached[pluginId] ?? const [];

  @override
  String? installDirOf(String id) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

InstalledPluginRecord _trustedCodexPlugin({bool enabled = true}) =>
    InstalledPluginRecord(
      id: 'codex',
      name: '@baocode/kernel-codex',
      version: '0.2.11',
      source: 'bundled:codex',
      enabled: enabled,
      installedAt: DateTime(2026),
      manifest: const KernelPluginManifest(
        id: 'codex',
        name: '@baocode/kernel-codex',
        version: '0.2.11',
        label: 'Codex',
        description: 'OpenAI Codex CLI',
        entry: './src/index.ts',
        apiVersion: 2,
        capabilities: {
          KernelCapability.model,
          KernelCapability.effort,
          KernelCapability.contextSize,
          KernelCapability.fast,
          KernelCapability.accounts,
          KernelCapability.quota,
          KernelCapability.auxiliary,
        },
        supportsRemote: true,
        modelRouting: ['openai-responses'],
      ),
    );

class _StubTransport implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final List<Map<String, Object?>> sent = [];
  bool closed = false;

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<void> get exited => _out.done;

  @override
  void write(Map<String, Object?> message) {
    sent.add(message);
    if (message['type'] == 'control_request') {
      final id = message['request_id'];
      final req = message['request'] as Map<String, Object?>;
      final sub = req['subtype'];
      if (sub == 'initialize') {
        _out.add({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': id,
            'response': {
              'commands': const <Object?>[],
              'models': const <Object?>[],
            },
          },
        });
      } else {
        _out.add({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': id,
            'response': const <String, Object?>{},
          },
        });
      }
    }
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    _out.close();
  }
}

class _FakeSessionKernel with KernelEventSource implements AgentKernel {
  _FakeSessionKernel(this.descriptor, {this.initialSessionId});

  @override
  final KernelDescriptor descriptor;

  String? initialSessionId;
  bool disposed = false;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => initialSessionId;

  @override
  Future<void> get stopped => Future.value();

  @override
  void prepare() {}

  @override
  void send(KernelTurn turn) {
    emit(TurnStarted(nextSeq, turn.id));
    emit(
      ItemCompleted(
        nextSeq,
        't-${turn.id}',
        item: const AssistantTextItem('ok'),
      ),
    );
    emit(TurnEnded(nextSeq, turn.id));
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void release() {}

  @override
  void dispose() {
    disposed = true;
    closeEvents();
  }
}

void main() {
  late KernelPluginManager? savedManager;
  late ModelProviders savedProviders;

  setUp(() {
    savedManager = KernelPluginManager.current;
    savedProviders = ModelProviders.current;
  });

  tearDown(() {
    KernelPluginManager.current = savedManager;
    ModelProviders.current = savedProviders;
  });

  group('ModelProviders Codex relay resolution & per-CLI defaults', () {
    test('resolveCodexRelayModel enforces exact enabled Responses chat models without roles.main fallback', () {
      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'relay',
            name: 'Shared Relay',
            baseUrl: 'https://relay.example/v1',
            protocol: ProviderProtocol.openaiResponses,
            roles: ProviderRoles(main: 'gpt-5.4'),
            models: [
              ProviderModel(id: 'gpt-5.4'),
              ProviderModel(id: 'gpt-5.4-mini'),
              ProviderModel(id: 'off-model', enabled: false),
              ProviderModel(id: 'gpt-image-2'),
              ProviderModel(
                id: 'claude-sonnet',
                protocol: ProviderProtocol.anthropic,
              ),
            ],
          ),
          ModelProvider(
            id: 'mixed',
            name: 'Mixed Relay',
            baseUrl: 'https://mixed.example',
            protocol: ProviderProtocol.anthropic,
            models: [
              ProviderModel(id: 'claude-opus'),
              ProviderModel(
                id: 'gpt-5.4',
                protocol: ProviderProtocol.openaiResponses,
              ),
            ],
          ),
          ModelProvider(
            id: 'chatgpt',
            name: 'ChatGPT',
            baseUrl: '',
            protocol: ProviderProtocol.codex,
            models: [ProviderModel(id: 'gpt-5.4')],
          ),
        ],
      );

      expect(providers.resolveCodexRelayModel('relay', 'gpt-5.4')?.model.id, 'gpt-5.4');
      expect(providers.resolveCodexRelayModel('relay', 'missing'), isNull);
      expect(providers.resolveCodexRelayModel('relay', 'off-model'), isNull);
      expect(providers.resolveCodexRelayModel('relay', 'gpt-image-2'), isNull);
      expect(providers.resolveCodexRelayModel('relay', 'claude-sonnet'), isNull);
      expect(providers.resolveCodexRelayModel('mixed', 'gpt-5.4')?.model.id, 'gpt-5.4');
      expect(providers.resolveCodexRelayModel('mixed', 'claude-opus'), isNull);
      expect(providers.resolveCodexRelayModel('chatgpt', 'gpt-5.4'), isNull);
      expect(
        providers.codexRelayProviders.map((p) => p.id).toList(),
        ['relay', 'mixed'],
      );
    });

    test('per-CLI defaults stay compatible with legacy models.default and clean up removed providers', () async {
      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'relay',
            name: 'Shared Relay',
            baseUrl: 'https://relay.example/v1',
            protocol: ProviderProtocol.openaiResponses,
            models: [
              ProviderModel(id: 'gpt-5.4'),
              ProviderModel(id: 'gpt-5.4-mini'),
            ],
          ),
        ],
      );

      // Legacy models.default works when no per-CLI setting is written yet.
      await providers.setDefaultModel(modelRef('relay', 'gpt-5.4'));
      expect(providers.defaultCli, builtinProviderId);
      expect(
        providers.defaultModelForCli(builtinProviderId),
        modelRef('relay', 'gpt-5.4'),
      );

      // Independent defaults for Claude Code and Codex.
      await providers.setDefaultCli('codex');
      await providers.setDefaultModelForCli(
        'codex',
        pluginRoutedModelRef('codex', 'relay', 'gpt-5.4-mini'),
      );
      expect(providers.defaultCli, 'codex');
      expect(
        providers.defaultModelForCli(builtinProviderId),
        modelRef('relay', 'gpt-5.4'),
      );
      expect(
        providers.defaultModelForCli('codex'),
        pluginRoutedModelRef('codex', 'relay', 'gpt-5.4-mini'),
      );

      // Removing provider clears both Claude and Codex routed defaults.
      await providers.remove('relay');
      expect(providers.defaultModelForCli(builtinProviderId), isNull);
      expect(providers.defaultModelForCli('codex'), isNull);
    });
  });

  group('ClaudeCodeKernel Codex relay options, switching, and strict errors', () {
    test('exposes Responses relay models in Codex rail, hot-switches within same relay, and restarts across routes', () async {
      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'relay-a',
            name: 'Relay A',
            baseUrl: 'https://a.example/v1',
            protocol: ProviderProtocol.openaiResponses,
            models: [
              ProviderModel(id: 'gpt-5.4'),
              ProviderModel(id: 'gpt-5.4-mini'),
            ],
          ),
          ModelProvider(
            id: 'relay-b',
            name: 'Relay B',
            baseUrl: 'https://b.example/v1',
            protocol: ProviderProtocol.openaiResponses,
            models: [ProviderModel(id: 'gpt-5.4')],
          ),
        ],
      );
      ModelProviders.current = providers;
      KernelPluginManager.current = _FakePluginManager(
        [_trustedCodexPlugin()],
        cached: {
          'codex': const [
            KernelOption('gpt-5.4', 'GPT-5.4', Icons.hub_outlined, ''),
          ],
        },
      );

      final launches = <ClaudeLaunch>[];
      final stubs = <_StubTransport>[];
      final claudeDescriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt_rounded,
        description: '',
        create: (_) => throw UnimplementedError(),
      );
      final kernel = ClaudeCodeKernel(
        claudeDescriptor,
        KernelContext(
          cwd: '/tmp/local-project',
          settings: {
            'model': pluginRoutedModelRef('codex', 'relay-a', 'gpt-5.4'),
          },
        ),
        providers: providers,
        start: (launch) async {
          launches.add(launch);
          final next = _StubTransport();
          stubs.add(next);
          return next;
        },
      );
      addTearDown(kernel.dispose);

      final ids = kernel.model.options.map((o) => o.id).toList();
      expect(ids, contains(pluginModelRef('codex', 'gpt-5.4')));
      expect(
        ids,
        contains(pluginRoutedModelRef('codex', 'relay-a', 'gpt-5.4')),
      );
      expect(
        ids,
        contains(pluginRoutedModelRef('codex', 'relay-a', 'gpt-5.4-mini')),
      );
      expect(
        ids,
        contains(pluginRoutedModelRef('codex', 'relay-b', 'gpt-5.4')),
      );

      kernel.prepare();
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (kernel.health.status != KernelHealthStatus.ready &&
          kernel.health.status != KernelHealthStatus.failed &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        kernel.health.status,
        KernelHealthStatus.ready,
        reason: '${kernel.health.message} / ${kernel.health.detail}',
      );
      expect(launches, hasLength(1));
      expect(launches.single.pluginId, 'codex');
      expect(launches.single.model, 'gpt-5.4');
      expect(launches.single.pluginRouteKey, 'provider:relay-a');
      expect(launches.single.pluginProviderRoute?['providerId'], 'relay-a');
      expect(launches.single.codexGrantId, isNotNull);

      // Switching within the same relay sends raw model id without restart.
      kernel.model.select(
        pluginRoutedModelRef('codex', 'relay-a', 'gpt-5.4-mini'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(launches, hasLength(1));
      final setModel = stubs.first.sent.lastWhere(
        (m) =>
            m['type'] == 'control_request' &&
            (m['request'] as Map)['subtype'] == 'set_model',
      );
      expect((setModel['request'] as Map)['model'], 'gpt-5.4-mini');

      // Switching to another relay triggers restart (before conversation starts).
      kernel.model.select(pluginRoutedModelRef('codex', 'relay-b', 'gpt-5.4'));
      final deadline2 = DateTime.now().add(const Duration(seconds: 3));
      while ((launches.length < 2 ||
              kernel.health.status != KernelHealthStatus.ready) &&
          kernel.health.status != KernelHealthStatus.failed &&
          DateTime.now().isBefore(deadline2)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(launches, hasLength(2));
      expect(launches.last.pluginRouteKey, 'provider:relay-b');
      expect(launches.last.pluginProviderRoute?['providerId'], 'relay-b');
    });

    test('fails explicitly instead of falling back when routed Codex model is unavailable or remote', () async {
      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'relay-a',
            name: 'Relay A',
            baseUrl: 'https://a.example/v1',
            protocol: ProviderProtocol.openaiResponses,
            models: [ProviderModel(id: 'gpt-5.4')],
          ),
        ],
      );
      ModelProviders.current = providers;
      KernelPluginManager.current = _FakePluginManager([_trustedCodexPlugin()]);

      var started = false;
      final claudeDescriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt_rounded,
        description: '',
        create: (_) => throw UnimplementedError(),
      );
      final remoteKernel = ClaudeCodeKernel(
        claudeDescriptor,
        KernelContext(
          cwd: 'ssh://devbox/home/user/app',
          settings: {
            'model': pluginRoutedModelRef('codex', 'relay-a', 'gpt-5.4'),
          },
        ),
        providers: providers,
        start: (_) async {
          started = true;
          return _StubTransport();
        },
      );
      addTearDown(remoteKernel.dispose);

      remoteKernel.prepare();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(started, isFalse);
      expect(remoteKernel.health.status, KernelHealthStatus.failed);
      expect(remoteKernel.health.message, contains('local workspaces'));
    });
  });

  group('PluginClaudeTransport sync marker routeKey isolation', () {
    test('reuses remote thread only when routeKey matches and clears on route change', () async {
      final dir = Directory.systemTemp.createTempSync('baocode-route-sync-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final sessionFile = '${dir.path}/session.jsonl';
      final store = SessionStore(
        sessionId: 'shared-1',
        cwd: dir.path,
        file: sessionFile,
      );
      store.note({
        'type': PluginClaudeTransport.syncType,
        'kernelId': 'codex',
        'remoteSessionId': 'oauth-thread-1',
        'syncedUuid': 'u-1',
      });

      final descriptor = KernelDescriptor(
        id: 'codex',
        label: 'Codex',
        icon: Icons.hub_outlined,
        description: 'Codex',
        create: (_) => throw UnimplementedError(),
      );

      // 1. Native account launch (routeKey == null) reuses legacy marker without routeKey.
      SessionRecord? resumeForOauth;
      final oauthTransport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: dir.path, resume: 'shared-1', pluginId: 'codex'),
        pluginId: 'codex',
        label: 'Codex',
        store: store,
        createKernel: (ctx) {
          resumeForOauth = ctx.resume;
          return _FakeSessionKernel(descriptor, initialSessionId: 'oauth-thread-1');
        },
      );
      oauthTransport.write({
        'type': 'control_request',
        'request_id': 'r1',
        'request': {'subtype': 'initialize'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      oauthTransport.write({
        'type': 'user',
        'message': {'role': 'user', 'content': 'ping'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(resumeForOauth?.id, 'oauth-thread-1');
      oauthTransport.close();

      // 2. Switching to relay-a (routeKey == 'provider:relay-a') must NOT reuse oauth-thread-1.
      SessionRecord? resumeForRelayA;
      final relayATransport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: dir.path,
          resume: 'shared-1',
          pluginId: 'codex',
          pluginRouteKey: 'provider:relay-a',
        ),
        pluginId: 'codex',
        label: 'Codex',
        store: store,
        createKernel: (ctx) {
          resumeForRelayA = ctx.resume;
          return _FakeSessionKernel(descriptor, initialSessionId: 'relay-a-thread-1');
        },
      );
      relayATransport.write({
        'type': 'control_request',
        'request_id': 'r2',
        'request': {'subtype': 'initialize'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      relayATransport.write({
        'type': 'user',
        'message': {'role': 'user', 'content': 'ping relay'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(resumeForRelayA, isNull);
      relayATransport.close();

      // 3. Reopening on the same relay-a reuses relay-a-thread-1, while relay-b starts fresh.
      SessionRecord? resumeForRelayAAgain;
      final relayA2 = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: dir.path,
          resume: 'shared-1',
          pluginId: 'codex',
          pluginRouteKey: 'provider:relay-a',
        ),
        pluginId: 'codex',
        label: 'Codex',
        store: store,
        createKernel: (ctx) {
          resumeForRelayAAgain = ctx.resume;
          return _FakeSessionKernel(descriptor, initialSessionId: 'relay-a-thread-1');
        },
      );
      relayA2.write({
        'type': 'control_request',
        'request_id': 'r3',
        'request': {'subtype': 'initialize'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      relayA2.write({
        'type': 'user',
        'message': {'role': 'user', 'content': 'again'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(resumeForRelayAAgain?.id, 'relay-a-thread-1');
      relayA2.close();
    });
  });

  group('LinkQuota hides OAuth quota for Codex relay models', () {
    test('returns null quota for routed Codex model while keeping native Codex account quota', () {
      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'relay',
            name: 'Relay',
            baseUrl: 'https://relay.example/v1',
            protocol: ProviderProtocol.openaiResponses,
            models: [ProviderModel(id: 'gpt-5.4')],
          ),
        ],
      );
      final manager = _FakePluginManager([_trustedCodexPlugin()]);
      final linkQuota = LinkQuota(
        providers: providers,
        codex: CodexUnavailable(),
        plugins: () => manager,
      );

      final routedKernel = _FakeModelKernel(
        pluginRoutedModelRef('codex', 'relay', 'gpt-5.4'),
      );
      final session = ChatSession(
        kernel: KernelDescriptor(
          id: 'claude-code',
          label: 'Claude Code',
          icon: Icons.bolt_rounded,
          description: '',
          create: (_) => routedKernel,
        ),
        kernels: const [],
        kernelContext: const KernelContext(cwd: '/tmp'),
      );
      addTearDown(session.dispose);

      expect(linkQuota.of(session), isNull);
    });
  });

  group('Codex relay audit regressions', () {
    test('disabled Codex fails explicitly without falling back to Claude or normal upstream', () async {
      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'shared',
            name: 'Shared Relay',
            baseUrl: 'https://relay.example/v1',
            protocol: ProviderProtocol.openaiResponses,
            models: [ProviderModel(id: 'gpt-5.4')],
          ),
        ],
      );
      ModelProviders.current = providers;
      KernelPluginManager.current = _FakePluginManager([
        _trustedCodexPlugin(enabled: false),
      ]);

      final launches = <ClaudeLaunch>[];
      final desc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt_rounded,
        description: '',
        create: (_) => throw UnimplementedError(),
      );
      final kernel = ClaudeCodeKernel(
        desc,
        KernelContext(
          cwd: '/tmp/local-project',
          settings: {
            'model': pluginRoutedModelRef('codex', 'shared', 'gpt-5.4'),
          },
        ),
        providers: providers,
        start: (launch) async {
          launches.add(launch);
          return _StubTransport();
        },
      );
      addTearDown(kernel.dispose);

      kernel.prepare();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(launches, isEmpty);
      expect(kernel.health.status, KernelHealthStatus.failed);
    });

    test('empty native Codex catalog keeps @plugin:codex/default in chat picker and auxiliary menu', () {
      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'shared',
            name: 'Shared Relay',
            baseUrl: 'https://relay.example/v1',
            protocol: ProviderProtocol.openaiResponses,
            models: [ProviderModel(id: 'gpt-5.4')],
          ),
        ],
      );
      ModelProviders.current = providers;
      KernelPluginManager.current = _FakePluginManager([_trustedCodexPlugin()]);

      final desc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt_rounded,
        description: '',
        create: (_) => throw UnimplementedError(),
      );
      final kernel = ClaudeCodeKernel(
        desc,
        KernelContext(
          cwd: '/tmp/local-project',
          settings: {
            'model': pluginRoutedModelRef('codex', 'shared', 'gpt-5.4'),
          },
        ),
        providers: providers,
        start: (_) async => _StubTransport(),
      );
      addTearDown(kernel.dispose);

      expect(
        kernel.model.options.map((o) => o.id),
        contains(pluginModelRef('codex')),
      );

      final entries = auxiliaryModelEntries(
        AppLocalizationsEn(),
        providers,
        current: pluginRoutedModelRef('codex', 'shared', 'gpt-5.4'),
        onPick: (_) {},
      );
      final codexEntry = entries.whereType<dynamic>().firstWhere(
        (e) => e.runtimeType.toString() == 'IdeMenuAction' && e.label == 'Codex',
      );
      final submenuLabels = [
        for (final item in (codexEntry.submenu as List))
          if (item.runtimeType.toString() == 'IdeMenuAction') item.label,
      ];
      expect(submenuLabels, contains(AppLocalizationsEn().modelPickerDefaultModel));
      expect(submenuLabels, contains('Shared Relay'));
    });

    test('orchestrator resolveModelSelection never replaces a missing explicit Codex relay with an account model', () {
      final picked = WorkspaceOrchestratorHost.resolveModelSelection(
        const [
          KernelOption('@plugin:codex/gpt-5.4', 'GPT-5.4', Icons.hub_outlined, ''),
        ],
        agentId: 'codex',
        modelId: pluginRoutedModelRef('codex', 'shared', 'gpt-5.4'),
        sessionKernelId: 'claude-code',
      );
      expect(picked, isNull);
    });

    test('editing another CLI default preserves legacy inferred defaultCli', () async {
      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'shared',
            name: 'Shared Relay',
            baseUrl: 'https://relay.example/v1',
            protocol: ProviderProtocol.openaiResponses,
            models: [ProviderModel(id: 'gpt-5.4')],
          ),
        ],
      );
      await providers.setDefaultModel(modelRef('shared', 'gpt-5.4'));
      expect(providers.defaultCli, builtinProviderId);
      await providers.setDefaultModelForCli(
        'codex',
        pluginRoutedModelRef('codex', 'shared', 'gpt-5.4'),
      );
      expect(providers.defaultCli, builtinProviderId);
      expect(
        providers.defaultModelForCli(builtinProviderId),
        modelRef('shared', 'gpt-5.4'),
      );
    });

    test('workspace isolates explicit Claude default, remote cwd override, and removed relay history', () async {
      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'shared',
            name: 'Shared Relay',
            baseUrl: 'https://relay.example/v1',
            protocol: ProviderProtocol.openaiResponses,
            models: [ProviderModel(id: 'gpt-5.4')],
          ),
        ],
      );
      ModelProviders.current = providers;
      KernelPluginManager.current = _FakePluginManager([_trustedCodexPlugin()]);

      final route = pluginRoutedModelRef('codex', 'shared', 'gpt-5.4');
      final native = pluginModelRef('codex', 'gpt-5.4');
      final desc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt_rounded,
        description: '',
        create: (ctx) => _FakeModelKernel(ctx.settings['model'] ?? 'default'),
      );

      // 1. Local explicit Claude default without Claude history overrides prior Codex selection.
      await providers.setDefaultCli(builtinProviderId);
      final localW = Workspace(
        kernels: [desc],
        preferences: MemoryPreferenceStore({'settings': {'model': native}}),
      );
      addTearDown(localW.dispose);
      await localW.load();
      final localThread = localW.startAgent(const Project('test', '/tmp'), kernel: desc);
      expect(
        parsePluginModelRef(localThread.session.kernelContext.settings['model']),
        isNull,
      );

      // 2. Remote explicit Claude default without Claude history overrides prior remote Codex selection.
      final remoteW = Workspace(
        kernels: [desc],
        preferences: MemoryPreferenceStore({'hostModels': {'testhost': native}}),
      );
      addTearDown(remoteW.dispose);
      await remoteW.load();
      final remoteThread = remoteW.startAgent(
        const Project('test', 'ssh://testhost/tmp'),
        kernel: desc,
      );
      expect(
        parsePluginModelRef(remoteThread.session.kernelContext.settings['model']),
        isNull,
      );

      // 3. Local project with remote SSH cwd never inherits local Codex relay default.
      await providers.setDefaultCli('codex');
      await providers.setDefaultModelForCli('codex', route);
      final mixedW = Workspace(kernels: [desc]);
      addTearDown(mixedW.dispose);
      final sshThread = mixedW.startAgent(
        const Project('test', '/tmp'),
        kernel: desc,
        cwd: 'ssh://testhost/tmp',
      );
      expect(sshThread.session.kernelContext.settings['model'], isNot(route));

      // 4. Removing provider stops stale _cliModels entry from being selected.
      await providers.setDefaultModelForCli('codex', null);
      final staleW = Workspace(
        kernels: [desc],
        preferences: MemoryPreferenceStore({'cliModels': {'codex': route}}),
      );
      addTearDown(staleW.dispose);
      await staleW.load();
      expect(staleW.newAgentModel, route);
      await providers.remove('shared');
      expect(staleW.newAgentModel, isNot(route));
    });

    test('PluginKernel.selectModel issues exactly one session/select RPC', () async {
      final proc = _SingleSelectProcess();
      final desc = KernelDescriptor(
        id: 'codex',
        label: 'Codex',
        icon: Icons.hub_outlined,
        description: '',
        create: (_) => throw UnimplementedError(),
      );
      final plugin = PluginKernel(
        descriptor: desc,
        context: const KernelContext(cwd: '/tmp', settings: {'model': 'gpt-5.4'}),
        process: proc,
      );
      addTearDown(plugin.dispose);
      expect(await plugin.ensureCreated(), isTrue);
      await plugin.selectModel('gpt-5.4-mini');
      expect(proc.selectCount, 1);
    });

    test('same-relay switch blocks outgoing user turn until set_model ACK and aborts on refusal', () async {
      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'shared',
            name: 'Shared Relay',
            baseUrl: 'https://relay.example/v1',
            protocol: ProviderProtocol.openaiResponses,
            models: [
              ProviderModel(id: 'gpt-5.4'),
              ProviderModel(id: 'gpt-5.4-mini'),
            ],
          ),
        ],
      );
      ModelProviders.current = providers;
      KernelPluginManager.current = _FakePluginManager([_trustedCodexPlugin()]);

      final stub = _GatedSetModelTransport();
      final desc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt_rounded,
        description: '',
        create: (_) => throw UnimplementedError(),
      );
      final kernel = ClaudeCodeKernel(
        desc,
        KernelContext(
          cwd: '/tmp/local-project',
          settings: {
            'model': pluginRoutedModelRef('codex', 'shared', 'gpt-5.4'),
          },
        ),
        providers: providers,
        start: (_) async => stub,
      );
      addTearDown(kernel.dispose);

      kernel.prepare();
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (kernel.health.status != KernelHealthStatus.ready &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(kernel.health.status, KernelHealthStatus.ready);

      // Switch within same relay while holding set_model ACK.
      kernel.model.select(pluginRoutedModelRef('codex', 'shared', 'gpt-5.4-mini'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(stub.pendingSetModelId, isNotNull);

      // Sending a message must wait for set_model ACK.
      kernel.send(const KernelTurn(id: 'turn-1', text: 'hello'));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(stub.sent.where((m) => m['type'] == 'user'), isEmpty);

      // Refusing set_model must abort the turn with 0 user messages sent.
      stub.rejectPendingSetModel('model rejected');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(stub.sent.where((m) => m['type'] == 'user'), isEmpty);
    });

    test('relay session refreshUsage does not read or refresh native OAuth quota', () async {
      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'shared',
            name: 'Shared Relay',
            baseUrl: 'https://relay.example/v1',
            protocol: ProviderProtocol.openaiResponses,
            models: [ProviderModel(id: 'gpt-5.4')],
          ),
        ],
      );
      ModelProviders.current = providers;
      final quotaManager = _QuotaSpyPluginManager([_trustedCodexPlugin()]);
      KernelPluginManager.current = quotaManager;

      final desc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt_rounded,
        description: '',
        create: (_) => throw UnimplementedError(),
      );
      final kernel = ClaudeCodeKernel(
        desc,
        KernelContext(
          cwd: '/tmp/local-project',
          settings: {
            'model': pluginRoutedModelRef('codex', 'shared', 'gpt-5.4'),
          },
        ),
        providers: providers,
        start: (_) async => _StubTransport(),
      );
      addTearDown(kernel.dispose);

      await kernel.refreshUsage(force: true);
      expect(quotaManager.refreshCalls, 0);
      expect(kernel.usageAccount, isNull);
      expect(kernel.accountLimits, isEmpty);
    });

    test('non-Codex plugin native model starting with @vendor/ launches natively', () async {
      final providers = ModelProviders.memory();
      ModelProviders.current = providers;
      final plugin = InstalledPluginRecord(
        id: 'fixture',
        name: 'fixture',
        version: '1.0.0',
        source: 'fixture',
        enabled: true,
        installedAt: DateTime(2026),
        manifest: const KernelPluginManifest(
          id: 'fixture',
          name: 'fixture',
          version: '1.0.0',
          label: 'Fixture',
          description: '',
          entry: './src/index.ts',
          capabilities: {KernelCapability.model},
        ),
      );
      KernelPluginManager.current = _FakePluginManager(
        [plugin],
        cached: {
          'fixture': const [
            KernelOption('@vendor/model', 'Vendor Model', Icons.hub_outlined, ''),
          ],
        },
      );

      expect(parsePluginRoutedModelRef('@plugin:fixture/@vendor/model'), isNull);
      final launches = <ClaudeLaunch>[];
      final desc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt_rounded,
        description: '',
        create: (_) => throw UnimplementedError(),
      );
      final kernel = ClaudeCodeKernel(
        desc,
        const KernelContext(
          cwd: '/tmp/local-project',
          settings: {'model': '@plugin:fixture/@vendor/model'},
        ),
        providers: providers,
        start: (launch) async {
          launches.add(launch);
          return _StubTransport();
        },
      );
      addTearDown(kernel.dispose);

      expect(
        kernel.model.options.any((m) => m.id == '@plugin:fixture/@vendor/model'),
        isTrue,
      );
      kernel.prepare();
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (kernel.health.status != KernelHealthStatus.ready &&
          kernel.health.status != KernelHealthStatus.failed &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(kernel.health.status, KernelHealthStatus.ready);
      expect(launches.single.pluginId, 'fixture');
      expect(launches.single.model, '@vendor/model');
      expect(launches.single.pluginProviderRoute, isNull);
    });

    test('startPluginTransport re-verifies trust at createKernel time and blocks swapped untrusted plugin', () async {
      final dir = Directory.systemTemp.createTempSync('baocode-trust-check-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = SessionStore(
        sessionId: 'trust-check',
        cwd: dir.path,
        file: '${dir.path}/session.jsonl',
      );
      final manager = _SwappableIoPluginManager(dir.path);
      KernelPluginManager.current = manager;

      final transport = await startPluginTransport(
        'codex',
        ClaudeLaunch(
          cwd: dir.path,
          pluginId: 'codex',
          model: 'gpt-5.4',
          pluginProviderRoute: const {'providerId': 'shared'},
          pluginRouteKey: 'provider:shared',
          ownPrompt: true,
        ),
        store: store,
        mcpServersLoader: () async => const [],
        briefLoader: () async => null,
      );
      addTearDown(transport.close);

      expect(manager.verifications, 1);
      // Swap installed codex to an untrusted linked plugin before initialize.
      manager.records[0] = manager.records[0].copyWith(
        source: 'local-linked',
        linkedPath: dir.path,
      );
      expect(manager.installedById('codex')!.isTrustedCodexRelay, isFalse);

      transport.write({
        'type': 'control_request',
        'request_id': 'init',
        'request': {'subtype': 'initialize'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(manager.capturedProcess.receivedProviderRoute, isFalse);
    });
  });
}

class _QuotaSpyPluginManager extends _FakePluginManager {
  _QuotaSpyPluginManager(super.installed);

  int refreshCalls = 0;

  @override
  PluginQuotaSnapshot? quotaOf(String id, {String? host}) =>
      const PluginQuotaSnapshot(account: 'secret@example.com');

  @override
  Future<PluginQuotaSnapshot?> refreshPluginQuota(
    String id, {
    bool force = false,
    String? host,
  }) async {
    refreshCalls++;
    return quotaOf(id, host: host);
  }
}

class _SingleSelectProcess implements PluginProcess {
  int selectCount = 0;

  @override
  bool get isRunning => true;

  @override
  void attachSession(String id, PluginSessionHooks hooks) {}

  @override
  void detachSession(String id) {}

  @override
  Future<Object?> request(
    String method, [
    Object? params,
    Duration? timeout,
    Future<void>? cancel,
  ]) async {
    if (method == 'session/select') selectCount++;
    return const <String, Object?>{};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _GatedSetModelTransport extends _StubTransport {
  String? pendingSetModelId;

  @override
  void write(Map<String, Object?> message) {
    if (message['type'] == 'control_request') {
      final req = message['request'] as Map<String, Object?>;
      if (req['subtype'] == 'set_model') {
        sent.add(message);
        pendingSetModelId = message['request_id'] as String?;
        return;
      }
    }
    super.write(message);
  }

  void rejectPendingSetModel(String message) {
    final id = pendingSetModelId;
    pendingSetModelId = null;
    if (id == null) return;
    _out.add({
      'type': 'control_response',
      'response': {
        'subtype': 'error',
        'request_id': id,
        'error': message,
      },
    });
  }
}

class _RouteSpyProcess implements PluginProcess {
  bool receivedProviderRoute = false;

  @override
  bool get isRunning => true;

  @override
  void attachSession(String id, PluginSessionHooks hooks) {}

  @override
  void detachSession(String id) {}

  @override
  Future<Object?> request(
    String method, [
    Object? params,
    Duration? timeout,
    Future<void>? cancel,
  ]) async {
    if (method == 'session/create' && params is Map) {
      receivedProviderRoute = params['providerRoute'] != null;
    }
    return const <String, Object?>{};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SwappableIoPluginManager extends _FakePluginManager
    implements IoKernelPluginManager {
  _SwappableIoPluginManager(this.handoffDir) : super([_trustedCodexPlugin()]);

  final _RouteSpyProcess capturedProcess = _RouteSpyProcess();
  int verifications = 0;

  List<InstalledPluginRecord> get records => _installed;

  @override
  final String handoffDir;

  @override
  Future<void> get ready => Future.value();

  @override
  Future<bool> verifyModelRouting(String id, String protocolId) async {
    verifications++;
    return installedById(id)?.isTrustedCodexRelay ?? false;
  }

  @override
  PluginProcess? runningLocalProcessOf(String id) => null;

  @override
  PluginKernel? createSession(
    String pluginId,
    KernelContext context, {
    PluginProcess? process,
    String? remoteHost,
  }) {
    final desc = KernelDescriptor(
      id: pluginId,
      label: 'Codex',
      icon: Icons.hub_outlined,
      description: '',
      create: (_) => throw UnimplementedError(),
    );
    return PluginKernel(
      descriptor: desc,
      context: context,
      process: capturedProcess,
      initialCapabilities: const {
        KernelCapability.commands,
        KernelCapability.model,
      },
    );
  }
}

class _FakeModelKernel
    with KernelEventSource
    implements AgentKernel, SelectsModel {
  _FakeModelKernel(String selected)
    : model = LocalChoice([
        KernelOption(selected, 'GPT-5.4', Icons.hub_outlined, ''),
      ], selected: selected);

  @override
  final LocalChoice model;

  @override
  KernelDescriptor get descriptor => KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.bolt_rounded,
    description: '',
    create: (_) => this,
  );

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => null;

  @override
  Future<void> get stopped => Future.value();

  @override
  void prepare() {}

  @override
  void send(KernelTurn turn) {}

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void release() {}

  @override
  void dispose() => closeEvents();
}
