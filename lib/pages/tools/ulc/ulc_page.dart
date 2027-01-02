import 'dart:async';
import 'dart:math';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import '../../../components/fit_text.dart';
import '../../../components/clipboard.dart';
import '../../../components/dialogs/confirm.dart';
import '../../../components/format.dart';
import '../../../components/notification.dart';
import '../../../components/sensitive_surface.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/progress_throttle.dart';
import '../../../services/storage/key_dict_storage.dart';
import '../../../theme/theme.dart';
import 'ulc_controller.dart';
import 'ulc_files.dart';
import 'ulc_recoverer.dart';

/// Recovers the 2TDEA key of a counterfeit Ultralight-C from the challenges the
/// Flipper collected while erasing it, and sends the answer back.
///
/// The card is already erased by the time anything here runs - that is what the
/// firmware did to collect the challenges - so this page is the only way the key
/// comes back. Nothing on it deletes a challenge file: the firmware does that
/// itself, after it has written the key onto the card and proved it.
class UlcPage extends StatefulWidget {
  const UlcPage({
    super.key,
    required this.client,
    this.recoverer,
    this.throttle,
  });

  /// The Flipper this run belongs to. Required rather than defaulted: the route
  /// builder is handed a context with a DeviceScope above it, so a default
  /// would only hide which device a recovery ran against. ADR 0002.
  final FlipperClient client;

  /// The engine, for a widget test. Production leaves it null and the
  /// controller builds the native one; a test passes a fake, because a search
  /// that comes back `engineFault` never reaches the Save button and the whole
  /// chain behind it is then unreachable from the page.
  @visibleForTesting
  final UlcRecoverer? recoverer;

  /// The progress gate, for a widget test. The default one has a 150 ms floor
  /// measured on a real `Stopwatch`, which a test cannot advance by pumping -
  /// so a test driving a search faster than real time would see every report
  /// dropped, which is indistinguishable from the bars never moving.
  @visibleForTesting
  final ProgressThrottle? throttle;

  @override
  State<UlcPage> createState() => _UlcPageState();
}

class _UlcPageState extends State<UlcPage> {
  late final UlcController _controller;

