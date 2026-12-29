import 'dart:async';

import 'package:flutter/widgets.dart';

import '../ide/ide_menu.dart';
import '../kernel/agent_kernel.dart' show KernelCapability;
import '../kernel/plugins/kernel_plugin_manager.dart'
    show
        InstalledPluginRecord,
        KernelPluginManager,
        parsePluginModelRef,
        parsePluginRoutedModelRef,
        pluginDefaultModelId,
        pluginModelRef,
        pluginRoutedModelRef;
import '../l10n/l10n.dart';
import 'model_display_name.dart'
    show
        resolveModelDisplayName,
        resolveModelOptionLabels,
        resolvedProviderModelLabel;
import 'model_provider.dart';
import 'model_providers.dart';

/// The choices of an auxiliary model, as Settings → Models gives them:
/// [autoLabel] first (automatic: [auto], the value it stands for), Claude
/// Code's own Haiku (for the CLI alone: BaoCode's own core has none), then
/// each provider's models; [current] checked.
List<IdeMenuEntry> auxiliaryModelEntries(
  AppLocalizations l10n,
  ModelProviders providers, {
  required String? current,
  required ValueChanged<String?> onPick,
  String? auto,
  String? autoLabel,
}) => [
  IdeMenuAction(
    autoLabel ?? l10n.modelsAuxiliaryAuto,
    checked:
        current == auto ||
        (current == builtinProviderId && !providers.builtinAvailable),
    onSelected: () => onPick(auto),
  ),
  const IdeMenuSeparator(),
  if (providers.builtinAvailable)
    IdeMenuAction(
      l10n.modelsAuxiliaryBuiltin,
      checked: current == builtinProviderId,
      onSelected: () => onPick(builtinProviderId),
    ),
  for (final provider in providers.enabled)
    IdeMenuAction(
      provider.name,
      checked: parseModelRef(current)?.provider == provider.id,
      submenu: [
        for (final model in provider.enabledModels)
          IdeMenuAction(
            resolvedProviderModelLabel(provider, model),
            checked: current == modelRef(provider.id, model.id),
            onSelected: () => onPick(modelRef(provider.id, model.id)),
          ),
      ],
    ),
  if (KernelPluginManager.current case final plugins?)
    for (final plugin in plugins.enabledPlugins)
      if (plugin.manifest.capabilities.contains(KernelCapability.auxiliary))
        _pluginAuxiliaryEntry(
          l10n,
          plugins,
          providers,
          plugin,
          current: current,
          onPick: onPick,
        ),
];

IdeMenuAction _pluginAuxiliaryEntry(
  AppLocalizations l10n,
  KernelPluginManager plugins,
  ModelProviders providers,
  InstalledPluginRecord plugin, {
  required String? current,
  required ValueChanged<String?> onPick,
}) {
  final cached = plugins.cachedModelsOf(plugin.id);
  final relayProviders = plugin.isTrustedCodexRelay
      ? providers.codexRelayProviders
      : const <ModelProvider>[];
  final selected = parsePluginModelRef(current)?.pluginId == plugin.id;
  final defaultRef = pluginModelRef(plugin.id);
  if (cached.isEmpty && relayProviders.isEmpty) {
    return IdeMenuAction(
      plugin.manifest.label,
      checked: current == defaultRef,
      onSelected: () => onPick(defaultRef),
    );
  }
  final pluginLabels = resolveModelOptionLabels([
    for (final model in cached)
      (
        id: pluginModelRef(plugin.id, model.id),
        rawId: model.id,
        label: model.label,
      ),
  ]);
  return IdeMenuAction(
    plugin.manifest.label,
    checked: selected,
    submenu: [
      if (cached.isEmpty)
        IdeMenuAction(
          l10n.modelPickerDefaultModel,
          checked: current == defaultRef,
          onSelected: () => onPick(defaultRef),
        )
      else
        for (final model in cached)
          IdeMenuAction(
            pluginLabels[pluginModelRef(plugin.id, model.id)] ??
                resolveModelDisplayName(
                  pluginModelRef(plugin.id, model.id),
                  model.label,
                ),
            checked: current == pluginModelRef(plugin.id, model.id),
            onSelected: () => onPick(pluginModelRef(plugin.id, model.id)),
          ),
      if (relayProviders.isNotEmpty) const IdeMenuSeparator(),
      for (final provider in relayProviders)
        IdeMenuAction(
          provider.name,
          checked: parsePluginRoutedModelRef(current)?.providerId == provider.id,
          submenu: [
            for (final model in providers.codexRelayModelsOf(provider))
              IdeMenuAction(
                resolvedProviderModelLabel(provider, model),
                checked:
                    current ==
                    pluginRoutedModelRef(plugin.id, provider.id, model.id),
                onSelected: () => onPick(
                  pluginRoutedModelRef(plugin.id, provider.id, model.id),
                ),
              ),
          ],
        ),
    ],
  );
}

