import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/remote_keys.dart';
import '../../data/services/launcher_service.dart';
import '../../l10n/l10n.dart';
import '../launcher/launcher_providers.dart' show launcherServiceProvider;

/// Einstellungen → Tasten der Fernbedienung: which key does what - e.g. when
/// ☰ does something else on the remote (a key mapper app) - and, on Android,
/// what the Guide key does in other apps.
class RemoteKeysSettingsScreen extends ConsumerWidget {
  const RemoteKeysSettingsScreen({super.key});

  Future<void> _assign(BuildContext context, WidgetRef ref, RemoteAction action) async {
    final key = await showDialog<LogicalKeyboardKey>(context: context, builder: (_) => _KeyCatcher(action: action));
    if (key == null) return;
    await ref.read(remoteKeysProvider.notifier).assign(action, key);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final keys = ref.watch(remoteKeysProvider);
    const help = TextStyle(color: Colors.white60, fontSize: 14);
    final l = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l.miscRemoteKeysTitle)),
      body: FocusTraversalGroup(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(l.miscRemoteKeysIntro, style: help),
            const SizedBox(height: 12),
            for (final (i, action) in RemoteAction.values.indexed)
              ListTile(
                autofocus: i == 0,
                leading: const Icon(Icons.keyboard_outlined),
                title: Text(action.label),
                subtitle: Text(
                  keys.keysOf(action).isEmpty
                      ? l.miscRemoteKeysNone
                      : keys.keysOf(action).map(remoteKeyLabel).join(', ') +
                            (keys.isCustom(action) ? '' : '  (${l.miscRemoteKeysStandard})'),
                ),
                focusColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.35),
                trailing: keys.isCustom(action)
                    ? IconButton(
                        tooltip: l.miscRemoteKeysStandard,
                        icon: const Icon(Icons.restart_alt),
                        onPressed: () => ref.read(remoteKeysProvider.notifier).reset(action),
                      )
                    : null,
                onTap: () => _assign(context, ref, action),
                onLongPress: () => ref.read(remoteKeysProvider.notifier).reset(action),
              ),
            const SizedBox(height: 8),
            Text(l.miscRemoteKeysResetHint, style: help),
            if (LauncherService.supported) const _GuideKeySection(),
          ],
        ),
      ),
    );
  }
}

/// The Guide key in other apps (HomeButtonService catches it): Home System's
/// programme guide, nothing, or the device's own - see [GuideKeyMode].
class _GuideKeySection extends ConsumerStatefulWidget {
  const _GuideKeySection();

  @override
  ConsumerState<_GuideKeySection> createState() => _GuideKeySectionState();
}

class _GuideKeySectionState extends ConsumerState<_GuideKeySection> with WidgetsBindingObserver {
  GuideKeyMode? _mode;
  bool _serviceRunning = true;

  LauncherService get _service => ref.read(launcherServiceProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from the system's accessibility settings: the service may run now.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    try {
      final mode = await _service.guideKeyMode();
      final status = await _service.homeButtonStatus();
      if (!mounted) return;
      setState(() {
        _mode = mode;
        _serviceRunning = status.serviceEnabled && status.serviceRunning;
      });
    } catch (e) {
      debugPrint('Guide key: $e');
    }
  }

  Future<void> _set(GuideKeyMode mode) async {
    setState(() => _mode = mode);
    await _service.setGuideKeyMode(mode);
  }

  @override
  Widget build(BuildContext context) {
    final mode = _mode;
    if (mode == null) return const SizedBox.shrink();
    const help = TextStyle(color: Colors.white60, fontSize: 14);
    final l = context.l10n;
    Widget choice(GuideKeyMode m, String title, String hint) {
      final selected = m == mode;
      return ListTile(
        leading: Icon(
          selected ? Icons.radio_button_checked : Icons.radio_button_off,
          color: selected ? Theme.of(context).colorScheme.primary : Colors.white54,
        ),
        title: Text(title),
        subtitle: Text(hint),
        focusColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.35),
        onTap: () => _set(m),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 32),
        Text(l.miscGuideKeyTitle, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 6),
        Text(l.miscGuideKeyIntro, style: help),
        const SizedBox(height: 6),
        choice(GuideKeyMode.guide, l.miscGuideKeyGuide, l.miscGuideKeyGuideHint),
        choice(GuideKeyMode.blocked, l.miscGuideKeyBlocked, l.miscGuideKeyBlockedHint),
        choice(GuideKeyMode.device, l.miscGuideKeyDevice, l.miscGuideKeyDeviceHint),
        if (!_serviceRunning && mode != GuideKeyMode.device) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              const Icon(Icons.error_outline, color: Colors.amber),
              const SizedBox(width: 10),
              Expanded(child: Text(l.miscGuideKeyNeedsService, style: help)),
            ],
          ),
        ],
      ],
    );
  }
}

/// "Taste drücken …": takes the next key (Back/Esc cancels).
class _KeyCatcher extends StatefulWidget {
  const _KeyCatcher({required this.action});

  final RemoteAction action;

  @override
  State<_KeyCatcher> createState() => _KeyCatcherState();
}

class _KeyCatcherState extends State<_KeyCatcher> {
  String? _refused;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack || key == LogicalKeyboardKey.browserBack) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    if (unassignableKeys.contains(key)) {
      setState(() => _refused = context.l10n.miscRemoteKeysNotAssignable(remoteKeyLabel(key)));
      return KeyEventResult.handled;
    }
    Navigator.of(context).pop(key);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: AlertDialog(
        title: Text(widget.action.label),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.keyboard, size: 48),
            const SizedBox(height: 12),
            Text(context.l10n.miscRemoteKeysPressNow, style: const TextStyle(fontSize: 18)),
            const SizedBox(height: 6),
            Text(_refused ?? context.l10n.miscRemoteKeysBackCancels, style: const TextStyle(color: Colors.white60)),
          ],
        ),
      ),
    );
  }
}