  @override
  void initState() {
    super.initState();
    _controller = UlcController(
      client: widget.client,
      recoverer: widget.recoverer,
      throttle: widget.throttle,
    )..addListener(_onChanged);
    _controller.refresh();
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    _controller.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  bool get _cracking => _controller.stage == UlcStage.cracking;

  /// Asks before a running search is cut short.
  ///
  /// [leaving] picks the body, because the two cases are not the same promise:
  /// stopping and staying keeps the segments already found and the next run
  /// resumes from them, while leaving the page disposes this controller and
  /// they go with it. Saying "the parts already found are kept" on the way out
  /// would be false, and what it would cost is the minutes they took.
  Future<bool> _confirmStop({required bool leaving}) => QConfirmDialog.show(
    context,
    title: context.l10n.ulcStopTitle,
    message: leaving
        ? context.l10n.ulcLeaveMessage
        : context.l10n.ulcStopMessage,
    confirmLabel: leaving ? context.l10n.ulcLeave : context.l10n.ulcStop,
    cancelLabel: context.l10n.ulcStopCancel,
  );

  Future<void> _refresh() async {
    // Refused while a search runs, for the reason the seed page records: a
    // pull-to-refresh during a search overwrote its stage, so the progress and
    // the Stop button went away while the sweep ran on, and PopScope let the
    // page be popped without the stop confirmation.
    if (_controller.busy) return;
    await _controller.refresh();
    if (!mounted) return;
    context.showNotification(
      context.l10n.ulcRefreshed(_controller.files.length),
    );
  }

  Future<void> _copyKey() async {
    final key = _controller.key;
    if (key == null) return;
    // The shared helper, not a sixth hand-rolled copy-then-confirm: it awaits
    // the write where a failure can be reported, which a bare
    // `Clipboard.setData` inside a discarded callback cannot - there a
    // PlatformException becomes an unhandled async error and the only symptom
    // is a toast that never appears.
    await copyTextToClipboard(
      context,
      hexCompact(key),
      message: context.l10n.commonCopied,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;

    // A search outlives the page, and a stop takes a moment to land - so
    // leaving mid-search asks first, the way the seed page does. This state
    // owns the controller and disposes it, so leaving *does* lose the segments
    // already found, which is why the dialog says something different here
    // from what the Stop button says.
    return PopScope(
      canPop: !_cracking,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !_cracking) return;
        final navigator = Navigator.of(context);
        if (await _confirmStop(leaving: true) && mounted) {
          _controller.stop();
          navigator.pop();
        }
      },
      child: Scaffold(
        backgroundColor: colors.background,
        appBar: AppBar(
          backgroundColor: colors.accent,
          foregroundColor: colors.onAccent,
          title: FitText.line(child: Text(l10n.ulcTitle)),
          actions: [
            // A spinner in its place while it runs. The folder usually comes
            // back exactly as it went out, so without this the button does its
            // whole job and looks broken.
            IconButton(
              tooltip: l10n.commonRefresh,
              onPressed: _controller.busy ? null : _refresh,
              icon: _controller.stage == UlcStage.listing
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.onAccent,
                      ),
                    )
                  : const Icon(Icons.refresh),
            ),
          ],
        ),
        // Pull to re-list, the way the archive and apps pages do. Flutter's
        // default drag devices exclude the mouse, so the toolbar button is not
        // redundant - it is the only way to refresh on the desktop targets.
        body: RefreshIndicator(
          // `guarded`, as the pages that pull to refresh do: RefreshIndicator
          // does not catch a rejected onRefresh, so a throw would reach the
          // zone as `[uncaught]` naming no operation (#23).
          onRefresh: () => guarded('[ULC] pull to refresh', _refresh),
          child: ListView(
            padding: const EdgeInsets.all(16),
            // So the gesture works when the content is shorter than the
            // viewport, which here is the usual case: an empty folder is
            // exactly when someone reaches for a refresh.
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              if (_controller.error != null) ...[
                _Banner(_failureText(context, _controller.error!, _controller)),
                const SizedBox(height: 12),
              ],
              if (_controller.stage == UlcStage.loading) ...[
                Text(
                  l10n.ulcLoading,
                  style: TextStyle(fontSize: 13, color: colors.textMuted),
                ),
                const SizedBox(height: 12),
              ],
              if (_controller.challenges != null) ...[
                _CardSummary(controller: _controller),
                const SizedBox(height: 12),
                _KeyBoard(controller: _controller),
                const SizedBox(height: 12),
                _Actions(
                  controller: _controller,
                  confirmStop: () => _confirmStop(leaving: false),
                  onCopy: _copyKey,
                  onClose: _controller.close,
                ),
                const SizedBox(height: 20),
              ],
              if (_controller.openedFile == null)
                _CardList(controller: _controller),
            ],
          ),
        ),
      ),
    );
  }
}

/// What the challenge file says about the card, before anything is spent.
class _CardSummary extends StatelessWidget {
  const _CardSummary({required this.controller});

  final UlcController controller;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final challenges = controller.challenges!;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Row(l10n.ulcCard, challenges.uidHex, monospace: true),
          _Row(l10n.ulcChip, challenges.chip.label),
          // The generator, not the chip: it is what the search actually needs,
          // and the two can disagree - a chip nobody has catalogued still
          // cracks if its nonces match a known recurrence.
          _Row(l10n.ulcGenerator, controller.lfsr.label),
          // One fact, not the same one twice: `UlcChallenges` asserts
          // `nonces.length == wipedPages + 1`, so a page count beside a
          // challenge count was the same number said in two ways - and the
          // one that read "key pages erased" is the way that alarms a user
          // about a card this tool is going to put back. How far collection
          // got is said once, in the row below, and what it costs the card
          // is said once, in the empty-list hint.
          _Row(
            l10n.ulcCollected,
            l10n.ulcChallengesHeld(challenges.nonces.length),
          ),
        ],
      ),
    );
  }
}

