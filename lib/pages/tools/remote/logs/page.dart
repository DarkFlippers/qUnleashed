import '../../../../services/localization/l10n.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io' show FileSystemException;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;

import 'package:qunleashed/components/appbar.dart';

import '../../../../components/cardlist.dart';
import '../../../../components/dialogs/connection_error.dart';
import '../../../../components/dialogs/connection.dart';
import '../../../../components/notification.dart';
import '../../../../services/connection/connect_report.dart';
import '../../../../services/connection/link_service.dart';
import '../../../../services/guarded.dart';
import '../../../../services/logging.dart';
import '../../../../services/storage/picker_memory.dart';
import '../../../../theme/theme.dart';
import 'log_buffer.dart';

/// The device's own log, streamed over the CLI and saved to a file.
///
/// The session handling - opening the channel, holding it across a reconnect,
/// the nudge, and an interrupt before handing the link back to RPC - mirrors
/// `CliPage`, whose file says why each step is the way it is; a fix to one
/// belongs in both. What this page adds is the `log <level>` command.
class DeviceLogsPage extends StatefulWidget {
  const DeviceLogsPage({super.key, required this.client, required this.links});

  /// The Flipper the session talks to. ADR 0002.
  final FlipperClient client;

  final LinkService links;

  @override
  State<DeviceLogsPage> createState() => _DeviceLogsPageState();
}

class _DeviceLogsPageState extends State<DeviceLogsPage> {
  late final FlipperClient _client = widget.client;
  late final LinkService _links = widget.links;
  final DeviceLogBuffer _buffer = DeviceLogBuffer();
  final ScrollController _scroll = ScrollController();

  FlipperCliChannel? _channel;
  StreamSubscription<String>? _textSub;
  StreamSubscription<FlipperConnectionState>? _connSub;

  DeviceLogLevel _level = DeviceLogLevel.info;

  /// Whether the user wants the log running. True from the start: opening the
  /// page is the request, and Stop is the way out of it.
  bool _streaming = true;

  bool _ready = false;
  bool _entering = false;
  bool _saving = false;
  bool _follow = true;
  int _followedCount = 0;

  /// Bumped by every start, stop and disconnect, so a start still waiting
  /// for the prompt gives up once something newer has happened.
  int _generation = 0;

  /// Fires [_startWait] after a `log` command, to catch one nothing answered.
  Timer? _startTimer;

  /// Completed by the next prompt the device prints.
  Completer<void>? _prompt;

  /// Bumped when lines arrive, so a busy stream redraws the list, not the page.
  final ValueNotifier<int> _linesChanged = ValueNotifier(0);

  static final Uint8List _ctrlC = Uint8List.fromList(const [0x03]);
  static final Uint8List _cliNudge = Uint8List.fromList(const [0x01]);

  /// How long a start waits for the prompt before typing anyway.
  static const Duration _promptWait = Duration(milliseconds: 1500);

  /// How long a typed `log` command has to show its banner or a log line. The
  /// device prints the banner at once; this is generous for a slow link.
  static const Duration _startWait = Duration(seconds: 3);

