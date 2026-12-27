import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import '../../../components/choice_row.dart';
import '../../../components/file_drop_region.dart';
import '../../../components/notification.dart';
import '../../../components/path.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../services/notifications/push_intent.dart';
import '../../../services/notifications/push_service.dart';
import '../../../services/storage/picker_memory.dart';
import '../../../components/config.dart';
import '../../../theme/theme.dart';
import 'page_card.dart';
import '../controllers/firmware.dart';
import '../device_scope.dart';
import '../firmware/directory.dart';
import '../firmware/source.dart';
import '../firmware/update_state.dart';
import 'firmware_changelog_page.dart';
import 'firmware_update_button.dart';

class FirmwareCard extends StatefulWidget {
  const FirmwareCard({
    super.key,
    required this.deviceVersion,
    required this.deviceInfo,
    @visibleForTesting this.install,
  });

  final String? deviceVersion;
  final Map<String, String> deviceInfo;

  /// Stands in for the install [FirmwareUpdateButton] would run, on the card
  /// too: the dropped-file test presses the card's own button, and that press
  /// reaches the installer's seam here first.
  @visibleForTesting
  final Future<UpdateState> Function({
    required FirmwareSource source,
    required FlipperClient client,
    required void Function(UpdateState) onState,
  })?
  install;

  @override
  State<FirmwareCard> createState() => _FirmwareCardState();
}

class _FirmwareCardState extends State<FirmwareCard> {
  final _pageController = PageController();
  final _themeController = QAppThemeController.instance;
  late final FirmwareController _fw;

  int _page = 0;
  FirmwareEntry? _pendingChangelog;

  /// The archive this card installs - dropped onto it, or picked with the
  /// button's own picker and handed back up - for [FirmwareUpdateButton] to
  /// flash, whatever the selected channel says: a file the user put here *is*
  /// the answer to "which archive".
  ///
  /// Held here rather than in the button or the tracker: it is the card's
  /// state, like the page, and the button is rebuilt under a new key when the
  /// page or channel moves - a field of its own would not survive that, and
  /// this one is handed down on every rebuild instead.
  String? _localFile;

  /// Whether the theme's active firmware is one this card can show.
  ///
  /// Only false where `setActiveFirmware`'s assert is compiled out, which is
  /// every build but debug - so this and the fallback in [_themePage] are
  /// repairs a test cannot reach, and the test that the assert fires is what
  /// stands in for them.
  bool get _themeIsShowable => _fw.config.firmwares.any(
    (e) => e.shortName == _themeController.activeFirmware.shortName,
  );

  /// The page holding the firmware the theme controller calls active.
  ///
  /// Both writers pick out of the same config this reads, and
  /// `setActiveFirmware` asserts it - but an assert is compiled out of a
  /// release build, so the fallback stays and says so. A miss means something
  /// wrote an entry from outside the config, which is the most diagnostic
  /// single fact this can report, and page 0 is the only answer left.
  ///
  /// Not covered by a test, for the reason on [_themeIsShowable].
  int get _themePage {
    final name = _themeController.activeFirmware.shortName;
    final index = _fw.config.firmwares.indexWhere((e) => e.shortName == name);
    if (index < 0) {
      LogService.error(
        '[FirmwareCard] active firmware "$name" is not in the config '
        '(${_fw.config.firmwares.map((e) => e.shortName).join(', ')}); '
        'showing the first page',
      );
      return 0;
    }
    return index;
  }

