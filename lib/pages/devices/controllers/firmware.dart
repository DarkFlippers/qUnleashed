import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../components/config.dart';
import '../../../theme/theme.dart';
import '../firmware/directory.dart';
import '../firmware/repository.dart';
import '../firmware/update_settings.dart';
import '../../../services/guarded.dart';

class FirmwareController extends ChangeNotifier {
  FirmwareController() {
    _repo.addListener(_onRepoChanged);
    unawaited(guarded('[Firmware] restore selections', _restore));
    _repo.prefetchAll();
  }

  final FirmwareConfig config = QAppThemeController.instance.config;
  final FirmwareRepository _repo = FirmwareRepository.instance;
  final UpdateSettingsStore _settings = UpdateSettingsStore.instance;

  final Map<String, _Selection> _selections = {};

  /// What [entry]'s directory is doing. See [FirmwareFetchState].
  ///
  /// Before #118 this was a bool derived from a missing directory, and a fetch
  /// that failed never gets one - so the card's version line read "Checking…"
  /// and its channel dropdown "Loading…" for the rest of the session, on every
  /// firmware, with nothing anywhere to say why.
  FirmwareFetchState fetchStateFor(FirmwareEntry entry) =>
      _repo.stateFor(entry);

  List<FirmwareDirectoryChannel> channelsFor(FirmwareEntry entry) =>
      _channelsForDirectory(_repo.directoryFor(entry));

  /// Set once the controller is gone, so the stored-settings read - which is
  /// started in the constructor and cannot be cancelled - does not notify a
  /// disposed notifier. Leaving the devices page inside that window otherwise
  /// asserts in debug and profile builds.
  bool _disposed = false;

  /// The channel the card speaks about for [entry].
  ///
  /// Release until something settles it - a stored choice, a tap, or the
  /// fallback once a directory is in hand - because release is what that
  /// fallback prefers. It used to be custom, the one channel that needs no
  /// directory, and a launch that never got one stayed there: a card offering
  /// nothing but a file picker, with no word that the update server had not
  /// answered. #627.
  String selectedChannelId(FirmwareEntry entry) {
    final selected = _selections[entry.shortName]?.channelId;
    if (selected != null && selected.isNotEmpty) return selected;
    return FirmwareChannel.release.id;
  }

  UnleashedVariant selectedVariant(FirmwareEntry entry) =>
      _supportsVariantSelection(entry, selectedChannelId(entry))
      ? (_selections[entry.shortName]?.variant ?? UnleashedVariant.extraPacks)
      : UnleashedVariant.extraPacks;

  bool hasVariants(FirmwareEntry entry) =>
      _supportsVariantSelection(entry, selectedChannelId(entry));

  String? latestVersionFor(FirmwareEntry entry) {
    final parser = parserForEntry(entry);
    if (entry.shortName == 'unlshd' && parser is UnleashedParser) {
      return parser.getDisplayVersion(
        selectedChannelId(entry),
        variant: selectedVariant(entry),
      );
    }
    final dir = _repo.directoryFor(entry);
    return dir?.channelById(selectedChannelId(entry))?.latest?.version;
  }

  FirmwareVersion? latestFirmwareFor(FirmwareEntry entry) {
    final dir = _repo.directoryFor(entry);
    return dir?.channelById(selectedChannelId(entry))?.latest;
  }

  void ensureDirectory(FirmwareEntry entry) => _repo.ensure(entry);

  /// Asks for [entry]'s directory again, after a fetch that failed.
  ///
  /// Completes once that attempt is over - at once, when a fetch is already in
  /// flight. A failure is recorded rather than thrown; only the two errors
  /// the repository refuses to absorb, out of memory and stack overflow,
  /// reject.
  Future<void> retryDirectory(FirmwareEntry entry) => _repo.retry(entry);

  void setChannel(FirmwareEntry entry, String channelId) {
    final selection = _selectionFor(entry.shortName);
    selection.channelId = channelId;
    selection.channelPicked = true;
    // The variant is deliberately left alone. selectedVariant already reports
    // the packaged one for a channel that has no variants, so overwriting it
    // here changed nothing on screen and only discarded what the user had
    // chosen - which then came back on the next launch, because the store
    // still held it.
    // Only the channel: the variant sitting in the selection may be a default
    // nobody chose, and writing it would make it look like one they did.
    unawaited(
      guarded(
        '[Firmware] remember channel',
        () => _settings.remember(entry.shortName, channelId: channelId),
      ),
    );
    notifyListeners();
  }

  void setVariant(FirmwareEntry entry, UnleashedVariant variant) {
    final selection = _selectionFor(entry.shortName);
    selection.variant = variant;
    selection.variantPicked = true;
    unawaited(
      guarded(
        '[Firmware] remember variant',
        () => _settings.remember(entry.shortName, variant: variant),
      ),
    );
    notifyListeners();
  }

