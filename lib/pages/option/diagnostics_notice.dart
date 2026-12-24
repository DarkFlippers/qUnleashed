import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../components/notification.dart';
import '../../components/open_url.dart';
import '../../components/pixel_font.dart';
import '../../services/guarded.dart';
import '../../services/localization/l10n.dart';
import '../../services/telemetry/settings.dart';
import '../../theme/theme.dart';
import 'widgets/ladybird_scene.dart';

/// Asks, once, whether what fails may be reported.
///
/// [ADR 0013 §1](../../../docs/adr/0013-observability-with-sentry.md): a gate.
/// Nothing is sent before one of the two buttons is tapped, and there is no
/// other way past it - not a tap outside, not a swipe, not Back.
///
/// Due while [DiagnosticsSettings.consent] is null, which is everybody once: a
/// fresh install, and a user of an earlier version whatever they had told its
/// notice. **Only a tap is an answer.** A route that goes away without one -
/// the process killed, something above popping it - leaves null behind, and
/// the question comes back at the next launch.
///
/// There is no onboarding flow to hang this on, so it is a window of its own.
/// Raised from `AppShell`'s first frame: not from `_initCore`, which must
/// never throw and has no UI, and not from `widgetMain()`, which has no window
/// at all and reports nothing until this has been answered.
Future<void> showDiagnosticsNoticeIfDue(
  BuildContext context,
  DiagnosticsSettings settings,
) async {
  // `Telemetry.start` has normally read it by now. Awaited all the same,
  // because a read that failed there is tried again here.
  await settings.load();
  if (settings.consent != null) return;
  if (!context.mounted) return;

  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: false,
    barrierColor: context.appColors.dialogBarrier,
    transitionDuration: const Duration(milliseconds: 250),
    transitionBuilder: (context, animation, _, child) {
      final eased = animation.drive(CurveTween(curve: Curves.easeOut));
      return FadeTransition(
        opacity: eased,
        child: SlideTransition(
          position: Tween(
            begin: const Offset(0, 0.04),
            end: Offset.zero,
          ).animate(eased),
          child: child,
        ),
      );
    },
    pageBuilder: (context, _, _) => _DiagnosticsNotice(settings: settings),
  );
}

class _DiagnosticsNotice extends StatefulWidget {
  const _DiagnosticsNotice({required this.settings});

  final DiagnosticsSettings settings;

  @override
  State<_DiagnosticsNotice> createState() => _DiagnosticsNoticeState();
}

class _DiagnosticsNoticeState extends State<_DiagnosticsNotice> {
  /// Where the window stops being a sheet at the bottom and becomes a dialog
  /// in the middle, with the picture beside the question. By width and not by
  /// platform: a desktop window can be as narrow as a phone.
  static const double _wideFrom = 600;

  /// Below this height, and below the other one where it is wide, there is no
  /// room for everything at its full size: [_short].
  static const double _tallFrom = 700;
  static const double _wideTallFrom = 580;

  /// Inside the scroll view as well as under it, so its bar has the margin to
  /// itself instead of lying over the text.
  static const EdgeInsets _sides = EdgeInsets.symmetric(horizontal: 16);

  final ScrollController _scroll = ScrollController();
  final ScrollController _recordingScroll = ScrollController();

  /// Keeps the picture where it was when a phone is turned after the answer.
  /// The two layouts hold it in different places, and a new one would play the
  /// answer again.
  final GlobalKey _picture = GlobalKey();

  /// Nothing is recorded until **Allow**, and moving this first is how
  /// somebody allows the rest without it. ADR 0013 §1 has the case against
  /// starting it on, which was known.
  late bool _replay = widget.settings.offerReplay;
  bool? _answer;

  @override
  void dispose() {
    _scroll.dispose();
    _recordingScroll.dispose();
    super.dispose();
  }

  void _choose(bool allow) {
    // Two fingers can land on both buttons before either redraws.
    if (_answer != null) return;
    setState(() => _answer = allow);
    // On a short screen the answer may have been given scrolled down, and what
    // replaces the question is at the top.
    if (_scroll.hasClients) _scroll.jumpTo(0);
    // Recorded here and not on **Continue**: this is the answer, and a user
    // who leaves the app instead has still given it.
    final settings = widget.settings;
    guarded('[Diagnostics] recording the answer about reports', () async {
      await settings.answer(allow: allow, replay: _replay);
      // A no that is lost is asked for again, except over a store that would
      // not open: an older yes can still be in it, and the next launch would
      // go by that with nothing said.
      if (allow || !settings.answerLost || settings.loaded || !mounted) return;
      context.showNotification(
        context.l10n.diagnosticsOffNotStored,
        type: QNotificationType.error,
        duration: const Duration(seconds: 6),
      );
    });
  }