/// Human-readable label for a `@plugin:` model reference (including Codex
/// relay references `@plugin:codex/@<provider>/<model>`).
String? pluginModelDisplayName(String ref, {ModelProviders? providers}) {
  final parsed = parsePluginModelRef(ref);
  if (parsed == null) return null;
  final plugins = KernelPluginManager.current;
  final plugin = plugins?.findByKernelId(parsed.pluginId);
  final pluginLabel = plugin?.manifest.label ?? parsed.pluginId;
  if (parsePluginRoutedModelRef(ref) case final routed?) {
    final store = providers ?? ModelProviders.current;
    final resolved = store.resolveCodexRelayModel(
      routed.providerId,
      routed.modelId,
    );
    if (resolved != null) {
      return '${resolved.provider.name} · '
          '${resolvedProviderModelLabel(resolved.provider, resolved.model)}';
    }
    final providerName =
        store.provider(routed.providerId)?.name ?? routed.providerId;
    return '$providerName · ${routed.modelId}';
  }
  if (parsed.modelId == pluginDefaultModelId) return pluginLabel;
  final cached = plugins?.cachedModelsOf(plugin?.id ?? parsed.pluginId);
  final modelLabel = cached
      ?.where((m) => m.id == parsed.modelId)
      .map((m) => m.label)
      .firstOrNull;
  final displayLabel = resolveModelDisplayName(
    ref,
    modelLabel ?? parsed.modelId,
  );
  return '$pluginLabel · $displayLabel';
}

String? _pluginModelName(String ref) => pluginModelDisplayName(ref);

/// [ModelProviders.actionsModel] by name, as its menu shows it; null while
/// none is picked.
String? actionsModelName(AppLocalizations l10n, ModelProviders providers) {
  final value = providers.actionsModel;
  return switch (value) {
    null => null,
    ModelProviders.followAuxiliary => l10n.aiModelAuxiliary,
    builtinProviderId when providers.builtinAvailable =>
      l10n.modelsAuxiliaryBuiltin,
    builtinProviderId => l10n.aiModelAuxiliary,
    _ => switch (providers.resolve(value)) {
      (final provider, final model) =>
        '${provider.name} · ${resolvedProviderModelLabel(provider, model)}',
      null => _pluginModelName(value) ?? value,
    },
  };
}

/// Shows the menu that picks the model of the AI actions
/// ([ModelProviders.actionsModel], one for them all) at [anchor]; it says
/// so first while none is picked. Whether one is picked once it closes.
Future<bool> pickActionsModel(BuildContext context, Rect anchor) async {
  final l10n = context.l10n;
  final providers = ModelProviders.current;
  final current = providers.actionsModel;
  Future<void>? picked;
  await showIdeMenu(
    context,
    anchor: anchor,
    entries: [
      if (current == null) ...[
        IdeMenuAction(l10n.aiModelFirst, enabled: false),
        const IdeMenuSeparator(),
      ],
      ...auxiliaryModelEntries(
        l10n,
        providers,
        current: current,
        auto: ModelProviders.followAuxiliary,
        autoLabel: l10n.aiModelAuxiliary,
        onPick: (model) => picked = providers.setActionsModel(model),
      ),
    ],
  );
  if (picked case final picking?) await picking;
  return providers.actionsModel != null;
}

/// Runs [action], an AI action, with its model: at once where one is
/// picked, else once one is in the menu at [anchor] ([pickActionsModel]);
/// not at all where none is.
Future<void> withActionsModel(
  BuildContext context,
  Rect anchor,
  FutureOr<void> Function() action,
) async {
  if (ModelProviders.current.actionsModel == null &&
      !await pickActionsModel(context, anchor)) {
    return;
  }
  await action();
}

/// Where [context]'s widget is, globally: what a menu for it opens by.
Rect? anchorOf(BuildContext context) {
  final box = context.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}
