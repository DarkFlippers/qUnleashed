import '../../../../services/localization/l10n.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:xterm/xterm.dart';

import 'package:qunleashed/components/appbar.dart';

import '../../../../components/clipboard.dart';
import '../../../../components/dialogs/connection_error.dart';
import '../../../../components/dialogs/connection.dart';
import '../../../../components/notification.dart';
import '../../../../services/connection/connect_report.dart';
import '../../../../services/connection/link_service.dart';
import '../../../../services/guarded.dart';
import '../../../../services/logging.dart';
import '../save_text.dart';
import '../stalled_bar.dart';
import 'settings.dart';

const _kBackgroundColor = Color(0xFF000000);
const _kForegroundColor = Color(0xFFE0E0E0);

/// The bars above and below the terminal.
const _kBarColor = Color(0xFF161616);

/// `DeviceLogsPage` (tools/remote/logs) copies this page's session handling,
/// so a fix here belongs there too.
class CliPage extends StatefulWidget {
  const CliPage({
    super.key,
    required this.client,
    required this.links,
    this.settings,
  });

  /// The Flipper the session talks to. Required rather than defaulted: a CLI
  /// opened from one device must not end up on another. ADR 0002.
  final FlipperClient client;

  final LinkService links;

  /// Where the text size is remembered. The page makes its own when none is
  /// given, which is what the tools overview does; a test hands one in.
  final CliSettings? settings;

  @override
  State<CliPage> createState() => _CliPageState();
}

class _CliPageState extends State<CliPage> {
  late final FlipperClient _client = widget.client;
  late final LinkService _links = widget.links;
  final FocusNode _terminalFocusNode = FocusNode(debugLabel: 'cli-terminal');

  late final Terminal _terminal;
  late final TerminalController _terminalController;
  final ScrollController _scroll = ScrollController();

  late final CliSettings _settings = widget.settings ?? CliSettings();

  /// What the device said while text was selected, not yet drawn.
  ///
  /// Drawing it would move the text under the selection: a view at the bottom
  /// follows every new line, and a full scrollback drops its oldest line,
  /// which can be the one selected. So it waits, and is drawn the moment the
  /// selection goes - copied, cleared by a tap, or let go by typing. #594.
  final StringBuffer _held = StringBuffer();
  int _heldNewlines = 0;

  /// How many lines are in [_held], for the bar that says output is paused.
  final ValueNotifier<int> _heldLines = ValueNotifier(0);

  /// The most held text before the selection is let go anyway. A selection
  /// left in place beside a running `log` would otherwise hold it for good.
  static const int _heldLimit = 1 << 20;

  /// Whether text is selected, which is what the key row's Copy shows.
  bool _hasSelection = false;

  /// Whether the C key now held is one the page took as a copy key, so its
  /// repeats are not sent as ^C.
  bool _copyKeyHeld = false;

  /// Read when a menu opens, to turn Save off; nothing on the page shows it.
  bool _saving = false;

  /// The style the terminal was last handed, kept so a rebuild hands it the
  /// same one: `TerminalStyle` has no `==`, and a new one each build relaid
  /// out the whole terminal.
  TerminalStyle? _style;

  FlipperCliChannel? _channel;
  StreamSubscription<String>? _textSub;
  StreamSubscription<FlipperConnectionState>? _connSub;

  bool _ready = false;
  bool _busy = false;
  bool _entering = false;
  bool _awaitingInterrupt = false;

  /// Whether the terminal has already said that a write did not arrive.
  ///
  /// One line, not one per keystroke. Clearing [_ready] instead would stop new
  /// input but not the writes already in flight — on Android a write can sit
  /// for ten seconds before it rejects, so a whole burst fails at once. It would
  /// not be this field's to say either: a failed write is no word on the
  /// session, and one that has really gone raises a disconnect, which
  /// [_onConnectionState] acts on. A page that shut itself down here with the
  /// session still up would stay dead, with nothing on screen saying how to
  /// revive it.
  ///
  /// Cleared when the device says anything, since that proves the link works
  /// and makes the next failure news again.
  bool _writeFailureShown = false;

  static final Uint8List _ctrlC = Uint8List.fromList(const [0x03]);
  static final Uint8List _cliNudge = Uint8List.fromList(const [0x01]);

