/// Helpers for encoding and parsing plugin-routed model refs inside
/// `ClaudeCodeKernel` (`@plugin:<pluginId>/<modelId>`) and their corresponding
/// option group ids (`plugin:<pluginId>`).
library;

/// Prefix of model option ids routed to a local agent plugin.
const pluginModelPrefix = '@plugin:';

/// Placeholder model id representing a plugin's default model before specific
/// models are loaded or when the user has not chosen one.
const pluginDefaultModelId = 'default';

const _pluginGroupPrefix = 'plugin:';

/// Builds a model ref selecting [modelId] on [pluginId].
String pluginModelRef(
  String pluginId, [
  String modelId = pluginDefaultModelId,
]) => '$pluginModelPrefix$pluginId/$modelId';

/// Builds a model ref selecting an app-managed [ModelProvider] model
/// (`@<providerId>/<modelId>`) routed through [pluginId].
String pluginRoutedModelRef(
  String pluginId,
  String providerId,
  String modelId,
) => '$pluginModelPrefix$pluginId/@$providerId/$modelId';

/// Parses [ref] when it is a Codex [pluginRoutedModelRef]
/// (`@plugin:codex/@<providerId>/<modelId>`), returning null otherwise.
({String pluginId, String providerId, String modelId})?
parsePluginRoutedModelRef(String? ref) {
  final parsed = parsePluginModelRef(ref);
  if (parsed == null ||
      parsed.pluginId != 'codex' ||
      !parsed.modelId.startsWith('@')) {
    return null;
  }
  final inner = parsed.modelId;
  final slash = inner.indexOf('/');
  if (slash < 2 || slash == inner.length - 1) return null;
  final providerId = inner.substring(1, slash);
  final modelId = inner.substring(slash + 1);
  if (providerId.isEmpty || modelId.isEmpty) return null;
  return (pluginId: parsed.pluginId, providerId: providerId, modelId: modelId);
}

/// Parses [ref] when it is a [pluginModelRef], returning null otherwise.
///
/// Model ids may themselves contain `/` (e.g. `provider/model`).
({String pluginId, String modelId})? parsePluginModelRef(String? ref) {
  if (ref == null || !ref.startsWith(pluginModelPrefix)) return null;
  final rest = ref.substring(pluginModelPrefix.length);
  final slash = rest.indexOf('/');
  if (slash <= 0 || slash == rest.length - 1) return null;
  return (
    pluginId: rest.substring(0, slash),
    modelId: rest.substring(slash + 1),
  );
}

/// Builds the option group id for [pluginId].
String pluginGroupId(String pluginId) => '$_pluginGroupPrefix$pluginId';

const _pluginProviderSegment = ':provider:';

/// Builds the option group id for a [ModelProvider] subgroup inside [pluginId].
String pluginProviderGroupId(String pluginId, String providerId) =>
    '$_pluginGroupPrefix$pluginId$_pluginProviderSegment$providerId';

/// Parses [groupId] when it is a [pluginProviderGroupId], returning null
/// otherwise.
({String pluginId, String providerId})? parsePluginProviderGroupId(
  String? groupId,
) {
  if (groupId == null || !groupId.startsWith(_pluginGroupPrefix)) return null;
  final rest = groupId.substring(_pluginGroupPrefix.length);
  final sep = rest.indexOf(_pluginProviderSegment);
  if (sep <= 0) return null;
  final pluginId = rest.substring(0, sep);
  final providerId = rest.substring(sep + _pluginProviderSegment.length);
  if (pluginId.isEmpty || providerId.isEmpty) return null;
  return (pluginId: pluginId, providerId: providerId);
}

/// Returns the plugin id encoded by [groupId] (either a plain [pluginGroupId]
/// or a [pluginProviderGroupId]), or null when it is not a plugin option group.
String? parsePluginGroupId(String? groupId) {
  if (groupId == null || !groupId.startsWith(_pluginGroupPrefix)) return null;
  final rest = groupId.substring(_pluginGroupPrefix.length);
  if (rest.isEmpty) return null;
  final sep = rest.indexOf(_pluginProviderSegment);
  final id = sep >= 0 ? rest.substring(0, sep) : rest;
  return id.isEmpty ? null : id;
}