/// The key as it is recovered: four blocks, each eight hex characters.
///
/// The one the search is working on scrambles, the ones already found are
/// readable, the ones still to come are dots. The shape is the Proxmark3
/// script's - it draws the same four blocks in a box and reveals them one at a
/// time - and it is the right shape for a reason beyond homage: this is a job
/// where the progress bar can sit at 40% for a minute, and four blocks snapping
/// into place is the part that says something is actually happening.
class _KeyBoard extends StatefulWidget {
  const _KeyBoard({required this.controller});

  final UlcController controller;

  @override
  State<_KeyBoard> createState() => _KeyBoardState();
}

class _KeyBoardState extends State<_KeyBoard> {
  /// Fast enough to read as motion, slow enough that the digits are legible
  /// rather than a grey blur.
  static const _scrambleInterval = Duration(milliseconds: 70);

  /// Seeded, not `Random.secure()`: these digits are decoration and a
  /// cryptographic generator per frame is work for nothing.
  final Random _random = Random(0x5A3C);
  Timer? _scramble;

  /// The random hex the searching block shows, as a notifier rather than
  /// `setState`.
  ///
  /// `setState` here rebuilt the whole box fourteen times a second for the
  /// length of a search: the container and its decoration, all four blocks with
  /// a fresh `TextStyle` each - three of them byte-identical to the last tick -
  /// and `_Bars` underneath, whose two progress indicators, four `Text`s, plural
  /// lookup and two mm:ss formats have nothing to do with the noise. Only the
  /// one block that is scrambling listens now, so a tick rebuilds a `Text` and
  /// the bars update when progress does.
  final _noise = ValueNotifier<String>('');

  @override
  void initState() {
    super.initState();
    _tick();
  }

  @override
  void didUpdateWidget(_KeyBoard old) {
    super.didUpdateWidget(old);
    // The timer is started and stopped by whether a search is running, which
    // the parent rebuild is what tells us. No I/O here - this is a local
    // Random - so it is not the hazard CLAUDE.md's `didUpdateWidget` rule is
    // about, and there is nowhere else to learn it.
    _tick();
  }

  void _tick() {
    final active = widget.controller.keyProgress.active != null;
    if (active && _scramble == null) {
      _scramble = Timer.periodic(_scrambleInterval, (_) {
        if (mounted) _reroll();
      });
    } else if (!active) {
      _scramble?.cancel();
      _scramble = null;
    }
  }

  void _reroll() {
    const digits = '0123456789ABCDEF';
    _noise.value = String.fromCharCodes([
      for (var i = 0; i < ulcSegmentBytes * 2; i++)
        digits.codeUnitAt(_random.nextInt(digits.length)),
    ]);
  }

  @override
  void dispose() {
    _scramble?.cancel();
    _noise.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final progress = widget.controller.keyProgress;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      decoration: BoxDecoration(
        color: colors.terminalBackground,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.screenBorder),
      ),
      child: Column(
        children: [
          // Wrapped rather than a Row: four eight-character blocks do not fit
          // across a narrow phone, and a key that overflows its box is worse
          // than one on two lines.
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            runSpacing: 8,
            children: [
              for (var segment = 0; segment < ulcSegments; segment++)
                if (segment == progress.active)
                  // The only block whose text changes between progress
                  // reports, so the only one that listens to the timer.
                  ValueListenableBuilder<String>(
                    valueListenable: _noise,
                    builder: (context, noise, _) => _Block(
                      // The first frame arrives before the timer has run.
                      text: noise.isEmpty ? '--------' : noise,
                      state: _BlockState.searching,
                    ),
                  )
                else
                  _blockFor(segment, progress),
            ],
          ),
          if (progress.active != null || progress.overall > 0) ...[
            const SizedBox(height: 14),
            _Bars(controller: widget.controller),
          ],
        ],
      ),
    );
  }

  /// One block, built from one dispatch rather than from the same three-way
  /// question asked twice.
  ///
  /// Not for the block being searched for, which the notifier above drives.
  Widget _blockFor(int segment, UlcKeyProgress progress) {
    final found = progress.segments[segment];
    return found != null
        ? _Block(text: hexCompact(found), state: _BlockState.found)
        : const _Block(text: '........', state: _BlockState.pending);
  }
}