  void _setReplay(bool next) {
    // A finger that was already on the row when the answer was given: what is
    // stored is what the switch said then, and the thanks say it back.
    if (_answer != null) return;
    setState(() => _replay = next);
  }

  /// Not where nothing can record: a switch there would ask about a recording
  /// that never happens.
  bool get _asksToRecord => DiagnosticsSettings.replaySupported;

  bool _wide(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= _wideFrom;

  /// Whether the picture and what is under the buttons take less room, for the
  /// recording to be on the screen with **Allow**: a small phone, or one on its
  /// side. Not where there is no recording to make room for.
  bool _short(BuildContext context) {
    if (!_asksToRecord) return false;
    final height =
        MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).vertical;
    return height < (_wide(context) ? _wideTallFrom : _tallFrom);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final wide = _wide(context);
    // Here and not where it is used: inside the SafeArea the system's bars
    // read as nothing, and the parts of the window would disagree.
    final short = _short(context);
    return PopScope(
      canPop: _answer != null,
      child: SafeArea(
        child: Align(
          alignment: wide ? Alignment.center : Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Material(
                color: colors.dialogBackground,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: BorderSide(color: colors.dialogDivider),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Scrollable, and `Flexible` so it gives way rather than
                      // the buttons: what is being agreed to has to be
                      // readable at any height and in every translation.
                      Flexible(
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final room = constraints.maxHeight;
                            final picture = wide
                                ? 0.0
                                : _overQuestion(context, room, short);
                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Flexible(
                                  child: _Scrolled(
                                    controller: _scroll,
                                    padding: _sides,
                                    child: wide
                                        ? _wideBody(context, short)
                                        : _body(
                                            context,
                                            short,
                                            pictured: picture > 0,
                                          ),
                                  ),
                                ),
                                if (_asksToRecord && _answer == null)
                                  ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxHeight: _roomToRecord(
                                        context,
                                        room,
                                        picture,
                                      ),
                                    ),
                                    child: Padding(
                                      padding: _sides,
                                      child: _recording(
                                        context,
                                        scroll: _recordingScroll,
                                      ),
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                      Padding(
                        padding: _sides,
                        // Up to twice its size. It does not scroll, and at the
                        // largest text a phone on its side had nothing but
                        // these two buttons on it, with no question above them.
                        child: MediaQuery.withClampedTextScaling(
                          maxScaleFactor: 2,
                          child: _Swap(
                            answered: _answer != null,
                            alignment: Alignment.bottomCenter,
                            question: _Footer(onAnswer: _choose, short: short),
                            answer: _NoticeButton(
                              label: context.l10n.commonContinue,
                              filled: true,
                              onPressed: () => Navigator.of(context).pop(),
                            ),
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
      ),
    );
  }

  /// How high the recording's row may be out of [room], for what is above it to
  /// keep the heading and a line under it, below a [picture] of that height. Or
  /// half of it, where the text is too large for both.
  ///
  /// The row is over the buttons and does not scroll with the rest, so nobody
  /// can allow a recording whose switch they were not shown. Where it is given
  /// less than it takes, its own text scrolls and the switch stays.
  double _roomToRecord(BuildContext context, double room, double picture) {
    final kept = picture + _Question.startOf(MediaQuery.textScalerOf(context));
    return math.max(0, room - math.min(kept, room / 2));
  }

  /// What the picture takes above the question, with the space under it.
  ///
  /// Nothing, for no picture, where it would push the heading out of the half
  /// that [_roomToRecord] leaves it - half a screen, or a small one with large
  /// text. **Allow** would be there with nothing to say what is allowed.
  double _overQuestion(BuildContext context, double room, bool short) {
    final picture = _sceneHeight(short) + _underPicture;
    if (!_asksToRecord) return picture;
    final heading = _Title.lineOf(MediaQuery.textScalerOf(context));
    return room / 2 < picture + heading ? 0 : picture;
  }

  static const double _underPicture = 14;

  /// Two sizes of it, each a whole number of its own pixels.
  double _sceneHeight(bool short) => kLadybirdHeight * (short ? 1 : 2);

  Widget _scene(bool short) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: _sceneHeight(short)),
    child: LadybirdScene(key: _picture, answer: _answer),
  );

  Widget _body(BuildContext context, bool short, {required bool pictured}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (pictured) ...[
            Center(child: _scene(short)),
            const SizedBox(height: _underPicture),
          ],
          _Swap(
            answered: _answer != null,
            alignment: Alignment.topCenter,
            question: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _Question(),
                const SizedBox(height: 8),
                _rows(context),
              ],
            ),
            answer: Padding(
              padding: const EdgeInsets.only(top: 20),
              child: _thanks(context),
            ),
          ),
        ],
      );

  Widget _wideBody(BuildContext context, bool short) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          _scene(short),
          const SizedBox(width: 20),
          Expanded(
            child: _Swap(
              answered: _answer != null,
              alignment: Alignment.center,
              question: const _Question(),
              answer: _thanks(context),
            ),
          ),
        ],
      ),
      const SizedBox(height: 8),
      _Swap(answered: _answer != null, question: _rows(context)),
    ],
  );

  Widget _rows(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      children: [
        _Row(
          icon: Icons.bug_report,
          title: l10n.diagnosticsConsentGetTitle,
          text: l10n.diagnosticsConsentGet,
        ),
        const _Line(),
        _Row(
          icon: Icons.lock,
          title: l10n.diagnosticsConsentNeverTitle,
          text: l10n.diagnosticsConsentNever,
        ),
        // Answered, all of this is only the room it took, and what took its
        // place needs that room in one piece.
        if (_asksToRecord && _answer != null) _recording(context),
      ],
    );
  }

  Widget _recording(BuildContext context, {ScrollController? scroll}) {
    final l10n = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const _Line(),
        Flexible(
          child: MergeSemantics(
            child: InkWell(
              onTap: () => _setReplay(!_replay),
              child: _Row(
                icon: Icons.videocam,
                title: l10n.diagnosticsConsentRecordingTitle,
                text: l10n.diagnosticsConsentRecording,
                scroll: scroll,
                trailing: Switch(
                  value: _replay,
                  activeThumbColor: context.appColors.accent,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: _setReplay,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// What the question is replaced with, saying back what was chosen.
  Widget _thanks(BuildContext context) {
    final l10n = context.l10n;
    final allowed = _answer ?? false;
    return Semantics(
      liveRegion: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _Title(
            allowed
                ? l10n.diagnosticsConsentThanksTitle
                : l10n.diagnosticsConsentOffTitle,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          _Body(switch ((allowed, DiagnosticsSettings.replaySupported)) {
            (false, _) => l10n.diagnosticsConsentOff,
            (true, false) => l10n.diagnosticsConsentOn,
            (true, true) =>
              _replay
                  ? l10n.diagnosticsConsentOnWithRecording
                  : l10n.diagnosticsConsentOnWithoutRecording,
          }, textAlign: TextAlign.center),
        ],
      ),
    );
  }
}

/// Scrolls [child], with the bar always drawn where there is more of it: cut
/// between two lines, it would read as the whole.
class _Scrolled extends StatelessWidget {
  const _Scrolled({
    required this.controller,
    required this.padding,
    required this.child,
  });

  final ScrollController controller;
  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => Scrollbar(
    controller: controller,
    thumbVisibility: true,
    // A desktop draws a bar of its own on anything that scrolls, which would
    // be a second one.
    child: ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: SingleChildScrollView(
        controller: controller,
        padding: padding,
        child: child,
      ),
    ),
  );
}

/// [question] until there is an answer, and [answer] in its place after.
///
/// The question keeps its room, so the window does not change size under the
/// finger that just answered it.
class _Swap extends StatelessWidget {
  const _Swap({
    required this.answered,
    required this.question,
    this.answer,
    this.alignment = Alignment.topCenter,
  });

  final bool answered;
  final Widget question;
  final Widget? answer;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) => Stack(
    alignment: alignment,
    children: [
      Visibility(
        visible: !answered,
        maintainState: true,
        maintainAnimation: true,
        maintainSize: true,
        child: question,
      ),
      if (answered) ?answer,
    ],
  );
}

class _Question extends StatelessWidget {
  const _Question();

  static const double _gap = 6;

  /// The height of the heading and the first line under it.
  static double startOf(TextScaler text) =>
      _Title.lineOf(text) + _gap + _Body.lineOf(text);

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      _Title(context.l10n.diagnosticsConsentTitle),
      const SizedBox(height: _gap),
      _Body(context.l10n.diagnosticsConsentBody),
    ],
  );
}

