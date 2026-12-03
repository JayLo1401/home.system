import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/theme.dart';
import '../../data/services/enigma2_recordings.dart';
import '../../data/services/enigma2_service.dart';
import '../../l10n/l10n.dart';
import 'tv_providers.dart';
import 'tv_recording_providers.dart';
import 'tv_reminder_providers.dart';
import 'tv_widgets.dart';

/// The red of a recording (dot in the guide, the record entries).
const tvRecordRed = Color(0xFFE53935);

/// The small red dot of a programme the receiver records.
class TvRecordDot extends StatelessWidget {
  const TvRecordDot({super.key, this.size = 12});

  final double size;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: const BoxDecoration(color: tvRecordRed, shape: BoxShape.circle),
      );
}

/// "Sa 28.11. 20:15 – 21:45".
String tvProgrammeWhen(BuildContext context, DateTime begin, DateTime end) {
  final l = context.l10n;
  final day = DateFormat('E ${l.tvDayMonthPattern}', l.localeName).format(begin);
  return '$day  ${hhmm(begin)} – ${hhmm(end)}';
}

/// The receiver's timers as they are now (null: not to be had).
Future<List<E2Timer>?> _timers(WidgetRef ref) async {
  try {
    return await ref.read(enigma2RecordingsProvider)?.timers();
  } catch (_) {
    return null;
  }
}

void _say(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 4)));
}

/// OK on a programme (the guide, a channel's list): the programme in full -
/// day, time, description - and what can be done with it: one on now
/// watched (OK again: "Ansehen" has the focus - also on the channel already
/// on), reminded of, recorded by the receiver, or either taken back.
/// True: watch it - the caller closes and switches to [channel].
Future<bool> showTvProgrammeInfo(
  BuildContext context,
  WidgetRef ref, {
  required E2Channel channel,
  required E2Event event,
}) async {
  final l = context.l10n;
  final running = event.runsAt(DateTime.now());
  final reminded = ref.read(tvRemindersProvider.notifier).isSet(channel.ref, event.begin);
  final timers = await _timers(ref);
  if (!context.mounted) return false;
  final timer = timers == null ? null : timerForEvent(timers, channel.ref, event);
  final choice = await showDialog<String>(
    context: context,
    builder: (context) => _ProgrammeInfoDialog(
      config: ref.read(enigma2ConfigProvider),
      channel: channel,
      event: event,
      running: running,
      reminded: reminded,
      timer: timer,
      folderSet: ref.read(tvRecordingFolderSetProvider),
    ),
  );
  if (!context.mounted || choice == null) return false;
  switch (choice) {
    case 'watch':
      return true;
    case 'remind':
      final notifier = ref.read(tvRemindersProvider.notifier);
      if (!await notifier.toggle(event, channel)) {
        if (context.mounted) _say(context, l.tvReminderAlreadyRunning);
        return false;
      }
      if (context.mounted) {
        _say(context, reminded ? l.tvReminderRemoved(event.title) : l.tvReminderSet(event.title, hhmm(event.begin), channel.name));
      }
    case 'record':
      await recordTvProgramme(context, ref, channel: channel, event: event);
    case 'unrecord':
      if (timer != null) await deleteTvTimer(context, ref, timer, ask: false);
    case 'nofolder':
      _say(context, l.tvRecNoFolderHint);
  }
  return false;
}

/// See [showTvProgrammeInfo]: closes with 'watch', 'remind', 'record',
/// 'unrecord', 'nofolder' or nothing.
class _ProgrammeInfoDialog extends StatefulWidget {
  const _ProgrammeInfoDialog({
    required this.config,
    required this.channel,
    required this.event,
    required this.running,
    required this.reminded,
    required this.timer,
    required this.folderSet,
  });

  final Enigma2Config? config;
  final E2Channel channel;
  final E2Event event;
  final bool running;
  final bool reminded;
  final E2Timer? timer;
  final bool folderSet;

  @override
  State<_ProgrammeInfoDialog> createState() => _ProgrammeInfoDialogState();
}