enum _BlockState { found, searching, pending }

class _Block extends StatelessWidget {
  const _Block({required this.text, required this.state});

  final String text;
  final _BlockState state;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final color = switch (state) {
      _BlockState.found => colors.success,
      _BlockState.searching => colors.terminalText,
      _BlockState.pending => colors.textMuted,
    };
    return Text(
      text,
      style: TextStyle(
        fontFamily: 'monospace',
        fontFamilyFallback: _monoFallback,
        fontSize: 16,
        letterSpacing: 1.5,
        color: color,
        fontWeight: state == _BlockState.found
            ? FontWeight.bold
            : FontWeight.normal,
      ),
    );
  }
}

/// What to fall back to when the platform has no `monospace` family, which is
/// every Windows build. Written out at four sizes before this.
const _monoFallback = ['Courier New', 'monospace'];

/// The two bars and the line of figures under them.
///
/// Two, because one cannot answer both questions a four-stage job raises. The
/// step bar is the one that moves smoothly; the overall bar is the one that says
/// how much is left. A single bar would have to be the overall one, which
/// advances at a quarter of the rate of the search actually running - so it
/// crawls for a quarter of the job at a time, which reads as stuck.
class _Bars extends StatelessWidget {
  const _Bars({required this.controller});

  final UlcController controller;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final progress = controller.keyProgress;
    final active = progress.active;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (active != null)
          Text(
            '${l10n.ulcSearchStep(progress.step + 1, ulcSegments)} - '
            '${l10n.ulcSearchSegment(active * ulcSegmentBytes, active * ulcSegmentBytes + ulcSegmentBytes - 1)}',
            style: TextStyle(fontSize: 12, color: colors.terminalText),
          ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: progress.stepFraction,
            minHeight: 5,
            backgroundColor: colors.screenOptionBackground,
            color: colors.accent,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Text(
              l10n.ulcOverall,
              style: TextStyle(fontSize: 11, color: colors.textMuted),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: progress.overall,
                  minHeight: 5,
                  backgroundColor: colors.screenOptionBackground,
                  color: colors.success,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${(progress.overall * 100).round()}%',
              style: TextStyle(fontSize: 11, color: colors.textMuted),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          _figures(context),
          style: TextStyle(fontSize: 11, color: colors.textMuted),
        ),
      ],
    );
  }

  String _figures(BuildContext context) {
    final l10n = context.l10n;
    final progress = controller.keyProgress;
    final pieces = <String>[];
    if (controller.stopping) pieces.add(l10n.ulcStopping);
    if (progress.threads > 0) pieces.add(l10n.ulcThreads(progress.threads));
    final took = controller.took;
    if (took != null) {
      pieces.add(l10n.ulcTook(formatMmss(took)));
    } else if (progress.active != null) {
      pieces.add(l10n.ulcElapsed(formatMmss(controller.elapsed)));
      final left = controller.remaining;
      // Absent for the first twentieth of the work, when the estimate swings by
      // minutes between ticks - see UlcController.remaining.
      if (left != null) pieces.add(l10n.ulcRemaining(formatMmss(left)));
    }
    return pieces.join(' - ');
  }
}

/// Start, Stop, Resume, Save and the result, which are one block because which
/// of them is on screen is one question.
class _Actions extends StatelessWidget {
  const _Actions({
    required this.controller,
    required this.confirmStop,
    required this.onCopy,
    required this.onClose,
  });