/// The two buttons, the same size and side by side, and what is under them.
class _Footer extends StatelessWidget {
  const _Footer({required this.onAnswer, required this.short});

  final ValueChanged<bool> onAnswer;

  /// Puts what is under the buttons on one line, where it fits on one.
  final bool short;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.appColors;
    final change = Text(
      l10n.diagnosticsConsentChange,
      textAlign: TextAlign.center,
      style: TextStyle(color: colors.textSecondary, fontSize: 13),
    );
    final policy = TextButton(
      onPressed: () => openUrl(context, kPrivacyPolicyUrl),
      style: TextButton.styleFrom(
        foregroundColor: colors.dialogText,
        minimumSize: const Size(0, 40),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(
        l10n.commonPrivacyPolicy,
        style: const TextStyle(
          fontSize: 13,
          decoration: TextDecoration.underline,
        ),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: _NoticeButton(
                label: l10n.diagnosticsConsentRefuse,
                filled: false,
                onPressed: () => onAnswer(false),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _NoticeButton(
                label: l10n.diagnosticsConsentAllow,
                filled: true,
                onPressed: () => onAnswer(true),
              ),
            ),
          ],
        ),
        if (short)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [change, policy],
            ),
          )
        else ...[
          const SizedBox(height: 10),
          change,
          policy,
        ],
      ],
    );
  }
}