class _ProgrammeInfoDialogState extends State<_ProgrammeInfoDialog> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// ▲/▼ scroll a long description - the buttons are side by side, the keys
  /// have nothing else to do here (at either end they're left to the focus).
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final down = key == LogicalKeyboardKey.arrowDown;
    if ((!down && key != LogicalKeyboardKey.arrowUp) || !_scroll.hasClients) return KeyEventResult.ignored;
    final p = _scroll.position;
    final to = (p.pixels + (down ? 120 : -120)).clamp(p.minScrollExtent, p.maxScrollExtent);
    if (to == p.pixels) return KeyEventResult.ignored;
    unawaited(_scroll.animateTo(to, duration: const Duration(milliseconds: 150), curve: Curves.easeOut));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final e = widget.event;
    final channel = widget.channel;
    final config = widget.config;
    final timer = widget.timer;
    final running = widget.running;
    final status = [
      if (running) l.tvReminderRunningHint,
      if (timer != null) timer.running ? l.tvRecRunningNow : l.tvRecIsRecorded,
      if (widget.reminded) l.tvRecIsReminded,
    ];
    void close([String? choice]) => Navigator.of(context).pop(choice);
    final recordLabel = Text(timer != null ? l.tvRecDeleteTimer : (running ? l.tvRecRecordRest : l.tvRecRecord));
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: AlertDialog(
        backgroundColor: const Color(0xFF0E151A),
        titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
        title: Row(
          children: [
            if (config != null) ...[
              Picon(config: config, channel: channel, width: 76, height: 46),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: TvChannelName('${channel.number} · ${channel.name}',
                  serviceRef: channel.ref,
                  maxLines: 2,
                  style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
        content: SizedBox(
          width: 720,
          child: SingleChildScrollView(
            controller: _scroll,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(e.title, style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Text('${tvProgrammeWhen(context, e.begin, e.end)}  ·  ${l.tvMinutes(e.duration.inMinutes)}',
                    style: const TextStyle(color: brandGreen, fontSize: 16)),
                if (running) ...[const SizedBox(height: 8), EventProgress(event: e, width: 400)],
                if (status.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(status.join('  ·  '), style: const TextStyle(color: Colors.white54, fontSize: 15)),
                ],
                const SizedBox(height: 14),
                Text(e.description.isEmpty ? l.tvNoDescription : e.description,
                    style: const TextStyle(color: Colors.white70, fontSize: 17, height: 1.4)),
              ],
            ),
          ),
        ),
        actions: [
          if (running)
            FilledButton.icon(
              autofocus: true,
              onPressed: () => close('watch'),
              icon: const Icon(Icons.play_arrow),
              label: Text(l.tvRecWatch),
            )
          else
            TextButton.icon(
              autofocus: true,
              onPressed: () => close('remind'),
              icon: Icon(widget.reminded ? Icons.notifications_off_outlined : Icons.notifications_active),
              label: Text(widget.reminded ? l.tvRecReminderOff : l.tvRecReminderOn),
            ),
          // Without the recordings folder: greyed out, OK says why (deleting
          // a timer stays).
          if (timer == null && !widget.folderSet)
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: Colors.white38),
              onPressed: () => close('nofolder'),
              icon: const Icon(Icons.fiber_manual_record),
              label: recordLabel,
            )
          else
            TextButton.icon(
              onPressed: () => close(timer == null ? 'record' : 'unrecord'),
              icon: Icon(timer == null ? Icons.fiber_manual_record : Icons.delete_outline, color: tvRecordRed),
              label: recordLabel,
            ),
          TextButton(onPressed: close, child: Text(l.commonClose)),
        ],
      ),
    );
  }
}

/// The record key on a programme: record it - or, if it's being recorded,
/// ask whether to delete the timer.
Future<void> toggleTvRecording(
  BuildContext context,
  WidgetRef ref, {
  required E2Channel channel,
  required E2Event event,
}) async {
  final timers = await _timers(ref);
  if (!context.mounted) return;
  final timer = timers == null ? null : timerForEvent(timers, channel.ref, event);
  if (timer != null) return deleteTvTimer(context, ref, timer, ask: true);
  await recordTvProgramme(context, ref, channel: channel, event: event);
}