  @override
  void initState() {
    super.initState();
    _fw = FirmwareController()..addListener(_onChanged);
    if (_fw.config.firmwares.isNotEmpty) {
      _page = _themePage;
      // A no-op on every normal launch: [_themePage] was derived from the
      // active firmware, so `setActiveFirmware` gets the value it already
      // holds and returns without notifying. It is here for the case
      // [_themePage] logs - an active firmware outside the config, where this
      // is the only thing that puts the theme back on one the card can show.
      _followPage(_page);
      // A no-op at a cold start: the active firmware is not persisted, so it
      // is page 0 here, and the shell builds this card once. Kept because the
      // page comes from [_themePage] rather than from the controller's
      // initial page, so a mount onto a theme that has already moved needs
      // this to bring the view across.
      //
      // The listener goes on after all of this, because in the off-list case
      // [_followPage] is the one call here that notifies.
      _jumpTo(_page);
    }
    _themeController.addListener(_onThemeChanged);
    PushService.instance.taps.addListener(_onPushTap);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onPushTap());
  }

  @override
  void dispose() {
    PushService.instance.taps.removeListener(_onPushTap);
    _themeController.removeListener(_onThemeChanged);
    _fw.removeListener(_onChanged);
    _fw.dispose();
    _pageController.dispose();
    super.dispose();
  }

  /// Follows the active firmware when something else moves it.
  ///
  /// This replaced a call from `didUpdateWidget`, which the parent supplies a
  /// new widget for on every rebuild - and `DeviceScope` is an
  /// `InheritedNotifier` driven by a five-second battery poll, so it ran
  /// twelve times a minute with a device connected. Each run called
  /// `ensureDirectory`, which is free while the directory is fresh but is a
  /// fresh request once a failed fetch has left nothing cached; and each run
  /// scheduled a `jumpToPage`, which cut off the 220ms `animateToPage` the
  /// carousel arrows start. #135.
  ///
  /// The controller notifies for the theme mode too, and for a platform
  /// brightness change while the mode is `system`, so this compares before
  /// acting rather than syncing on every notify.
  void _onThemeChanged() {
    if (_fw.config.firmwares.isEmpty) return;
    final target = _themePage;
    // The page match is not enough on its own: an off-list firmware resolves
    // to page 0, so with the card already there, returning here would skip
    // the one thing that puts the theme back - and [_themePage] would say so
    // again on every later notify instead of once.
    if (target == _page && _themeIsShowable) return;
    // Through setState, because nothing else is going to rebuild for this -
    // the call it replaced was part of the parent's own rebuild and got one
    // for free.
    setState(() => _page = target);
    _followPage(target);
    _jumpTo(target);
  }

  void _onChanged() {
    if (mounted) setState(() {});
    _tryOpenPendingChangelog();
  }

  void _onPushTap() {
    final intent = PushService.instance.taps.value;
    if (!mounted || intent == null || intent.type != PushIntent.typeFirmware) {
      return;
    }
    final firmwares = _fw.config.firmwares;
    final index = firmwares.indexWhere((e) => e.shortName == intent.entry);
    if (index < 0) {
      // Consumed rather than left pending, so it cannot be retried on every
      // later notify - but said out loud, because a name this build does not
      // carry means the push backend and a shipped client disagree, and that
      // is undiagnosable from a bug report without this line.
      LogService.warn(
        '[FirmwareCard] push names an unknown firmware "${intent.entry}"; '
        'this build has ${firmwares.map((e) => e.shortName).join(', ')}',
      );
      PushService.instance.taps.value = null;
      return;
    }
    // The same three steps as every move the code initiates - _onPageChanged
    // skips the jump, because there the view is what moved. Inlining the
    // middle one and letting the theme notify supply the rest worked only
    // while `_page` was stale, which is not a property a caller should have
    // to preserve.
    setState(() => _page = index);
    _followPage(index);
    _jumpTo(index);
    final entry = firmwares[index];
    // Set whenever the push names one, even when it is what the card already
    // reads: on a cold start the stored choice has not been read yet, an
    // unset selection reads as release, and only setChannel marks the push's
    // channel picked so the stored one does not replace it. #627.
    final channel = intent.channel;
    if (channel != null) _fw.setChannel(entry, channel);
    final superseded = _pendingChangelog;
    if (superseded != null && superseded.shortName != entry.shortName) {
      // The other two ways a tap ends without a changelog both say so; this
      // one is a tap still waiting for its directory when a second arrived.
      LogService.warn(
        '[FirmwareCard] push tap for ${superseded.shortName} superseded by '
        '${entry.shortName} before its directory landed',
      );
    }
    _pendingChangelog = entry;
    _tryOpenPendingChangelog();
  }

  void _tryOpenPendingChangelog() {
    final entry = _pendingChangelog;
    final state = entry == null
        ? FirmwareFetchState.loading
        : _fw.fetchStateFor(entry);
    if (entry == null || !mounted || state.isLoading) return;
    final version = _fw.latestFirmwareFor(entry);
    final failed = state.hasFailed;
    _pendingChangelog = null;
    PushService.instance.taps.value = null;
    if (version == null) {
      // The tap is spent and nothing is on screen, so this line is the only
      // record that it happened at all. On the failed branch the repository
      // will usually have said nothing either: its suppression drops a repeat
      // with the same reason, and the reason here is the one the startup
      // prefetch already gave. On the other branch it never had anything to
      // say - the directory arrived, it just carries no version here.
      LogService.warn(
        failed
            ? '[FirmwareCard] push tap for ${entry.shortName} dropped: the '
                  'directory could not be fetched'
            : '[FirmwareCard] push tap for ${entry.shortName} dropped: the '
                  'directory has no version on '
                  '${_fw.selectedChannelId(entry)}',
      );
      return;
    }
    _openChangelog(entry, version);
  }

  /// Points everything that follows the carousel at [index].
  ///
  /// Every caller assigns [_page] first. `setActiveFirmware` notifies when it
  /// really moves the firmware, and [_onThemeChanged] answers that by
  /// comparing the theme's page against [_page] - so a stale [_page] here
  /// would send the sync round again and schedule a jump across whatever
  /// animation is already running.
  void _followPage(int index) {
    final entry = _fw.config.firmwares[index];
    // A file dropped or picked for one firmware is not an answer for the
    // next, and the button is keyed on the entry: moving the carousel takes
    // the file with it, back to the channel's own build.
    _localFile = null;
    _themeController.setActiveFirmware(entry);
    _fw.ensureDirectory(entry);
  }

  /// Brings the carousel itself onto [index], once the frame has been laid
  /// out - a single firmware builds no `PageView`, so there is nothing to
  /// jump until then, and there may never be.
  void _jumpTo(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageController.hasClients) return;
      _pageController.jumpToPage(index);
    });
  }

  void _onPageChanged(int page) {
    if (page >= _fw.config.firmwares.length) return;
    setState(() => _page = page);
    _followPage(page);
  }

  void _goToPage(int page) {
    final config = _fw.config;
    if (config.firmwares.isEmpty) return;
    final target = page.clamp(0, config.firmwares.length - 1);
    if (target == _page) return;
    _pageController.animateToPage(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  /// Takes the first readable `.tgz` of a drop onto the card and holds it as
  /// this card's file, for the update button to install whatever the channel
  /// says.
  ///
  /// The card flashes `.tgz` and nothing else, so a drop that carries none of
  /// them is refused out loud rather than swallowed: the file is in the
  /// user's hand, and "nothing happened" would leave them guessing whether
  /// the drop landed at all.
  ///
  /// The first `.tgz`, because a card flashes one archive at a time and a
  /// drop that carries more than one is answering a question nobody asked.
  /// Unreadable files are counted and logged item by item inside
  /// [FileDropRegion]; there is nothing here to report when all of them were
  /// unreadable - the button keeps showing the channel's own build, which is
  /// the truth.
  ///
  /// The channel moves to the custom one first - the very code the dropdown's
  /// own `onChanged` runs for a hand-picked "Custom": the dropdown then says
  /// Custom, and the variant row goes away with it, because
  /// `_supportsVariantSelection` answers nothing for a channel that is not
  /// the server's. A file is the answer to "which archive", and the custom
  /// channel is the card saying so in its own controls, not only in its
  /// button. The drop skips the picker the custom channel opens by hand -
  /// the file is already in hand - so the press that follows installs it
  /// straight away.
  void _onDropFiles(FirmwareEntry entry, List<String> paths, int unreadable) {
    if (paths.isEmpty) return;
    final archives = paths.where(_isTgzArchive).toList();
    if (archives.isEmpty) {
      LogService.warn(
        '[Firmware] a drop of ${paths.length} file(s), none of them a '
        '.tgz, was refused; the card keeps whatever file it held',
      );
      if (mounted) {
        QNotification.show(
          context,
          message: context.l10n.fwuOnlyTgz,
          type: QNotificationType.warning,
        );
      }
      return;
    }
    _fw.setChannel(entry, kCustomFirmwareChannelId);
    _onPickedFile(archives.first);
  }

  /// Whether [path] names a `.tgz` archive - the card's one accepted kind,
  /// by the extension alone: the platform hands a path, and the extension is
  /// all of it that survives the drop.
  static bool _isTgzArchive(String path) => path.toLowerCase().endsWith('.tgz');

  /// The button's picker's answer, up from it: the same state a drop fills,
  /// so the button redraws as INSTALL under the file's name and the next
  /// press installs it, whatever the channel says.
  void _onPickedFile(String path) {
    setState(() => _localFile = path);
  }

  void _openChangelog(FirmwareEntry entry, FirmwareVersion version) {
    // No `DeviceScope` around this any more: it is provided above the
    // Navigator, so a pushed route is inside it - ADR 0011. It used to be
    // re-provided here, and this was the only push that remembered to.
    //
    // `clientOf`, and that matters more here than at a read in a `build`.
    // Nothing clears `Element._dependencies` on a rebuild - only `activate`
    // and `deactivate` touch it - so a listening read from a callback is a
    // *standing* dependency for the element's life, not one that lapses at the
    // next build. This card is the device screen's heaviest, and one tap on a
    // changelog used to subscribe it to the five-second info poll until the
    // screen went away. #344.
    final client = DeviceScope.clientOf(context);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FirmwareChangelogPage(
          entry: entry,
          version: version,
          changelog: version.changelog,
          fetchState: _fw.fetchStateFor(entry),
          latestVersion: _fw.latestVersionFor(entry),
          deviceVersion: widget.deviceVersion,
          deviceInfo: widget.deviceInfo,
          selectedChannelId: _fw.selectedChannelId(entry),
          selectedVariant: _fw.selectedVariant(entry),
          client: client,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final config = _fw.config;
    if (config.firmwares.isEmpty) return const SizedBox.shrink();

    // The device scope owns the client; this card is always built inside one.
    // Reading it here rather than holding `FlipperOneClient().get()` in a
    // field is what lets a widget test mount this against a fake - ADR 0002.
    final client = DeviceScope.clientOf(context);

    final entry = config.firmwares[_page.clamp(0, config.firmwares.length - 1)];
    final fetchState = _fw.fetchStateFor(entry);
    final latestVersion = _fw.latestVersionFor(entry);
    final latestFirmware = _fw.latestFirmwareFor(entry);
    final hasChangelog = latestFirmware?.changelog.trim().isNotEmpty ?? false;

    return FileDropRegion(
      // No label: the card is too dense for a paragraph over it - the icon
      // says "drop here" and the traced outline says where, and a label
      // would cover the card's contents while the file hovers. The archive
      // page's body, a whole screen, is the one place a label belongs.
      label: null,
      onFiles: (paths, unreadable) => _onDropFiles(entry, paths, unreadable),
      overlayMargin: const EdgeInsets.symmetric(horizontal: 14),
      overlayRadius: 10,
      child: FlipperPageCard(
        title: context.l10n.firmwareUpdateTitle,
        // `trailingValue`, not `trailing`: this chip is text in a border, so it
        // grows with the text scale while the card's width does not, and in the
        // pinned slot it took the title's room and then ran the header off the
        // right edge. `page_card.dart` has both slots' contracts. #474
        trailingValue: hasChangelog
            ? _WhatsNewButton(
                onTap: () {
                  if (latestFirmware != null) {
                    _openChangelog(entry, latestFirmware);
                  }
                },
              )
            : null,
        child: Column(
          children: [
            if (config.isSingle) _slide(entry) else _carousel(config),
            _FirmwareControls(
              entry: entry,
              fetchState: fetchState,
              channelId: _fw.selectedChannelId(entry),
              channels: _fw.channelsFor(entry),
              variant: _fw.selectedVariant(entry),
              showVariant: _fw.hasVariants(entry),
              localFile: _localFile,
              onChannelChanged: (channelId) => _fw.setChannel(entry, channelId),
              onVariantChanged: (variant) => _fw.setVariant(entry, variant),
              onFilePicked: _onPickedFile,
            ),
            FirmwareUpdateButton(
              key: ValueKey(
                '${entry.shortName}:${_fw.selectedChannelId(entry)}:'
                '${_fw.selectedVariant(entry).name}:${latestVersion ?? ''}:'
                '${widget.deviceVersion ?? ''}',
              ),
              entry: entry,
              fetchState: fetchState,
              latestVersion: latestVersion,
              deviceVersion: widget.deviceVersion,
              deviceInfo: widget.deviceInfo,
              selectedChannelId: _fw.selectedChannelId(entry),
              selectedVariant: _fw.selectedVariant(entry),
              client: client,
              onRetry: () => _fw.retryDirectory(entry),
              localFile: _localFile,
              onPick: _onPickedFile,
              // The seam crosses a file boundary, which is all this ignore
              // covers: the card forwards what its own constructor received,
              // and only a test ever sets it.
              // ignore: invalid_use_of_visible_for_testing_member
              install: widget.install,
            ),
          ],
        ),
      ),
    );
  }

  /// The height the carousel keeps whether or not its slides need it.
  ///
  /// The 110 the carousel was *fixed* at before #471, which is the whole
  /// reason the number survives: as a cap it clipped, and as a floor it means
  /// the card looks exactly as it did at the default text size while still
  /// growing when a wrapped name needs more. It is not a measurement of
  /// anything - a slide at the default scale wants 76 - which is why it is a
  /// floor and not the height.
  static const double _carouselMinHeight = 110;

  /// One slide, built the same way wherever it is needed.
  ///
  /// Two places need it, and that they build the same thing is the whole of
  /// why [_carousel]'s height is right: see the `Stack` there.
  Widget _slide(FirmwareEntry firmware) => _FirmwareSlide(
    entry: firmware,
    fetchState: _fw.fetchStateFor(firmware),
    latestVersion: _fw.latestVersionFor(firmware),
  );

  Widget _carousel(FirmwareConfig config) {
    return Row(
      children: [
        _CarouselNavButton(
          icon: Icons.chevron_left,
          enabled: _page > 0,
          onTap: () => _goToPage(_page - 1),
        ),
        Expanded(
          // **The height is the tallest slide's, measured, not a constant.**
          // This was `SizedBox(height: 110)` around the whole row, and 110 was
          // never measured: a slide's 22pt name wraps as soon as its slot gets
          // narrow, so the height a slide needs is set by how many lines that
          // name takes - which depends on the firmware's own name and on the
          // text scale, and no multiple of 110 predicts it. Pumped through
          // `test/firmware_fixture.dart` at a 360 dp window it overflowed by
          // 10 pixels at a scaler of 1.3, 163 at 2.0 and 555 at 3.1, and by 73
          // at 1.3 on a 320. 1.3 is one step up from default in Android's own
          // settings, so this was never an accessibility corner. #471
          //
          // A `PageView` is a viewport and has no height of its own, so
          // "size to the content" has to be arranged. Every slide is built
          // here, kept in the layout by `maintainSize` and painted by nothing,
          // so this `Stack` is as tall as the tallest of them - a `Stack`
          // sizes to its largest non-positioned child - and the viewport fills
          // that.
          //
          // The tallest of all of them rather than the current one, which
          // would be less whitespace and is the wrong trade: the height would
          // then change under the slide mid-swipe, moving the controls below
          // it while a finger is down. This way the card is one height for a
          // given width and scale, which is what it looked like before - it
          // just stops being 110 of them.
          //
          // The cost is every slide built per **rebuild** - not per layout,
          // which never rebuilds them - against the one or two a
          // `PageView.builder` builds on its own. That is two extra slides
          // here, `config.firmwares` being a const list of two, and this card
          // rebuilds often: `DeviceScope` is driven by a five-second battery
          // poll. A slide is an `Image.asset` the cache already holds plus two
          // `Text`s, and the hidden copies are never painted, never hit-tested
          // and not in the semantics tree. Measuring only the text would be
          // cheaper and would be a second copy of the slide's geometry to keep
          // in step - [_slide] is what both sides build so that cannot drift.
          //
          // [_carouselMinHeight] keeps the 110 as a **floor**, which is the
          // difference between fixing the overflow and redesigning the card.
          // Where the name fits beside its image a slide wants 76 - the image
          // and the padding - so sizing purely to content would have taken 34
          // pixels of breathing room off the carousel for every user wide
          // enough for that, which is every phone from about 350 dp up. The
          // floor does not bind below that: see [_FirmwareSlide], where the
          // longer of the two names moves under its image and the slide wants
          // about 124.
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: _carouselMinHeight),
            child: Stack(
              children: [
                for (final firmware in config.firmwares)
                  Visibility(
                    visible: false,
                    maintainSize: true,
                    maintainAnimation: true,
                    maintainState: true,
                    child: _slide(firmware),
                  ),
                Positioned.fill(
                  child: PageView.builder(
                    controller: _pageController,
                    itemCount: config.firmwares.length,
                    onPageChanged: _onPageChanged,
                    itemBuilder: (_, i) => _slide(config.firmwares[i]),
                  ),
                ),
              ],
            ),
          ),
        ),
        _CarouselNavButton(
          icon: Icons.chevron_right,
          enabled: _page < config.firmwares.length - 1,
          onTap: () => _goToPage(_page + 1),
        ),
      ],
    );
  }
}