class _Line extends StatelessWidget {
  const _Line();

  @override
  Widget build(BuildContext context) =>
      Divider(height: 1, color: context.appColors.dialogDivider);
}

class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.title,
    required this.text,
    this.trailing,
    this.scroll,
  });

  final IconData icon;
  final String title;
  final String text;
  final Widget? trailing;

  /// For a row that may be given less height than its text takes: the text
  /// scrolls, and [icon] and [trailing] stay beside it.
  final ScrollController? scroll;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final words = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            color: colors.dialogText,
            fontSize: 14,
            fontWeight: FontWeight.w500,
            height: 1.4,
          ),
        ),
        Text(
          text,
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: 13,
            height: 1.4,
          ),
        ),
      ],
    );
    // Inside what scrolls, for the bar to lie in it and not on the text.
    final beside = EdgeInsets.only(right: trailing == null ? 0 : 8);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Icon(icon, size: 22, color: colors.accent),
          const SizedBox(width: 11),
          Expanded(
            child: scroll == null
                ? Padding(padding: beside, child: words)
                : _Scrolled(controller: scroll!, padding: beside, child: words),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text, {this.textAlign});

  final String text;
  final TextAlign? textAlign;

  static const double _size = 25;
  static const double _height = 1.05;

  static double lineOf(TextScaler text) => text.scale(_size) * _height;

  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: textAlign,
    style: TextStyle(
      fontFamily: kPixelFontFamily,
      fontFamilyFallback: kPixelFontFallback,
      color: context.appColors.dialogText,
      fontSize: _size,
      height: _height,
    ),
  );
}

class _Body extends StatelessWidget {
  const _Body(this.text, {this.textAlign});

  final String text;
  final TextAlign? textAlign;

  static const double _size = 14;
  static const double _height = 1.45;

  static double lineOf(TextScaler text) => text.scale(_size) * _height;

  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: textAlign,
    style: TextStyle(
      color: context.appColors.textSecondary,
      fontSize: _size,
      height: _height,
    ),
  );
}

/// Both answers and **Continue**: one shape, filled or outlined.
class _NoticeButton extends StatelessWidget {
  const _NoticeButton({
    required this.label,
    required this.filled,
    required this.onPressed,
  });

  final String label;
  final bool filled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return SizedBox(
      width: double.infinity,
      height: 50,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: filled ? colors.accent : null,
          foregroundColor: filled ? colors.onAccent : colors.dialogText,
          side: BorderSide(
            color: filled ? colors.accent : colors.dialogMuted,
            width: 1.5,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: const TextStyle(
            fontFamily: kPixelFontFamily,
            fontFamilyFallback: kPixelFontFallback,
            fontSize: 20,
            height: 1,
          ),
        ),
        // A longer word in another language shrinks rather than wrapping in
        // one of two buttons that have to stay the same size.
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label, maxLines: 1),
        ),
      ),
    );
  }
}