  static final RegExp _controlChars = RegExp(r'[\x00-\x1f\x7f]');

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  @override
  void dispose() {
    _startTimer?.cancel();
    _textSub?.cancel();
    _connSub?.cancel();
    _links.releaseCli();

    // A `log` command left running eats what close() types to switch back to
    // RPC, one character per 100 ms, so it is interrupted first and the close
    // waits for that. Bounded for the reason `CliPage.dispose` gives.
    final channel = _channel;
    final interrupt = _ready;

    Future<void> teardown() async {
      if (channel == null) return;
      if (interrupt) {
        await guarded(
          '[Logs] ctrl-c on dispose',
          () => channel.write(_ctrlC).timeout(const Duration(seconds: 2)),
        );
      }
      await guarded('[Logs] leaving cli mode', channel.close);
    }

    unawaited(guarded('[Logs] teardown', teardown));
    _linesChanged.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// A line of the app's own among the device's, for what the user has to
  /// know: the session did not open, a write did not arrive, the link went.
  void _notice(String message) {
    if (!mounted) return;
    setState(() => _buffer.notice(message.replaceAll(_controlChars, ' ')));
  }

  /// Every write here is one tap or one start, so each failure gets a notice;
  /// `CliPage` folds them into one per run because it writes per keystroke.
  void _fireAndShow(Future<void> Function() send, String what) => unawaited(
    guarded(
      '[Logs] $what',
      send,
      onFailure: (e) => _notice(l10n.cliWriteFailed('$e')),
    ),
  );

  Future<void> _bootstrap() async {
    try {
      final device = _client.connectedDevice;
      if (device == null || !device.isUsb) {
        await _promptForDevice();
        return;
      }
      await _openChannel(device);
    } catch (e, st) {
      LogService.error('[Logs] bootstrap failed: $e\n$st');
      _notice(l10n.cliStartFailed('$e'));
    }
  }

  Future<void> _promptForDevice() async {
    if (!mounted) return;
    final selected = await showConnectionDialog(context, usbOnly: true);
    if (!mounted) return;
    if (selected == null || !selected.isUsb) {
      Navigator.of(context).maybePop();
      return;
    }
    await _openChannel(selected);
  }

  Future<void> _openChannel(FlipperDevice device) async {
    final FlipperCliChannel channel;
    try {
      channel = await _client.openCli(device);
    } catch (e, st) {
      LogService.error('[Logs] open failed: $e\n$st');
      _notice(l10n.cliStartFailed('$e'));
      reportConnectFailure(
        e,
        st,
        attempt: ConnectAttempt.manual,
        isBle: device.isBle,
      );
      if (mounted) {
        await showConnectionFailedDialog(context, e, isBle: device.isBle);
      }
      if (mounted) Navigator.of(context).maybePop();
      return;
    }
    if (!mounted) {
      unawaited(guarded('[Logs] close after leaving', channel.close));
      return;
    }
    _attach(channel);
    _links.holdCli(
      channel,
      onChannel: _onChannel,
      onFailure: (e) => _notice(l10n.cliStartFailed('$e')),
    );
    await _enterCliReady();
  }

  void _attach(FlipperCliChannel channel) {
    _channel = channel;
    _connSub = channel.connection.listen(
      _onConnectionState,
      onDone: _onChannelLost,
    );
    _textSub = channel.text.listen(_onText);
  }

  void _onChannelLost() {
    final channel = _channel;
    if (!mounted || channel == null) return;
    final textSub = _textSub;
    if (textSub != null) {
      unawaited(guarded('[Logs] cancel text of lost channel', textSub.cancel));
    }
    _textSub = null;
    _connSub = null;
    _channel = null;
    unawaited(guarded('[Logs] close lost channel', channel.close));
    // The stream can end without a last state saying so.
    if (_ready) _markDisconnected();
  }

  void _onChannel(FlipperCliChannel channel) {
    if (!mounted) {
      unawaited(guarded('[Logs] close after leaving', channel.close));
      return;
    }
    _attach(channel);
    unawaited(guarded('[Logs] enter cli on restored channel', _enterCliReady));
  }

  Future<void> _enterCliReady() async {
    final channel = _channel;
    if (!mounted || channel == null || _entering) return;
    _entering = true;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (!mounted) return;
      await channel.write(_cliNudge);
    } catch (e, st) {
      LogService.error('[Logs] init nudge failed: $e\n$st');
      _notice(l10n.cliStartFailed('$e'));
      return;
    } finally {
      _entering = false;
    }
    if (!mounted) return;
    setState(() => _ready = true);
    // A reconnect lands here too, and picks the stream back up.
    if (_streaming) _fireAndShow(_startStream, 'start');
  }

  void _onConnectionState(FlipperConnectionState state) {
    if (!mounted) return;
    if (!state.cliReady && _ready) {
      _markDisconnected();
    } else if (state.cliReady && !_ready && (_channel?.isOpen ?? false)) {
      unawaited(guarded('[Logs] enter cli after reconnect', _enterCliReady));
    }
  }

  /// Leaves [_streaming] alone, so the stream picks up again on reconnect.
  void _markDisconnected() {
    _invalidate();
    _notice(l10n.cliDisconnected);
    setState(() => _ready = false);
  }

  /// Ends whatever start or stream is in flight: a start still waiting gives
  /// up, its deadline is off, and nothing more shows until the next start.
  int _invalidate() {
    _startTimer?.cancel();
    _buffer.stop();
    return ++_generation;
  }