class _FirmwareSlide extends StatelessWidget {
  const _FirmwareSlide({
    required this.entry,
    required this.fetchState,
    required this.latestVersion,
  });

  final FirmwareEntry entry;
  final FirmwareFetchState fetchState;
  final String? latestVersion;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 6),
      // **A `Wrap`, so the name can take a line of its own below the image.**
      // It was a `Row` of the image and an `Expanded` column, which left the
      // name `window - 186` to work in - 28 of card margin, 56 of nav buttons,
      // 28 of slide padding, the 62 image and the 12 gap - so 174 dp on a 360
      // dp phone. It wrapped there first and drove the slide past the
      // carousel's old fixed height from a scaler of 1.3.
      //
      // Not because the name is unbounded: `entry.name` is one of two
      // compile-time constants in `components/config.dart`, and only the 12pt
      // version line below it comes from the feed. It is because of what the
      // longer of the two measures. 'Official firmware' at 22/w700 in the
      // engine's own Roboto is **164.2 dp**, so it fits that slot from about
      // 350 dp of window up and not below, and no fixed slot survives a
      // scaler of 3.1 at any width.
      //
      // The same answer as #463's rows and this card's `trailingValue`, and it
      // works for the reason that one does: a soft-wrapping `Text` reports its
      // intrinsic width while it fits one line, so a name with room stays
      // beside the image; once it wraps it claims the whole run, which drops
      // it below the image and hands it the full width.
      //
      // **What that changes at the default text size**, which is the one thing
      // here a user sees without touching a setting: from about 350 dp up,
      // nothing - both names sit beside their image as before, on one line.
      // Below it, on a 320 dp phone or a 390 dp iPhone with Display Zoom on,
      // 'Official firmware' moves from two wrapped lines beside its image to
      // one line under it, and that slide wants about 124 where the old box
      // gave it 110. #471
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: _imageGap,
        runSpacing: _runGap,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Image.asset(
              entry.assetPath,
              width: _imageSide,
              height: _imageSide,
              fit: BoxFit.cover,
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                entry.name,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: colors.accent,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                fetchState.isLoading
                    ? context.l10n.firmwareChecking
                    : (latestVersion ?? '—'),
                style: TextStyle(fontSize: 12, color: colors.textMuted),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// The firmware image's side, and the gap between it and the name while the
  /// two share a line.
  ///
  /// Both were literals in the `Row` this replaced. They are constants now
  /// because the `Wrap` reads the gap as its `spacing` rather than as a
  /// `SizedBox` between two children, and because `firmware_card_fit_test`
  /// asserts the image keeps its size at every scale - an image that grew
  /// with the text would be a different fix from this one.
  static const double _imageSide = 62;
  static const double _imageGap = 12;

  /// The gap between the image and a name that has dropped below it.
  static const double _runGap = 6;

  static String _variantLabel(UnleashedVariant v) => switch (v) {
    UnleashedVariant.base => l10n.firmwareVariantDefault,
    UnleashedVariant.compact => l10n.firmwareVariantCompact,
    UnleashedVariant.extraPacks => l10n.firmwareVariantExtra,
  };
}