  final UlcController controller;
  final Future<bool> Function() confirmStop;
  final Future<void> Function() onCopy;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final cracking = controller.stage == UlcStage.cracking;
    final saving = controller.stage == UlcStage.saving;
    final key = controller.key;
    final partly = controller.keyProgress.segments.any((s) => s != null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (cracking)
          OutlinedButton(
            onPressed: controller.stopping
                ? null
                : () async {
                    if (await confirmStop()) controller.stop();
                  },
            child: Text(controller.stopping ? l10n.ulcStopping : l10n.ulcStop),
          )
        else if (key == null)
          FilledButton(
            onPressed:
                controller.challenges?.isComplete == true &&
                    controller.lfsr != UlcLfsr.none &&
                    controller.canAct
                ? controller.crack
                : null,
            // Resume rather than Start once anything has been found, because
            // the two are different promises: the first search of a resumed run
            // is the one after the last that finished.
            child: Text(partly ? l10n.ulcResume : l10n.ulcStart),
          ),
        if (key != null) ...[
          const SizedBox(height: 4),
          _Result(controller: controller, onCopy: onCopy),
          const SizedBox(height: 10),
          // Send until the restore file is written, then Retry while only the
          // dictionary is outstanding. Gating on `savedTo == null` alone hid
          // the button in exactly the state that needs pressing again: `_save`
          // sets `savedTo` before the dictionary write, so a `dictFailed` run
          // has the file on the card and no control to finish the job. The
          // controller builds the retry for this and documents it - it keeps
          // one `KeyDictStorage` per card so a second attempt repairs the
          // dictionary from memory rather than from the truncated file - and
          // the MIFARE page has had the same button all along.
          if (controller.savedTo == null)
            FilledButton(
              onPressed: saving || !controller.canAct ? null : controller.save,
              child: Text(l10n.ulcSave),
            )
          else if (controller.error == UlcFailure.dictFailed)
            FilledButton(
              onPressed: saving || !controller.canAct ? null : controller.save,
              child: Text(l10n.ulcRetryDict),
            ),
        ],
        const SizedBox(height: 8),
        TextButton(
          onPressed: cracking ? null : onClose,
          child: Text(l10n.ulcBack),
        ),
        if (!controller.canAct)
          Text(
            l10n.ulcNotConnected,
            style: TextStyle(fontSize: 12, color: colors.textMuted),
            textAlign: TextAlign.center,
          ),
      ],
    );
  }
}

/// The recovered key, what it is not, and where it went.
class _Result extends StatelessWidget {
  const _Result({required this.controller, required this.onCopy});

  final UlcController controller;
  final Future<void> Function() onCopy;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final key = controller.key!;
    final savedTo = controller.savedTo;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.success),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.ulcKeyFound,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: colors.success,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: SelectableText(
                  hexCompact(key),
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontFamilyFallback: _monoFallback,
                    fontSize: 14,
                    letterSpacing: 1,
                    color: colors.textPrimary,
                  ),
                ),
              ),
              TextButton(onPressed: onCopy, child: Text(l10n.commonCopy)),
            ],
          ),
          const SizedBox(height: 4),
          // Said here rather than in a footnote: a user who writes this down as
          // "the card's key" and compares it with a dump will find it does not
          // match, and the explanation has to be where the number is.
          Text(
            l10n.ulcParityNote,
            style: TextStyle(fontSize: 11, color: colors.textMuted),
          ),
          if (savedTo != null) ...[
            const SizedBox(height: 10),
            Text(
              l10n.ulcSaved(savedTo),
              style: TextStyle(fontSize: 12, color: colors.textSecondary),
            ),
            const SizedBox(height: 4),
            Text(
              l10n.ulcSavedHint,
              style: TextStyle(fontSize: 12, color: colors.info),
            ),
            const SizedBox(height: 4),
            Text(
              controller.keyWasNewToDict
                  ? l10n.ulcDictAdded
                  : l10n.ulcDictAlready,
              style: TextStyle(fontSize: 12, color: colors.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

/// The cards the firmware has left challenges for.
class _CardList extends StatelessWidget {
  const _CardList({required this.controller});

  final UlcController controller;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final files = controller.files;

    if (files.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.ulcNoCards,
            style: TextStyle(fontSize: 14, color: colors.textSecondary),
          ),
          const SizedBox(height: 6),
          Text(
            l10n.ulcNoCardsHint,
            style: TextStyle(fontSize: 12, color: colors.textMuted),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.ulcCardsTitle,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.bold,
            color: colors.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        for (final file in files)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            color: colors.card,
            child: ListTile(
              title: SensitiveText(
                file.name.replaceAll(ulcFileExtension, ''),
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontFamilyFallback: _monoFallback,
                  color: colors.textPrimary,
                ),
              ),
              subtitle: file.restoreWaiting
                  ? Text(
                      l10n.ulcRestoreWaiting,
                      style: TextStyle(fontSize: 12, color: colors.success),
                    )
                  : null,
              trailing: Icon(Icons.chevron_right, color: colors.textMuted),
              onTap: controller.stage == UlcStage.idle
                  ? () => controller.open(file)
                  : null,
            ),
          ),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value, {this.monospace = false});

  final String label;
  final String value;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: labelColumnWidth(context, 110, fontSize: 12),
            child: FitText.words(
              child: Text(
                label,
                style: TextStyle(fontSize: 12, color: colors.textMuted),
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 13,
                color: colors.textPrimary,
                fontFamily: monospace ? 'monospace' : null,
                fontFamilyFallback: monospace ? _monoFallback : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.danger),
      ),
      child: Text(text, style: TextStyle(fontSize: 13, color: colors.danger)),
    );
  }
}