/// A timer on the receiver for [event] - its answer as a note, a refusal
/// (a conflict: one cable, the tuner taken) in a dialog with the timers in
/// the way.
Future<void> recordTvProgramme(
  BuildContext context,
  WidgetRef ref, {
  required E2Channel channel,
  required E2Event event,
}) async {
  final l = context.l10n;
  final api = ref.read(enigma2RecordingsProvider);
  if (api == null) return _say(context, l.tvErrorNoReceiver);
  if (!ref.read(tvRecordingFolderSetProvider)) return _say(context, l.tvRecNoFolderHint);
  if (!event.end.isAfter(DateTime.now())) return _say(context, l.tvRecEnded);
  final E2TimerResult result;
  try {
    result = await api.record(channel.ref, event);
  } catch (e) {
    if (context.mounted) _say(context, l.tvRecFailed('$e'));
    return;
  }
  ref.invalidate(tvTimersProvider);
  if (!context.mounted) return;
  if (result.ok) {
    return _say(context, l.tvRecSet(event.title, hhmm(event.begin), channel.name));
  }
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: const Color(0xFF111A16),
      title: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, color: Colors.amber),
          const SizedBox(width: 10),
          Expanded(child: Text(result.conflicts.isEmpty ? l.tvRecRefused : l.tvRecConflict)),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(event.title, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            if (result.message.isNotEmpty)
              Text(l.tvRecReceiverSays(result.message), style: const TextStyle(color: Colors.white70, fontSize: 16)),
            if (result.conflicts.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(l.tvRecConflictsWith, style: const TextStyle(color: Colors.white60, fontSize: 15)),
              const SizedBox(height: 6),
              for (final t in result.conflicts)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    children: [
                      const TvRecordDot(size: 10),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '${t.name}  ·  ${t.serviceName}  ·  ${tvProgrammeWhen(context, t.begin, t.end)}',
                          style: const TextStyle(color: Colors.white, fontSize: 15),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              Text(l.tvRecConflictHint, style: const TextStyle(color: Colors.white54, fontSize: 14)),
            ],
          ],
        ),
      ),
      actions: [
        FilledButton(autofocus: true, onPressed: () => Navigator.of(context).pop(), child: Text(l.commonOk)),
      ],
    ),
  );
}

/// Deletes [timer] on the receiver ([ask]: after asking).
Future<void> deleteTvTimer(BuildContext context, WidgetRef ref, E2Timer timer, {required bool ask}) async {
  final l = context.l10n;
  final api = ref.read(enigma2RecordingsProvider);
  if (api == null) return _say(context, l.tvErrorNoReceiver);
  if (ask) {
    final ok = await confirmTvRecordingAction(
      context,
      title: l.tvRecDeleteTimerQuestion,
      text: '${timer.name}\n${timer.serviceName}  ·  ${tvProgrammeWhen(context, timer.begin, timer.end)}',
      confirm: l.tvRecDeleteTimer,
    );
    if (!ok || !context.mounted) return;
  }
  try {
    final result = await api.deleteTimer(timer);
    ref.invalidate(tvTimersProvider);
    if (!context.mounted) return;
    _say(context, result.ok ? l.tvRecTimerDeleted(timer.name) : l.tvRecFailed(result.message));
  } catch (e) {
    if (context.mounted) _say(context, l.tvRecFailed('$e'));
  }
}

/// "Wirklich ...?" - true on yes. The safe answer has the focus.
Future<bool> confirmTvRecordingAction(
  BuildContext context, {
  required String title,
  required String text,
  required String confirm,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF111A16),
        title: Text(title),
        content: Text(text, style: const TextStyle(color: Colors.white70, fontSize: 17)),
        actions: [
          TextButton(autofocus: true, onPressed: () => Navigator.of(context).pop(false), child: Text(context.l10n.commonCancel)),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: tvRecordRed),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirm),
          ),
        ],
      ),
    ) ??
    false;