class _FirmwareControls extends StatelessWidget {
  const _FirmwareControls({
    required this.entry,
    required this.fetchState,
    required this.channelId,
    required this.channels,
    required this.variant,
    required this.showVariant,
    required this.localFile,
    required this.onChannelChanged,
    required this.onVariantChanged,
    required this.onFilePicked,
  });

  final FirmwareEntry entry;
  final FirmwareFetchState fetchState;
  final String channelId;
  final List<FirmwareDirectoryChannel> channels;
  final UnleashedVariant variant;
  final bool showVariant;

  /// The archive this card holds, when it holds one - dropped onto it, or
  /// picked with the button's own picker - and the file row below says so.
  ///
  /// The file row takes the variant row's *slot*, the same height and the
  /// same style: while the card holds a file, moving the channel between
  /// Custom and a server's channels swaps one row for the other and never
  /// changes the card's size, and the row always answers "which archive
  /// will this card flash" - a channel's build or the held file's name.
  final String? localFile;

  final ValueChanged<String> onChannelChanged;
  final ValueChanged<UnleashedVariant> onVariantChanged;

  /// The file row's picker's answer, up from it: the very callback the
  /// button's own pick feeds, so a re-pick fills the state a drop does.
  final ValueChanged<String> onFilePicked;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final accent = colors.accent;
    // None when the selected channel is not on offer, which the placeholder
    // then says. It used to be the first channel instead, and with no
    // directory that is custom - so a card whose button said CAN'T CHECK had a
    // dropdown above it claiming a channel nobody had chosen. #627.
    final selectedChannel = FirmwareController.matchChannel(
      channels,
      channelId,
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 2),
      child: Column(
        children: [
          SettingsDropdown<FirmwareDirectoryChannel>(
            title: context.l10n.firmwareUpdateChannel,
            value: selectedChannel,
            items: channels,
            labelOf: (channel) => channel.title,
            descriptionOf: (channel) => channel.description,
            accent: accent,
            placeholder: fetchState.isLoading
                ? context.l10n.firmwareLoading
                : context.l10n.firmwareUnavailable,
            onChanged: (channel) => onChannelChanged(channel.id),
          ),
          // The file row is always here, under the channel row - a place the
          // card's controls answer "which archive" in, not only its button.
          // It is the dropdown's own rectangle by construction (both rows
          // build through [_ValueChip]), and it keeps the variant row's slot
          // while a file is held: the variant row comes back only once the
          // file is gone, so the card never grows a third row under a file.
          const SizedBox(height: 8),
          if (localFile case final file?)
            _ValueRow(
              title: context.l10n.firmwareFileRow,
              chip: _ValueChip(
                text: basename(file.replaceAll(r'\', '/')),
                textColor: accent,
                chevronColor: colors.textSecondary,
                onTap: () => _pickArchive(context, file),
              ),
            )
          else
            _ValueRow(
              title: context.l10n.firmwareFileRow,
              chip: _ValueChip(
                text: context.l10n.firmwareFileRowNone,
                textColor: colors.textMuted,
                chevronColor: colors.textMuted,
                onTap: () => _pickArchive(context, null),
              ),
            ),
          if (localFile == null && showVariant) ...[
            const SizedBox(height: 8),
            SettingsDropdown<UnleashedVariant>(
              title: context.l10n.firmwareBuildVariant,
              value: variant,
              items: UnleashedVariant.values,
              labelOf: _FirmwareSlide._variantLabel,
              descriptionOf: (variant) => switch (variant) {
                UnleashedVariant.base =>
                  context.l10n.firmwareVariantDefaultDescription,
                UnleashedVariant.compact =>
                  context.l10n.firmwareVariantCompactDescription,
                UnleashedVariant.extraPacks =>
                  context.l10n.firmwareVariantExtraDescription,
              },
              accent: accent,
              placeholder: context.l10n.firmwareUnavailable,
              onChanged: onVariantChanged,
            ),
          ],
        ],
      ),
    );
  }