  void _onText(String text) {
    if (text.contains('>:')) {
      final prompt = _prompt;
      if (prompt != null && !prompt.isCompleted) prompt.complete();
    }
    final wasEmpty = _buffer.isEmpty;
    if (!_buffer.add(text) || !mounted) return;
    // The top bar's Clear and Save only change when the log stops being empty.
    if (wasEmpty) {
      setState(() {});
    } else {
      _linesChanged.value++;
    }
  }

  /// Types `log <level>`, interrupting whatever the CLI is running first.
  ///
  /// The interrupt ends a stream already going and clears a half-typed line at
  /// an idle prompt; either way the CLI prints a fresh prompt, and the command
  /// waits for it. Sent together, the command's characters would land in the
  /// running `log`, which reads and drops one every 100 ms.
  Future<void> _startStream() async {
    final channel = _channel;
    if (!_ready || channel == null) return;
    final generation = _invalidate();
    final prompt = _prompt = Completer<void>();
    await channel.write(_ctrlC);
    // No prompt in time: type the command anyway. A CLI still busy drops it,
    // which the start deadline below reports.
    await prompt.future.timeout(_promptWait, onTimeout: () {});
    if (!mounted ||
        generation != _generation ||
        !_streaming ||
        !identical(_channel, channel)) {
      return;
    }
    _buffer.start();
    await channel.write(utf8.encode('log ${_level.argument}\r'));
    _startTimer = Timer(_startWait, () => _checkStarted(generation));
  }

  /// Neither a banner nor a log line came back: the CLI was busy and dropped
  /// the command, or refused it. The device's reply is not shown - a refusal
  /// prints the full list of levels - only that it did not start.
  void _checkStarted(int generation) {
    if (!mounted || generation != _generation || !_buffer.waitingForStart) {
      return;
    }
    _invalidate();
    LogService.caught('[Logs] the device did not start its log');
    _notice(l10n.logsNotStarted);
    setState(() => _streaming = false);
  }

  void _start() {
    setState(() => _streaming = true);
    _fireAndShow(_startStream, 'start');
  }

  void _stop() {
    _invalidate();
    setState(() => _streaming = false);
    final channel = _channel;
    if (!_ready || channel == null) return;
    _fireAndShow(() => channel.write(_ctrlC), 'ctrl-c');
  }

  void _setLevel(DeviceLogLevel level) {
    if (level == _level) return;
    setState(() => _level = level);
    if (_streaming) _fireAndShow(_startStream, 'restart');
  }

  void _clear() => setState(_buffer.clear);