  @override
  void initState() {
    super.initState();
    _terminal = _CliTerminal(
      maxLines: 10000,
      onOutput: _onTerminalOutput,
      onResize: _onResize,
      platform: _platform,
    );
    // No taps as mouse input: output that turns mouse reporting on - a file
    // shown with `storage read` - would have every tap type escape codes at
    // the Flipper's prompt, which has no mouse. And a finger's tap asks for
    // the keyboard on its lift, which xterm does not hand the view when the
    // tap went to the terminal: a tap would no longer bring it up.
    _terminalController = TerminalController(
      pointerInputs: const PointerInputs.none(),
    )..addListener(_onSelectionChanged);
    _settings.addListener(_onSettingsChanged);
    unawaited(guarded('[CLI] load text size', _settings.load));
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  /// Says something in the terminal itself, on its own line and in red.
  ///
  /// The one surface the user is actually looking at. Everything below used to
  /// reach `LogService` only, which drew nothing at all in a release build —
  /// and since #89 keeps the error in a buffer instead, still nothing the user
  /// sees while it is happening. A terminal that silently eats keystrokes is
  /// indistinguishable from a Flipper that has hung.
  ///
  /// It does not wait behind a selection the way the device's output does
  /// (see [_held]): it lets go of a selection first, which draws everything
  /// the selection held, and then draws itself, so a link that went down is
  /// not hidden behind text the user picked.
  ///
  /// Not a `QNotification`, which is how the rest of the app reports a failure:
  /// a toast that dismisses itself after two seconds and closes the one before
  /// it is the wrong shape here. A terminal's errors belong in the scrollback,
  /// beside the output they interrupted, for as long as the output lasts.
  ///
  /// Control characters are stripped from [message] before it goes in. It
  /// carries exception text, and that in turn carries driver and OS strings —
  /// anything holding an escape byte would otherwise break out of the colour
  /// and drive the emulator.
  void _notice(String message) {
    _terminalController.clearSelection();
    _terminal.write(
      '\r\n\x1b[31m${message.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ')}'
      '\x1b[0m\r\n',
    );
  }

  /// Sends something the user is waiting on, and says so when it does not
  /// arrive.
  ///
  /// This page is where the sync-versus-async split that shaped [guarded] came
  /// from. `FlipperClient.writeCliBytes` is not async, so a session that is
  /// already gone throws before there is a future to attach a handler to, while
  /// a session whose transport has been torn down, one already back in RPC
  /// mode, and the write itself all reject instead. The first two both read
  /// "No active transport", so which of them happened is easy to mistake; the
  /// `task()` call inside [guarded]'s `try` puts all four in one place.
  void _fireAndShow(Future<void> Function() send, String what) =>
      unawaited(guarded('[CLI] $what', send, onFailure: _reportWriteFailure));

  void _reportWriteFailure(Object error) {
    if (!mounted || _writeFailureShown) return;
    _writeFailureShown = true;
    _notice(l10n.cliWriteFailed('$error'));
  }

  @override
  void dispose() {
    _textSub?.cancel();
    _connSub?.cancel();
    _links.releaseCli();

    // dispose() cannot be async, so there is nowhere to await either of these
    // and no UI left to report into if they fail. Best effort, logged.
    //
    // The interrupt goes first and the close waits for it. Unsequenced, the
    // two raced: the RPC switch inside close flips mode partway through, so
    // the ctrl-c either arrived after it and died on "Cannot send CLI bytes
    // while in RPC mode" - logged as though the cable had been pulled - or
    // landed as a stray 0x03 inside an RPC stream.
    //
    // The wait is bounded because the write need not ever finish: desktop USB
    // hands it to an isolate and waits on a completer with no timeout of its
    // own, where Android's has ten seconds. Bounding it narrows the race
    // rather than closing it, since a timeout abandons the wait without
    // cancelling the write - the bytes are still in the transport's pump and
    // can still land late. Holding the close open for the life of the process
    // is the worse trade. Note for tests: a dispose with a write in flight
    // leaves this timer pending, so they have to pump past it.
    final channel = _channel;
    final awaitingInterrupt = _awaitingInterrupt;

    Future<void> teardown() async {
      if (channel == null) return;
      if (awaitingInterrupt) {
        // The bound is inside the task rather than around guarded, so a
        // TimeoutException is reported like any other failure here.
        await guarded(
          '[CLI] ctrl-c on dispose',
          () => channel.write(_ctrlC).timeout(const Duration(seconds: 2)),
        );
      }
      // The channel is bound to the session this page opened, so a fresh CLI
      // page on another device is never handed back to RPC under itself.
      await guarded('[CLI] leaving cli mode', channel.close);
    }

    unawaited(guarded('[CLI] teardown', teardown));
    _terminalController.dispose();
    _settings.removeListener(_onSettingsChanged);
    if (widget.settings == null) _settings.dispose();
    _heldLines.dispose();
    _scroll.dispose();
    _terminalFocusNode.dispose();
    super.dispose();
  }

  TerminalTargetPlatform get _platform {
    if (kIsWeb) return TerminalTargetPlatform.unknown;
    if (Platform.isAndroid) return TerminalTargetPlatform.android;
    if (Platform.isIOS) return TerminalTargetPlatform.ios;
    if (Platform.isWindows) return TerminalTargetPlatform.windows;
    if (Platform.isMacOS) return TerminalTargetPlatform.macos;
    if (Platform.isLinux) return TerminalTargetPlatform.linux;
    return TerminalTargetPlatform.unknown;
  }

  void _onTerminalOutput(String data) {
    // Typing lets go of a selection that is holding output back, because the
    // echo of what was typed is part of what it holds. It does so before the
    // readiness check, so a key does the same to a selection whether or not
    // the session can take it.
    if (_terminalController.selection != null) {
      _terminalController.clearSelection();
    }
    final channel = _channel;
    if (!_ready || channel == null) return;
    // utf8.encode returns a Uint8List already; wrapping it in
    // Uint8List.fromList copied the buffer once per keystroke.
    final bytes = utf8.encode(data);
    _fireAndShow(() => channel.write(bytes), 'write');
  }

  Future<void> _bootstrap() async {
    if (_busy) return;
    _busy = true;
    try {
      final device = _client.connectedDevice;
      if (device == null || !device.isUsb) {
        await _promptForDevice();
        return;
      }
      await _openChannel(device);
    } catch (e, st) {
      // Everything the inner handlers do not already report: a throw out of
      // the connection dialog, a Navigator error, setState on a dead element -
      // or _showConnectionFailedDialog itself failing, which is the bad one.
      // That downgrades a connection error the user never saw to a log line
      // and leaves the page mounted, black and not ready, with nothing to do
      // but back out. The stack is what separates those from one another.
      LogService.error('[CLI] bootstrap failed: $e\n$st');
      if (mounted) _notice(l10n.cliStartFailed('$e'));
    } finally {
      _busy = false;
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

  /// One call whatever the link is in: no session opens one, a session in RPC
  /// is switched over, a session already in CLI is used as it is.
  Future<void> _openChannel(FlipperDevice device) async {
    final FlipperCliChannel channel;
    try {
      channel = await _client.openCli(device);
    } catch (e, st) {
      LogService.error('[CLI] open failed: $e\n$st');
      // Into the terminal before the dialog, not after: if the dialog itself
      // throws, this is the only place the real reason survives - the outer
      // catch would otherwise draw the dialog's failure instead.
      if (mounted) _notice(l10n.cliStartFailed('$e'));
      // Before the dialog, for the reason the notice above goes first: the
      // dialog is the half of this that can fail on its own.
      reportConnectFailure(
        e,
        st,
        attempt: ConnectAttempt.manual,
        isBle: device.isBle,
      );
      await _showConnectionFailedDialog(device, e);
      if (mounted) {
        Navigator.of(context).maybePop();
      }
      return;
    }
    if (!mounted) {
      unawaited(guarded('[CLI] close after leaving', channel.close));
      return;
    }
    _attach(channel);
    _links.holdCli(
      channel,
      onChannel: _onChannel,
      onFailure: (e) {
        if (mounted) _notice(l10n.cliStartFailed('$e'));
      },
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
      unawaited(guarded('[CLI] cancel text of lost channel', textSub.cancel));
    }
    _textSub = null;
    _connSub = null;
    _channel = null;
    _awaitingInterrupt = false;
    unawaited(guarded('[CLI] close lost channel', channel.close));
  }

  void _onChannel(FlipperCliChannel channel) {
    if (!mounted) {
      unawaited(guarded('[CLI] close after leaving', channel.close));
      return;
    }
    _attach(channel);
    unawaited(guarded('[CLI] enter cli on restored channel', _enterCliReady));
  }

  Future<void> _showConnectionFailedDialog(
    FlipperDevice device,
    Object error,
  ) async {
    if (!mounted) return;
    await showConnectionFailedDialog(context, error, isBle: device.isBle);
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
      // Ready is claimed after the nudge lands, not before it is sent. Claimed
      // first, a nudge that failed left a black terminal that took every
      // keystroke and posted it into a session that had never been opened.
      LogService.error('[CLI] init nudge failed: $e\n$st');
      if (mounted) _notice(l10n.cliStartFailed('$e'));
      return;
    } finally {
      _entering = false;
    }
    // The write is a second suspension point, and the page can be backed out
    // of while it is in flight. Without this the setState below throws
    // "called after dispose()", which unwinds all the way to _bootstrap's
    // catch and is reported there as a bootstrap failure.
    if (!mounted) return;
    setState(() {
      _ready = true;
    });
    // After the session is known good, not before it is opened: registered
    // ahead of any setState, this asked for focus on a terminal that might
    // never accept anything.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _terminalFocusNode.requestFocus();
    });
  }

  void _onConnectionState(FlipperConnectionState state) {
    if (!mounted) return;
    // Losing CLI, not just losing the link. A session switched to RPC under
    // this page - FlipperConnectionEvent.modeChanged - leaves it connected to a
    // stream that is no longer text, and a terminal that silently swallows
    // keystrokes is worse than one that says why it stopped. Asking cliReady
    // rather than watching for that event also covers the case where it was
    // raised before this page subscribed.
    //
    // The other direction needs no handling of its own: the firmware has no
    // RPC-to-CLI switch, so going that way tears the session down and arrives
    // as a real disconnect, which fails this check too.
    if (!state.cliReady && _ready) {
      // One line here explains every failure that would otherwise follow it,
      // and without it the terminal simply stops answering.
      _notice(l10n.cliDisconnected);
      setState(() {
        _ready = false;
      });
    } else if (state.cliReady && !_ready && (_channel?.isOpen ?? false)) {
      unawaited(guarded('[CLI] enter cli after reconnect', _enterCliReady));
    }
  }

  void _onText(String text) {
    _awaitingInterrupt = !text.contains('>:');
    // The device answered, so the link works and the next write that does not
    // arrive is news again rather than more of the same failure.
    _writeFailureShown = false;
    _show(text);
  }

  /// Draws [text], or holds it while text is selected - see [_held].
  void _show(String text) {
    if (_terminalController.selection == null) {
      _terminal.write(text);
      return;
    }
    _held.write(text);
    _heldNewlines += '\n'.allMatches(text).length;
    _heldLines.value = _heldNewlines + (text.endsWith('\n') ? 0 : 1);
    if (_held.length > _heldLimit) _terminalController.clearSelection();
  }

  void _releaseHeld() {
    if (_held.isEmpty) return;
    final text = _held.toString();
    _held.clear();
    _heldNewlines = 0;
    _heldLines.value = 0;
    _terminal.write(text);
  }

  void _onSelectionChanged() {
    final selected = _terminalController.selection != null;
    if (!selected) _releaseHeld();
    if (selected != _hasSelection && mounted) {
      setState(() => _hasSelection = selected);
    }
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  /// A view that got shorter can pop the line a selection is on, and the
  /// controller is not told: the Paused bar would stay up over output that
  /// never comes, and the key row's Copy would stay on. Nothing else here
  /// loses a selection that way - output waits while text is selected, so no
  /// line is pushed out from under one. Checked after the frame: this is called
  /// before the buffer is resized, so the selection is still there now, and
  /// the resize runs inside layout, where letting go of the selection - which
  /// writes to the buffer - has no business.
  void _onResize(int width, int height, int pixelWidth, int pixelHeight) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onSelectionChanged();
    });
  }

  /// Wipes the screen and the scrollback, as the Flipper's own Ctrl+L does, so
  /// Copy all and Save afterwards hold only what came after. Anything held for
  /// a selection is let go first and wiped with the rest.
  void _clearOutput() {
    _terminalController.clearSelection();
    _terminal.write('\x1b[2J\x1b[3J\x1b[H');
    _terminalFocusNode.requestFocus();
  }

  /// Selects from the first line of the scrollback to the cursor's.
  ///
  /// Not to the last row of the screen: a view that loses height pops the
  /// rows below the cursor, which would take a selection ending on one with
  /// them. Below the cursor there is normally nothing; the list Tab offers is
  /// drawn there, and is left out.
  void _selectAll() {
    final buffer = _terminal.buffer;
    _terminalController.setSelection(
      buffer.createAnchor(0, 0),
      buffer.createAnchor(_terminal.viewWidth, buffer.absoluteCursorY),
      mode: SelectionMode.line,
    );
  }

  void _copySelection() => _copyText(_selectedText());

  /// Copies [text], what [_selectedText] read, and lets go of the selection,
  /// which also draws what it held.
  void _copyText(String? text) {
    if (text == null) return;
    _terminalController.clearSelection();
    if (text.trim().isEmpty) {
      // Said, because the clipboard keeps what it held, and the next Paste
      // would type that.
      context.showNotification(l10n.cliNothingToCopy);
      return;
    }
    _putOnClipboard(text);
  }

  /// What is selected, without the empty rows a selection dragged past the
  /// last line carries; null when nothing is.
  String? _selectedText() {
    final selection = _terminalController.selection;
    if (selection == null) return null;
    final text = _terminal.buffer.getText(selection);
    // Not a regex: on a whole scrollback, `\n+$` cost more than reading it.
    var end = text.length;
    while (end > 0 && text.codeUnitAt(end - 1) == 0x0A) {
      end--;
    }
    return text.substring(0, end);
  }

  void _copyAll() {
    _terminalController.clearSelection();
    _putOnClipboard(_transcript());
  }

  /// Everything the terminal holds, scrollback included, without the empty
  /// rows below the last line.
  ///
  /// The range is given because xterm's default one ends a cell short: a
  /// full last row lost its last character.
  String _transcript() {
    final buffer = _terminal.buffer;
    return buffer
        .getText(
          BufferRangeLine(
            CellOffset(0, 0),
            CellOffset(_terminal.viewWidth, buffer.height - 1),
          ),
        )
        .trimRight();
  }

  /// Whether [_transcript] would hold anything, without building it: a menu
  /// asks on every open, and the prompt is normally on the bottom screen.
  bool _hasOutput() {
    final lines = _terminal.buffer.lines;
    for (var i = lines.length - 1; i >= 0; i--) {
      if (lines[i].getText().trim().isNotEmpty) return true;
    }
    return false;
  }

  /// A refusal names Save to file, because the copy most likely to be
  /// refused is a whole scrollback - Copy all, or Select all and Copy - and
  /// Android carries it in one transaction capped near a megabyte, which a
  /// file does not have.
  void _putOnClipboard(String text) {
    if (text.isEmpty) return;
    unawaited(
      guarded(
        '[CLI] copy',
        () => copyTextToClipboard(
          context,
          text,
          failedMessage: l10n.cliCopyFailed,
        ),
      ),
    );
  }

  void _paste() => unawaited(guarded('[CLI] paste', _pasteFromClipboard));

  Future<void> _pasteFromClipboard() async {
    final String? text;
    try {
      final reader = await SystemClipboard.instance?.read();
      text = await reader?.readValue(Formats.plainText);
    } on PlatformException catch (e) {
      LogService.caught('[CLI] paste failed: $e');
      if (mounted) {
        context.showNotification(
          l10n.cliPasteFailed(failureReason(e)),
          type: QNotificationType.error,
        );
      }
      return;
    }
    if (!mounted || text == null || text.isEmpty) return;
    // Through the terminal rather than straight to the channel, so it goes
    // the way a typed key does: readiness, line endings, the selection.
    _terminal.paste(text);
    _jumpToBottom();
  }

  Future<void> _saveTranscript() async {
    _terminalController.clearSelection();
    _saving = true;
    try {
      await saveTextToPickedFile(
        context,
        text: '${_transcript()}\n',
        fileName: stampedFileName('flipper-cli', DateTime.now()),
        dialogTitle: l10n.cliSaveTitle,
        savedMessage: l10n.cliSaved,
        failedMessage: l10n.cliSaveFailed,
        logTag: '[CLI]',
      );
    } finally {
      _saving = false;
    }
  }

  /// A key the phone's keyboard does not have, sent as the terminal would
  /// send it from a real one.
  void _sendKey(TerminalKey key) {
    if (!_ready) return;
    _terminal.keyInput(key);
    _jumpToBottom();
  }

  void _jumpToBottom() {
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
  }

  double get _fontSize =>
      _settings.fontSize ?? CliSettings.defaultFontSize(touch: _touchPlatform);

  void _stepFontSize(int step) {
    final next = (_fontSize + step).clamp(
      CliSettings.minFontSize,
      CliSettings.maxFontSize,
    );
    if (next == _fontSize) return;
    // A new size can take rows from the view, which can pop the line a
    // selection is on without a word to the controller; and a selection made
    // at one size is rarely the one wanted at the next.
    _terminalController.clearSelection();
    unawaited(
      guarded(
        '[CLI] remember text size',
        () => _settings.rememberFontSize(next),
      ),
    );
  }

  TerminalStyle _styleFor(double size) {
    final style = _style;
    if (style != null && style.fontSize == size) return style;
    return _style = TerminalStyle(
      fontSize: size,
      fontFamily: _monospaceFontFamily,
      fontFamilyFallback: _monospaceFallback,
    );
  }

  /// Copy, paste and select all, on the keys a desktop does them with.
  ///
  /// Ctrl+C copies a selection and sends ^C otherwise, as Windows Terminal
  /// does: before #594 it always went to the Flipper, which stopped whatever
  /// was running and left the clipboard as it was. Ctrl+Shift+C still copies,
  /// and on Apple it is Cmd+C, with Ctrl+C always the interrupt. Ctrl+A (Cmd+A)
  /// selects from the top of the scrollback to the cursor's line, where
  /// xterm's selected one screen.
  ///
  /// Ctrl+V and Ctrl+Shift+V (Cmd+V) paste through [_paste], which says when
  /// the clipboard cannot be read; xterm's own paste let the error go
  /// unheard. While the session cannot take input they do nothing, as Paste
  /// in the key row and the menus is off then.
  ///
  /// Ctrl+Alt is AltGr on Windows, which types a letter (ą is AltGr+A on a
  /// Polish layout), so it is left alone.
  ///
  /// This is the whole keymap: the view is given no shortcuts of its own, so
  /// a key let through here goes to the Flipper and nowhere else.
  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyUpEvent) {
      if (key == LogicalKeyboardKey.keyC) _copyKeyHeld = false;
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final primary = _applePlatform ? keys.isMetaPressed : keys.isControlPressed;
    if (!primary || keys.isAltPressed) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.keyC) {
      // A held key repeats, and the repeats of the press that copied find
      // nothing selected - they would reach the Flipper as ^C.
      if (event is KeyRepeatEvent) {
        return _copyKeyHeld ? KeyEventResult.handled : KeyEventResult.ignored;
      }
      // Cmd+C and Ctrl+Shift+C only ever copy: with nothing selected they do
      // nothing, and over blank space they say there was nothing to copy.
      // Ctrl+C copies text, and is the interrupt otherwise - blank space
      // included, which a click that moved a few pixels selects; the ^C it
      // types lets go of the selection.
      final text = _selectedText();
      _copyKeyHeld =
          _applePlatform ||
          keys.isShiftPressed ||
          (text != null && text.trim().isNotEmpty);
      if (!_copyKeyHeld) return KeyEventResult.ignored;
      _copyText(text);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyV) {
      if (event is KeyDownEvent && _ready) _paste();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyA && !keys.isShiftPressed) {
      if (event is KeyDownEvent) _selectAll();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _openContextMenu(TapDownDetails details, CellOffset _) => unawaited(
    guarded(
      '[CLI] context menu',
      () => _showContextMenu(details.globalPosition),
    ),
  );

  Future<void> _showContextMenu(Offset at) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final choice = await showMenu<_CliAction>(
      context: context,
      position: RelativeRect.fromRect(
        at & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        for (final action in const [
          _CliAction.copy,
          _CliAction.paste,
          _CliAction.selectAll,
          _CliAction.copyAll,
          _CliAction.clear,
        ])
          _menuItem(action),
      ],
    );
    if (choice != null && mounted) _run(choice);
  }

  PopupMenuItem<_CliAction> _menuItem(_CliAction action) {
    final s = context.l10n;
    return PopupMenuItem<_CliAction>(
      value: action,
      enabled: switch (action) {
        _CliAction.copy => _terminalController.selection != null,
        _CliAction.paste => _ready,
        // An empty session is nothing to copy, and saving one would write
        // a file holding a single newline.
        _CliAction.copyAll => _hasOutput(),
        _CliAction.save => !_saving && _hasOutput(),
        _CliAction.selectAll || _CliAction.clear => true,
      },
      child: Text(switch (action) {
        _CliAction.copy => s.commonCopy,
        _CliAction.paste => s.cliPaste,
        _CliAction.selectAll => s.cliSelectAll,
        _CliAction.copyAll => s.cliCopyAll,
        _CliAction.save => s.cliSaveToFile,
        _CliAction.clear => s.commonClear,
      }),
    );
  }

  void _run(_CliAction action) => switch (action) {
    _CliAction.copy => _copySelection(),
    _CliAction.paste => _paste(),
    _CliAction.selectAll => _selectAll(),
    _CliAction.copyAll => _copyAll(),
    _CliAction.save => unawaited(guarded('[CLI] save', _saveTranscript)),
    _CliAction.clear => _clearOutput(),
  };

  void _sendCtrlC() {
    final channel = _channel;
    if (!_ready || channel == null) return;
    // As a typed Ctrl+C does, so what the Flipper answers is not held
    // behind a selection. Not through the terminal, so a failure is logged
    // as this button's.
    _terminalController.clearSelection();
    _fireAndShow(() => channel.write(_ctrlC), 'ctrl-c');
    _terminalFocusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final touch = _touchPlatform;
    return Scaffold(
      backgroundColor: _kBackgroundColor,
      appBar: QPageAppBar(
        client: _client,
        title: 'CLI',
        backgroundColor: _kBackgroundColor,
        foregroundColor: Colors.white,
        actions: [
          QPageAppBarAction(
            tooltip: context.l10n.cliSendCtrlC,
            onPressed: _ready ? _sendCtrlC : null,
            icon: const Icon(Icons.stop_circle_outlined),
          ),
          QPageAppBarAction(
            tooltip: context.l10n.commonClear,
            onPressed: _clearOutput,
            icon: const Icon(Icons.delete_outline),
          ),
          PopupMenuButton<_CliAction>(
            onSelected: _run,
            itemBuilder: (context) => [
              _menuItem(_CliAction.selectAll),
              _menuItem(_CliAction.copyAll),
              _menuItem(_CliAction.save),
              const PopupMenuDivider(),
              _TextSizeEntry(
                settings: _settings,
                size: () => _fontSize,
                onStep: _stepFontSize,
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          CliStalledBar(
            links: _links,
            background: _kBarColor,
            foreground: _kForegroundColor,
            action: Colors.white,
          ),
          Expanded(
            // The key row below takes the bottom inset, so the terminal and
            // the Paused bar over it do not pad for it as well.
            child: MediaQuery.removePadding(
              context: context,
              removeBottom: touch,
              child: Stack(
                children: [
                  Positioned.fill(child: _terminalView(touch)),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: _heldBanner(),
                  ),
                ],
              ),
            ),
          ),
          if (touch) _keyRow(),
        ],
      ),
    );
  }

  Widget _terminalView(bool touch) {
    return TerminalView(
      _terminal,
      controller: _terminalController,
      scrollController: _scroll,
      focusNode: _terminalFocusNode,
      autofocus: true,
      backgroundOpacity: 1.0,
      padding: EdgeInsets.all(touch ? 4.0 : 8.0),
      cursorType: TerminalCursorType.block,
      alwaysShowCursor: true,
      keyboardType: TextInputType.text,
      hardwareKeyboardOnly: !touch,
      onKeyEvent: _onKeyEvent,
      shortcuts: const {},
      onSecondaryTapDown: _openContextMenu,
      theme: _terminalTheme,
      textStyle: _styleFor(_fontSize),
    );
  }

  Widget _heldBanner() {
    return ValueListenableBuilder<int>(
      valueListenable: _heldLines,
      builder: (context, lines, _) {
        if (lines == 0) return const SizedBox.shrink();
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Center(
              child: Material(
                color: const Color(0xF0303030),
                shape: const StadiumBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: _terminalController.clearSelection,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.pause_circle_outline,
                          size: 16,
                          color: _kForegroundColor,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            context.l10n.cliHeldOutput(lines),
                            style: const TextStyle(
                              color: _kForegroundColor,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// The keys a phone's keyboard does not have, and copy and paste.
  ///
  /// The Flipper's shell keeps the last nine commands behind Up and Down and
  /// completes a command on Tab, and Esc closes the list it offers; none of
  /// them is on a phone's keyboard. Copy is here because a long-press selects
  /// and nothing else on a phone would copy what it selected.
  ///
  /// Out of focus traversal, so a tap leaves focus - and the keyboard - with
  /// the terminal.
  Widget _keyRow() {
    final s = context.l10n;
    return ExcludeFocus(
      child: Material(
        color: _kBarColor,
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 44,
            child: Row(
              children: [
                _keyCapButton('Esc', TerminalKey.escape),
                _keyCapButton('Tab', TerminalKey.tab),
                for (final (icon, tooltip, key) in [
                  (Icons.keyboard_arrow_up, s.cliKeyUp, TerminalKey.arrowUp),
                  (
                    Icons.keyboard_arrow_down,
                    s.cliKeyDown,
                    TerminalKey.arrowDown,
                  ),
                  (
                    Icons.keyboard_arrow_left,
                    s.cliKeyLeft,
                    TerminalKey.arrowLeft,
                  ),
                  (
                    Icons.keyboard_arrow_right,
                    s.cliKeyRight,
                    TerminalKey.arrowRight,
                  ),
                ])
                  _rowIconButton(
                    icon,
                    tooltip,
                    _ready ? () => _sendKey(key) : null,
                  ),
                _rowIconButton(
                  Icons.copy,
                  s.commonCopy,
                  _hasSelection ? _copySelection : null,
                ),
                _rowIconButton(
                  Icons.content_paste,
                  s.cliPaste,
                  _ready ? _paste : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// A key named by its label, which is the key's own name and not
  /// translated - like the "Ctrl+C" inside `cliSendCtrlC`.
  Widget _keyCapButton(String label, TerminalKey key) {
    return Expanded(
      child: TextButton(
        onPressed: _ready ? () => _sendKey(key) : null,
        style: TextButton.styleFrom(
          foregroundColor: _kForegroundColor,
          padding: EdgeInsets.zero,
          shape: const RoundedRectangleBorder(),
        ),
        child: Text(
          label,
          style: const TextStyle(fontFamily: _monospaceFontFamily),
        ),
      ),
    );
  }

  Widget _rowIconButton(
    IconData icon,
    String tooltip,
    VoidCallback? onPressed,
  ) {
    return Expanded(
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        color: _kForegroundColor,
        icon: Icon(icon, size: 22),
      ),
    );
  }
}

/// What the overflow and right-click menus can do.
enum _CliAction { copy, paste, selectAll, copyAll, save, clear }

/// The text size row of the overflow menu: smaller, the size, larger.
///
/// An entry rather than two items, so stepping through sizes does not close
/// the menu at every step.
class _TextSizeEntry extends PopupMenuEntry<_CliAction> {
  const _TextSizeEntry({
    required this.settings,
    required this.size,
    required this.onStep,
  });

  /// Listened to, so the size shown follows a step.
  final CliSettings settings;
  final double Function() size;
  final ValueChanged<int> onStep;

  @override
  double get height => kMinInteractiveDimension;

  @override
  bool represents(_CliAction? value) => false;

  @override
  State<_TextSizeEntry> createState() => _TextSizeEntryState();
}

class _TextSizeEntryState extends State<_TextSizeEntry> {
  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return ListenableBuilder(
      listenable: widget.settings,
      builder: (context, _) {
        final size = widget.size();
        return Padding(
          padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
          child: Row(
            children: [
              Expanded(child: Text(s.cliTextSize)),
              IconButton(
                tooltip: s.cliTextSmaller,
                onPressed: size > CliSettings.minFontSize
                    ? () => widget.onStep(-1)
                    : null,
                icon: const Icon(Icons.remove),
              ),
              SizedBox(
                width: 28,
                child: Text('${size.round()}', textAlign: TextAlign.center),
              ),
              IconButton(
                tooltip: s.cliTextLarger,
                onPressed: size < CliSettings.maxFontSize
                    ? () => widget.onStep(1)
                    : null,
                icon: const Icon(Icons.add),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _CliTerminal extends Terminal {
  _CliTerminal({
    super.maxLines,
    super.onOutput,
    super.onResize,
    super.platform,
  });

  /// Text, as opposed to a key the terminal translates: every paste the app
  /// makes (the key row's, the menus', Ctrl+V's) comes through here, and so
  /// does whatever a keyboard commits - a paste from a phone keyboard's own
  /// clipboard strip, or an Enter it sends as `\n`. Enter, the arrows and
  /// Ctrl with a letter go out through `keyInput` and are not turned, so
  /// Ctrl+J still sends LF.
  @override
  void textInput(String text) => super.textInput(_crLineEndings(text));

  /// Never bracketed: output that turns on bracketed paste (ESC[?2004h) can
  /// reach the screen - a file shown with `storage read` - and the Flipper's
  /// shell would type the brackets' `00~` as text. Upstream also skipped
  /// [textInput] when bracketing, which is where the line endings are
  /// turned.
  @override
  void paste(String text) => textInput(text);

  @override
  void writeChar(int char) {
    if (insertMode) insertBlankChars(1);
    super.writeChar(char);
  }
}

/// A phone or a tablet: a finger selects, the keyboard is on screen, and the
/// key row is shown.
///
/// Read off `defaultTargetPlatform` rather than `Platform`, so a test can put
/// a desktop under the page.
bool get _touchPlatform => switch (defaultTargetPlatform) {
  TargetPlatform.android ||
  TargetPlatform.iOS ||
  TargetPlatform.fuchsia => true,
  TargetPlatform.linux ||
  TargetPlatform.macOS ||
  TargetPlatform.windows => false,
};

/// Where Cmd is the copy key and Ctrl+C is always the interrupt.
bool get _applePlatform => switch (defaultTargetPlatform) {
  TargetPlatform.iOS || TargetPlatform.macOS => true,
  _ => false,
};

/// The Flipper's shell runs a line on CR and drops LF unseen
/// (`cli_shell_line.c`), so a pasted block with LF line endings - every
/// clipboard but Windows' - arrived as one line with its commands run
/// together. CR LF becomes one CR, not two, or every pasted line would be
/// followed by an empty one.
///
/// The cost: a block pasted into `storage write`, which keeps every byte it
/// is sent, is saved with CR line endings.
String _crLineEndings(String data) =>
    data.replaceAll('\r\n', '\r').replaceAll('\n', '\r');

const String _monospaceFontFamily = 'monospace';

const List<String> _monospaceFallback = [
  'Cascadia Mono',
  'Consolas',
  'Courier New',
  'Menlo',
  'Monaco',
  'DejaVu Sans Mono',
  'Liberation Mono',
  'Roboto Mono',
  'monospace',
];

const TerminalTheme _terminalTheme = TerminalTheme(
  cursor: _kForegroundColor,
  selection: Color(0x66BBBBBB),
  foreground: _kForegroundColor,
  background: _kBackgroundColor,
  black: Color(0xFF000000),
  red: Color(0xFFE06C75),
  green: Color(0xFF98C379),
  yellow: Color(0xFFE5C07B),
  blue: Color(0xFF61AFEF),
  magenta: Color(0xFFC678DD),
  cyan: Color(0xFF56B6C2),
  white: Color(0xFFD0D0D0),
  brightBlack: Color(0xFF5C6370),
  brightRed: Color(0xFFE06C75),
  brightGreen: Color(0xFF98C379),
  brightYellow: Color(0xFFE5C07B),
  brightBlue: Color(0xFF61AFEF),
  brightMagenta: Color(0xFFC678DD),
  brightCyan: Color(0xFF56B6C2),
  brightWhite: Color(0xFFFFFFFF),
  searchHitBackground: Color(0xFF888888),
  searchHitBackgroundCurrent: Color(0xFFFFFFFF),
  searchHitForeground: Color(0xFF000000),
);