  /// The file row's chip's tap: the archive picker, opened where the user
  /// expects it. With a file already on the card, that is the folder holding
  /// it - someone replacing a file knows where it is, and a picker opening
  /// elsewhere makes them navigate back to it. Without one, it is the folder
  /// this card's picker remembered ([pickerStart]), the same place the
  /// button's own pick opens at.
  ///
  /// The answer goes up through the very callback the button's own pick
  /// feeds, so a pick fills the state a drop does and the button offers to
  /// install the new file.
  Future<void> _pickArchive(BuildContext context, String? current) async {
    // Read before the awaits: the page can go while the picker is open, and
    // `context.l10n` after an async gap is a use of a context that may be
    // gone. The button's own pick reads its strings the same way.
    final l10n = context.l10n;
    final PlatformFile? file;
    try {
      final start = current == null
          ? await pickerStart(PickerPlace.firmware)
          : dirname(current.replaceAll(r'\', '/'));
      file = await FilePicker.pickFile(
        dialogTitle: l10n.fwuPickArchiveTitle,
        type: FileType.custom,
        // The card flashes .tgz and nothing else, so the picker offers .tgz
        // and nothing else - the same refusal the drop gives, before the
        // file is even chosen.
        allowedExtensions: const ['tgz'],
        initialDirectory: start,
      );
    } catch (e, st) {
      // A plugin that is missing or refuses on this platform rejects here,
      // and the tap reaches this from a VoidCallback - so without a catch
      // the rejection is discarded and lands in the log as [uncaught], the
      // button's own reason for having this.
      LogService.error(
        "[Firmware] the file row's archive picker failed: "
        '${LogService.describe(e, st)}',
      );
      if (!context.mounted) return;
      QNotification.show(
        context,
        message: context.l10n.fwuAborted('$e'),
        type: QNotificationType.error,
      );
      return;
    }
    // Cancelled. Genuinely nothing to report.
    if (file == null) return;
    final picked = file.path;
    if (picked == null) {
      LogService.warn(
        '[Firmware] the file row\'s picker returned ${file.name} with no '
        'usable path; the card keeps the file it held',
      );
      if (!context.mounted) return;
      QNotification.show(
        context,
        message: context.l10n.fwuAborted('no usable path'),
        type: QNotificationType.error,
      );
      return;
    }
    onFilePicked(picked);
  }
}

/// One value row of the firmware card's controls: a setting's title beside
/// the tap target showing its current value, or above it once both will not
/// fit one line.
///
/// [SettingsDropdown]'s channel and variant rows and the file row that
/// replaces the variant row while the card holds a file are all built
/// through here, so all three share the title's style, the chip's style and
/// this `Wrap` rule between them - the file row's rectangle being the
/// dropdown's rectangle is then a fact of construction, not a resemblance.
///
/// ## The two arrangements, and why there are two
///
/// A title and a value on one line stop fitting on one line at some text
/// size, and this one did it badly: the title was an `Expanded` beside an
/// inflexible dropdown, so the dropdown took its whole intrinsic width - its
/// value plus 22 of padding and border, the 6 before the chevron and the
/// chevron's 18, none of which follows the text scaler because nothing here
/// sets `Icon.applyTextScaling` - and the title got the remainder. At a
/// scaler of 2 that remainder fell to about one glyph, and `Text` with no
/// `maxLines` wraps per character: a vertical column of letters, tall enough
/// to push the build-variant row and the update button off the screen. #463.
///
/// So the row is kept only while both strings fit it whole, and below that
/// the title moves above the dropdown instead. Of the three fixes the issue
/// weighed, this is the one that keeps both strings intact at every scaler:
/// ellipsising the value would bring the #425 trap here - a cut value that
/// cannot be told from another cut value, which in #425 was the bottom bar
/// drawing "Syncing" and "Synced" as the same word - and clamping the title
/// to two lines leaves the user reading "Кан..." for the setting they are
/// changing.
///
/// ## A `Wrap`, and not a measurement
///
/// The arrangement is the layout's own decision. A `Wrap` puts a child on a
/// new run when the run it is on cannot hold it with [_gap] to spare, which
/// is this rule exactly, and `spaceBetween` keeps the chip against the
/// trailing edge while the two share a run. Two children, no arithmetic.
///
/// The draft before this one computed it instead, with a `TextPainter` over
/// each string and a constant for the dropdown's chrome. It worked, and every
/// defect available to it was in the model rather than in the layout: the
/// chrome constant left out the `Border.all` pixel `Container` adds outside
/// its padding on each side, which is nothing anywhere except at the width
/// where the decision is made; `Text` merges `FontWeight.bold` over its style
/// under the system bold-text setting, so a probe reading `w500` measures a
/// paragraph drawn at `w700`; and a `MediaQuery` letter- or word-spacing
/// override is applied by `Text` to the *span* rather than to the style, so a
/// probe could not see it at all. `TabLabel` in `lib/app/nav_bar.dart` records
/// the same three for the same reason - it retired a two-probe fit in favour
/// of a `FittedBox` - and this is that note taken rather than re-learned.
///
/// On the channel row the value is **server data**, which is why no width
/// threshold would have done either: a channel's title comes from the
/// firmware directory (`directory.dart`'s `_presentation(json, 'title')`), so
/// nothing picked here and no ARB kept short survives a longer channel title
/// shipping upstream. The variant row's three values and both placeholders
/// are ARB strings, and a translator can lengthen those just as freely. The
/// file row's value is the file's own name, which a long download directory
/// makes long for the user, and it wraps inside the chip for the same reason.
///
/// ## It wants a bounded width, as the `Expanded` it replaces did
///
/// Because it claims the whole of it: a `Wrap` is as wide as its children, and
/// the `Column` these sit in centres anything narrower than itself, so without
/// `width: double.infinity` the rows would hug their content and drift to
/// the middle of the card. An infinite width then makes that `SizedBox`
/// infinite, which is an assertion of its own - the old row's was the
/// `RenderFlex` one, since `Expanded` is `FlexFit.tight`.
///
/// What bounds it is the call site and nothing here: all of these rows are
/// built by `_FirmwareControls`, inside `FlipperPageCard`, inside the device
/// page's `ListView`. The card's own `Container(width: double.infinity)` is
/// **not** what does it - that propagates an incoming bound and forces
/// infinity where there is none.
///
/// A case pins the full width rather than the bound, because filling the card
/// is the part a caller depends on.
class _ValueRow extends StatelessWidget {
  const _ValueRow({required this.title, required this.chip});

  final String title;
  final Widget chip;

  /// The gap the title keeps from the chip beside it.
  ///
  /// `Wrap.spacing` is both the gap it draws and the room it insists on
  /// before it will keep two children on one run, so "fits" is "fits with
  /// room to read" rather than "the two strings touch" - and the two cannot
  /// disagree, because they are the same number read once.
  static const double _gap = 8;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
      // Fills the card rather than hugging its text; the class doc has why a
      // `Wrap` needs saying so where the `Row` did not.
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          // Holds the chip against the trailing edge while the two share a
          // run, which is what the `Expanded` used to do. With one child on
          // a run there is nothing to space, so a stacked title sits at the
          // leading edge.
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: _gap,
          runSpacing: 6,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: colors.textPrimary,
              ),
            ),
            chip,
          ],
        ),
      ),
    );
  }
}