  /// Applies the stored choices, then lets the fallback fill in the rest.
  ///
  /// [UpdateSettingsStore.load] handles its own failures, so a read that did
  /// not work leaves every selection unset and the fallback fills them in once
  /// a directory is in hand - which is where a first run starts from anyway.
  /// Until then an unset selection reads as release: see [selectedChannelId].
  Future<void> _restore() async {
    await _settings.load();
    if (_disposed) return;
    for (final entry in config.firmwares) {
      final selection = _selectionFor(entry.shortName);
      // A tap that landed while this was reading wins, per field: the user is
      // looking at what they just chose, and replacing it under them would be
      // worse than forgetting it.
      if (!selection.channelPicked) {
        final channelId = _settings.channelFor(entry.shortName);
        if (channelId != null) {
          selection.channelId = channelId;
          // A stored choice is a user choice, so the fallback must not treat
          // it as an unpicked default and quietly move off the custom channel.
          selection.channelPicked = true;
        }
      }
      if (!selection.variantPicked) {
        // Assigned rather than ??=: the variant may already hold a default
        // that setChannel wrote when moving to a channel without variants, and
        // a stored choice should win over that.
        final variant = _settings.variantFor(entry.shortName);
        if (variant != null) selection.variant = variant;
      }
    }
    _applyFallbacks();
  }

  void _onRepoChanged() => _applyFallbacks();

  void _applyFallbacks() {
    for (final entry in config.firmwares) {
      _applyChannelFallback(entry);
    }
    notifyListeners();
  }

  void _applyChannelFallback(FirmwareEntry entry) {
    final selection = _selectionFor(entry.shortName);
    final directory = _repo.directoryFor(entry);
    // Nothing has been fetched yet, so the only channel on offer is the custom
    // one, and that is not a choice anything here can make. A remembered
    // channel cannot be checked against it, and replacing one is a decision
    // the directory's arrival can never undo: the replacement counts as
    // picked, which is exactly what stops the clause below from correcting
    // it. With nothing remembered, settling on custom is what left an offline
    // launch with a file picker and no reason for it (#627) - the selection
    // stays empty instead, and [selectedChannelId] reads it as release.
    // [FirmwareRepository.directoryFor] reads the parser's in-memory copy,
    // which is empty until a run's first fetch succeeds - even one the disk
    // cache answers - so this is every cold start, not an edge case.
    if (directory == null) return;
    final channels = _channelsForDirectory(directory);
    final selected = selection.channelId;
    final match = matchChannel(channels, selected);
    final hasReal = channels.any((c) => c.id != kCustomFirmwareChannelId);
    final needsFallback =
        match == null ||
        (!selection.channelPicked &&
            hasReal &&
            selected == kCustomFirmwareChannelId);
    if (!needsFallback) {
      // The feed renamed the channel the user picked. Keeping the choice under
      // the id the directory now uses means every later lookup finds it,
      // rather than the choice being quietly discarded on a rename.
      if (match.id != selected) selection.channelId = match.id;
      return;
    }

    final fallback = channels.firstWhere(
      (channel) => channel.id == 'release',
      orElse: () => channels.firstWhere(
        (c) => c.id != kCustomFirmwareChannelId,
        orElse: () => channels.first,
      ),
    );
    selection.channelId = fallback.id;
  }

  /// Finds [id] among [channels] the way the directory itself does - by the
  /// channel's aliases, not by an exact string match.
  ///
  /// Hands back an element of [channels] itself, so a dropdown built over the
  /// same list finds it among its items.
  static FirmwareDirectoryChannel? matchChannel(
    List<FirmwareDirectoryChannel> channels,
    String? id,
  ) {
    if (id == null) return null;
    final normalized = FirmwareChannel.fromId(id);
    for (final channel in channels) {
      if (channel.id == id) return channel;
      if (normalized != null &&
          FirmwareChannel.fromId(channel.id) == normalized) {
        return channel;
      }
    }
    return null;
  }

  List<FirmwareDirectoryChannel> _channelsForDirectory(FirmwareDirectory? dir) {
    final real = (dir?.channels ?? const <FirmwareDirectoryChannel>[])
        .where((channel) => channel.hasVersions)
        .toList();
    return [...real, buildCustomChannel()];
  }

  bool _supportsVariantSelection(FirmwareEntry entry, String channelId) {
    if (entry.shortName != 'unlshd') return false;
    final channel = FirmwareChannel.fromId(channelId);
    return channel == FirmwareChannel.release ||
        channel == FirmwareChannel.development;
  }

  _Selection _selectionFor(String key) =>
      _selections.putIfAbsent(key, _Selection.new);

  @override
  void dispose() {
    _disposed = true;
    _repo.removeListener(_onRepoChanged);
    super.dispose();
  }
}

class _Selection {
  String? channelId;
  UnleashedVariant? variant;

  /// Tracked per field: a tap on one selector says nothing about the other,
  /// and treating it as though it did let a variant chosen mid-read be
  /// reverted on screen while still being written to disk.
  bool channelPicked = false;
  bool variantPicked = false;
}
