import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/popup_text_field.dart';
import '../../data/models/launcher_tile.dart';
import '../../data/services/launcher_service.dart';
import '../../l10n/l10n.dart';
import 'launcher_providers.dart';
import 'launcher_screen.dart' show launcherMenuOption;

/// The TV set's inputs (HDMI 1, AV ...) and whether it has its own input
/// popup - nothing on boxes, sticks and the PC (see TvInputs.kt).
typedef TvInputChoice = ({List<TvInput> inputs, bool picker});

final tvInputsProvider = FutureProvider<TvInputChoice>((ref) async {
  final service = ref.watch(launcherServiceProvider);
  if (!LauncherService.supported) return (inputs: const <TvInput>[], picker: false);
  final inputs = await service.listTvInputs();
  final picker = await service.hasTvInputPicker();
  return (inputs: inputs, picker: picker);
});

extension TvInputChoiceX on TvInputChoice {
  bool get any => inputs.isNotEmpty || picker;
}

/// "TV-Eingänge" (from "Alle Apps"): the TV's input popup and each of its
/// inputs - OK puts one into Home's favourites under a name of the user's
/// (default the TV's: "HDMI 3"), or takes it out again.
Future<void> showTvInputsDialog(BuildContext context, WidgetRef ref) async {
  ref.invalidate(tvInputsProvider);
  final TvInputChoice choice;
  try {
    choice = await ref.read(tvInputsProvider.future);
  } catch (e) {
    debugPrint('TV inputs: $e');
    return;
  }
  if (!context.mounted) return;
  final l = context.l10n;
  final favorites = ref.read(launcherTilesProvider);
  LauncherTile? favoriteFor(String id) => favorites.where((t) => t.id == id).firstOrNull;
  const pickerValue = '#picker';
  final pickerTile = const LauncherTile.tvInputs();
  final action = await showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(l.tvInputsTitle),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
          child: Text(l.tvInputsHelp, style: const TextStyle(color: Colors.white54, fontSize: 13)),
        ),
        if (choice.picker)
          launcherMenuOption(
            context,
            pickerValue,
            favoriteFor(pickerTile.id) != null ? Icons.star : Icons.star_border,
            l.tvInputsPicker,
            autofocus: true,
          ),
        for (final (i, input) in choice.inputs.indexed)
          launcherMenuOption(
            context,
            input.id,
            favoriteFor(LauncherTile.tvInput(input: input.id, label: input.label).id) != null
                ? Icons.star
                : Icons.star_border,
            _inputText(context, input, favoriteFor(LauncherTile.tvInput(input: input.id, label: input.label).id)),
            autofocus: !choice.picker && i == 0,
          ),
      ],
    ),
  );
  if (action == null || !context.mounted) return;
  final notifier = ref.read(launcherTilesProvider.notifier);
  void snack(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(duration: const Duration(seconds: 2), content: Text(text)));
  if (action == pickerValue) {
    if (favoriteFor(pickerTile.id) != null) {
      await notifier.remove(pickerTile.id);
      if (context.mounted) snack(l.miscAllAppsFavoriteRemoved(pickerTile.displayLabel));
    } else {
      await notifier.add(pickerTile);
      if (context.mounted) snack(l.miscAllAppsFavoriteAdded(pickerTile.displayLabel));
    }
    return;
  }
  final input = choice.inputs.where((i) => i.id == action).firstOrNull;
  if (input == null) return;
  final existing = favoriteFor(LauncherTile.tvInput(input: input.id, label: input.label).id);
  if (existing != null) {
    await notifier.remove(existing.id);
    if (context.mounted) snack(l.miscAllAppsFavoriteRemoved(existing.displayLabel));
    return;
  }
  final name = await showTextInputDialog(context, title: l.tvInputsNameTitle, initialValue: input.label);
  if (name == null || !context.mounted) return;
  final tile = LauncherTile.tvInput(input: input.id, label: name.trim().isEmpty ? input.label : name.trim());
  await notifier.add(tile);
  if (context.mounted) snack(l.miscAllAppsFavoriteAdded(tile.displayLabel));
}

String _inputText(BuildContext context, TvInput input, LauncherTile? favorite) {
  final l = context.l10n;
  var text = input.label;
  if (favorite != null && favorite.displayLabel != input.label) text = l.tvInputsFavoriteAs(text, favorite.displayLabel);
  return input.connected ? text : l.tvInputsNotConnected(text);
}

/// A tile's new name ("Umbenennen" in a TV input tile's options) - in the
/// favourites and every group.
Future<void> renameTvInputTile(BuildContext context, WidgetRef ref, LauncherTile tile) async {
  final name = await showTextInputDialog(context, title: context.l10n.tvInputsNameTitle, initialValue: tile.displayLabel);
  if (name == null || name.trim().isEmpty) return;
  await ref.read(launcherTilesProvider.notifier).setLabel(tile.id, name.trim());
  await ref.read(launcherGroupsProvider.notifier).setLabel(tile.id, name.trim());
}

/// OK on a TV input tile: the TV shows that input; on the inputs tile its
/// own input popup.
Future<void> openTvInputTile(BuildContext context, WidgetRef ref, LauncherTile tile) async {
  final service = ref.read(launcherServiceProvider);
  final ok = tile.isTvInputs ? await service.openTvInputPicker() : await service.openTvInput(tile.input ?? '');
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.tvInputsOpenFailed(tile.displayLabel))),
    );
  }
}