/// The tap target beside a setting's title that shows its current value:
/// the value's text in a bordered rounded rectangle, with a chevron.
///
/// Both of the card's value rows are built through here - the two
/// [SettingsDropdown] rows, and the file row that takes the variant row's
/// slot while the card holds a file - so the file row's rectangle is the
/// dropdown's rectangle *by construction*: one border, one radius, one
/// padding, one `Flexible` text, one chevron, and a change to any of them
/// moves both.
class _ValueChip extends StatelessWidget {
  const _ValueChip({
    required this.text,
    required this.textColor,
    required this.chevronColor,
    this.onTap,
  });

  final String text;
  final Color textColor;
  final Color chevronColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            border: Border.all(color: context.appColors.divider),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // `Flexible`, so a value too long for the card wraps inside
              // the chip rather than overflowing it: `Wrap` hands each
              // child its own maxWidth, which here is the card's width.
              Flexible(
                child: Text(
                  text,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: textColor,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Icon(Icons.expand_more, size: 18, color: chevronColor),
            ],
          ),
        ),
      ),
    );
  }
}

/// A setting's title beside a tap target showing its current value, or
/// above it once both will not fit one line. The row's layout - and why it
/// is a `Wrap` - are [_ValueRow]'s, shared with the firmware file row.
///
/// `@visibleForTesting` so `test/firmware_dropdown_fit_test.dart` can drive
/// the contract at a scaler, and `test/choice_row_test.dart` can open its
/// dialog; nothing outside this file builds one.
@visibleForTesting
class SettingsDropdown<T> extends StatelessWidget {
  const SettingsDropdown({
    super.key,
    required this.title,
    required this.value,
    required this.items,
    required this.labelOf,
    required this.descriptionOf,
    required this.accent,
    required this.placeholder,
    required this.onChanged,
  });