  Future<void> _save() async {
    if (_saving || _buffer.isEmpty) return;
    setState(() => _saving = true);
    try {
      final bytes = utf8.encode(_buffer.export());
      final start = await pickerStart(PickerPlace.disk);
      if (!mounted) return;
      final savedTo = await FilePicker.saveFile(
        dialogTitle: l10n.logsSaveTitle,
        fileName: logFileName(DateTime.now()),
        bytes: bytes,
        initialDirectory: start,
      );
      // Every platform's picker has written the bytes by the time it answers.
      if (savedTo == null) return;
      // Only a desktop answers with a `file:` URI, a folder the next picker can
      // open in.
      if (savedTo.scheme == 'file') {
        await rememberPickedFile(PickerPlace.disk, savedTo.toFilePath());
      }
      if (mounted) {
        context.showNotification(l10n.logsSaved, type: QNotificationType.good);
      }
    } catch (e, st) {
      LogService.caught('[Logs] save failed: ${LogService.describe(e, st)}');
      if (mounted) {
        context.showNotification(
          l10n.fmFailedBecause(l10n.logsSaveFailed, _reasonOf(e)),
          type: QNotificationType.error,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// What a person can act on: a full disk or a denied folder, without the
  /// exception's type and path around it.
  static String _reasonOf(Object e) => switch (e) {
    FileSystemException(:final osError?) => osError.message,
    FileSystemException(:final message) => message,
    PlatformException(:final message?) => message,
    _ => '$e',
  };

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final atBottom = _scroll.offset >= _scroll.position.maxScrollExtent - 24;
    if (atBottom != _follow) setState(() => _follow = atBottom);
  }

  void _jumpToEnd() {
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final colors = context.appColors;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: QPageAppBar(
        client: _client,
        title: s.toolDeviceLogs,
        actions: [
          _streaming
              ? QPageAppBarAction(
                  tooltip: s.logsStop,
                  onPressed: _stop,
                  icon: const Icon(Icons.stop_circle_outlined),
                )
              : QPageAppBarAction(
                  tooltip: s.logsStart,
                  onPressed: _ready ? _start : null,
                  icon: const Icon(Icons.play_circle_outline),
                ),
          QPageAppBarAction(
            tooltip: s.commonClear,
            onPressed: _buffer.isEmpty ? null : _clear,
            icon: const Icon(Icons.delete_outline),
          ),
          QPageAppBarAction(
            tooltip: s.commonSave,
            onPressed: _buffer.isEmpty || _saving ? null : _save,
            icon: const Icon(Icons.save_alt),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Wrap(
              spacing: 8,
              children: [
                for (final level in DeviceLogLevel.values)
                  _levelChip(level, colors),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: ValueListenableBuilder<int>(
                valueListenable: _linesChanged,
                builder: (context, _, _) => _logView(colors),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _levelChip(DeviceLogLevel level, QAppColors colors) {
    final active = level == _level;
    return ChoiceChip(
      label: Text(_levelLabel(level)),
      selected: active,
      onSelected: (_) => _setLevel(level),
      selectedColor: colors.accent.withValues(alpha: 0.18),
      labelStyle: TextStyle(
        color: active ? colors.accent : colors.textPrimary,
        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
      ),
      side: BorderSide(color: active ? colors.accent : colors.divider),
    );
  }

  String _levelLabel(DeviceLogLevel level) => switch (level) {
    DeviceLogLevel.error => context.l10n.logsLevelError,
    DeviceLogLevel.warning => context.l10n.logsLevelWarning,
    DeviceLogLevel.info => context.l10n.logsLevelInfo,
  };

  Color _colorFor(DeviceLogLineKind kind, QAppColors colors) => switch (kind) {
    DeviceLogLineKind.error || DeviceLogLineKind.notice => colors.danger,
    DeviceLogLineKind.warning => Colors.amber.shade600,
    DeviceLogLineKind.verbose => colors.textMuted,
    DeviceLogLineKind.info || DeviceLogLineKind.plain => colors.textPrimary,
  };

  Widget _logView(QAppColors colors) {
    final lines = _buffer.lines;
    if (_follow && lines.length != _followedCount) {
      _followedCount = lines.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _follow) _jumpToEnd();
      });
    }
    final empty = _streaming
        ? context.l10n.logsWaiting
        : context.l10n.logsStopped;
    final styles = {
      for (final kind in DeviceLogLineKind.values)
        kind: TextStyle(
          color: _colorFor(kind, colors),
          fontStyle: kind == DeviceLogLineKind.notice
              ? FontStyle.italic
              : FontStyle.normal,
          fontSize: 11.5,
          height: 1.45,
          fontFamily: 'monospace',
        ),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.terminalBackground,
        borderRadius: BorderRadius.circular(kGroupedOuterRadius),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: lines.isEmpty
                ? Center(
                    child: Text(
                      empty,
                      style: TextStyle(
                        color: colors.textMuted,
                        fontSize: 12,
                        fontFamily: 'monospace',
                      ),
                    ),
                  )
                : Scrollbar(
                    controller: _scroll,
                    child: ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                      itemCount: lines.length,
                      itemBuilder: (context, index) {
                        final line = lines[index];
                        return Text(
                          line.text.isEmpty ? ' ' : line.text,
                          style: styles[line.kind],
                        );
                      },
                    ),
                  ),
          ),
          if (!_follow && lines.isNotEmpty)
            Positioned(
              right: 12,
              bottom: 12,
              child: FloatingActionButton.small(
                heroTag: 'device-logs-follow',
                backgroundColor: colors.accent,
                foregroundColor: colors.onAccent,
                onPressed: () {
                  setState(() => _follow = true);
                  _jumpToEnd();
                },
                child: const Icon(Icons.arrow_downward, size: 18),
              ),
            ),
        ],
      ),
    );
  }
}

/// `flipper-log-20261207-153012.txt`, from the local time of the save.
String logFileName(DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  return 'flipper-log-${at.year}${two(at.month)}${two(at.day)}'
      '-${two(at.hour)}${two(at.minute)}${two(at.second)}.txt';
}