/// The sentence for each failure.
///
/// A `switch` over the enum rather than a map, so a failure added to the
/// controller fails the build here instead of reaching a user as a blank
/// banner.
String _failureText(
  BuildContext context,
  UlcFailure failure,
  UlcController controller,
) {
  final l10n = context.l10n;
  return switch (failure) {
    UlcFailure.listFailed => l10n.ulcErrList,
    UlcFailure.readFailed => l10n.ulcErrRead,
    UlcFailure.fileUnusable => _problemText(context, controller.fileProblem),
    UlcFailure.collectionUnfinished => l10n.ulcErrUnfinished,
    UlcFailure.noGenerator => l10n.ulcErrNoGenerator,
    // Which step ran out of candidates changes what the user should do, so it
    // changes the sentence: the first step failing means the file is not four
    // nonces from one card, and a later one means an earlier sweep matched a
    // candidate that was not the key - which the next run will not repeat,
    // because the controller drops the prefix it was built on.
    UlcFailure.nothingMatched =>
      (controller.failedStep ?? 0) > 0
          ? l10n.ulcErrNothingMatchedLate
          : l10n.ulcErrNothingMatched,
    UlcFailure.engineFault => l10n.ulcErrEngineFault,
    UlcFailure.zeroKey => l10n.ulcErrZeroKey,
    UlcFailure.saveFailed => l10n.ulcErrSave,
    // With what happened to the dictionary it was being written to. The
    // firmware truncates the file on the write's first frame, so by the time
    // this is on screen the user's other Ultralight-C keys are either in the
    // copy beside it or gone - and those are different instructions, not a
    // detail. Same two sentences the MIFARE page shows, because it is the same
    // thing that happened to the same kind of file.
    UlcFailure.dictFailed => [
      l10n.ulcErrDict,
      switch (controller.dictBackup) {
        KeyDictBackup.failed => l10n.mfBackupLost,
        KeyDictBackup.kept => l10n.mfBackupKept(mfUltralightCKeyDict.backup),
        KeyDictBackup.none => '',
      },
    ].join(' '),
  };
}

String _problemText(BuildContext context, UlcChallengeProblem? problem) {
  final l10n = context.l10n;
  return switch (problem) {
    UlcChallengeProblem.header => l10n.ulcErrHeader,
    UlcChallengeProblem.uid => l10n.ulcErrUid,
    UlcChallengeProblem.uidMismatch => l10n.ulcErrUidMismatch,
    UlcChallengeProblem.wipedPages => l10n.ulcErrWiped,
    UlcChallengeProblem.nonce => l10n.ulcErrNonce,
    UlcChallengeProblem.incomplete => l10n.ulcErrUnfinished,
    null => l10n.ulcErrRead,
  };
}