  final String title;
  final T? value;
  final List<T> items;
  final String Function(T) labelOf;
  final String Function(T) descriptionOf;
  final Color accent;
  final String placeholder;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return _ValueRow(title: title, chip: _dropdown(context, context.appColors));
  }

  Widget _dropdown(BuildContext context, QAppColors colors) {
    return _ValueChip(
      text: value == null ? placeholder : labelOf(value as T),
      textColor: value == null ? colors.textMuted : accent,
      chevronColor: value == null ? colors.textMuted : colors.textSecondary,
      onTap: items.isEmpty ? null : () => _showPicker(context, colors),
    );
  }

  Future<void> _showPicker(BuildContext context, QAppColors colors) async {
    final selected = await showDialog<T>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: colors.card,
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: colors.textPrimary,
                    ),
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < items.length; i++) ...[
                          _option(context, items[i]),
                          if (i != items.length - 1)
                            Divider(height: 1, color: colors.divider),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (selected != null) onChanged(selected);
  }

  Widget _option(BuildContext context, T item) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => Navigator.of(context).pop(item),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: ChoiceRow(
            title: labelOf(item),
            subtitle: descriptionOf(item),
            selected: item == value,
          ),
        ),
      ),
    );
  }
}

class _WhatsNewButton extends StatelessWidget {
  const _WhatsNewButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(30),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(30),
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: colors.divider),
            borderRadius: BorderRadius.circular(30),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 13, color: colors.textSecondary),
              const SizedBox(width: 4),
              // **`Flexible`, or the chip overflows itself.** The header
              // bounds this widget now - a `Wrap` hands each child its own
              // `maxWidth` - but an inflexible `Text` inside this `Row` is
              // laid out with an unbounded main axis whatever the `Row` was
              // given, so it demanded its full single-line width and this
              // `Row` reported the same 102 pixels the header used to: the
              // overflow moved one widget inwards rather than going away.
              // Measured at a 360 dp window and a scaler of 3.1, plus 9.5 at
              // 320/2.0 and 142 at 320/3.1. #474
              //
              // `Flexible` and not `Expanded`: a loose fit, so the chip is
              // still only as wide as its label while the label fits, which
              // is what keeps the border tight around two words at the
              // default scale.
              Flexible(
                child: Text(
                  context.l10n.firmwareWhatsNew,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CarouselNavButton extends StatelessWidget {
  const _CarouselNavButton({
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return SizedBox(
      width: 28,
      child: Center(
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 18),
            child: Icon(
              icon,
              size: 20,
              color: enabled ? colors.textPrimary : colors.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}
