// Reads the card held to the Flipper's back: its UID, ATQA and SAK, which is
// all a reader sees of it before it authenticates. The NFC app does it over
// RPC DataExchange: sent "read_uid" with no file loaded, it polls for an
// ISO 14443-3A card and sends back one line once it has one.
import 'dart:async';
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/foundation.dart';

import '../../../components/archive/category.dart';
import '../../../services/emulate/service.dart';
import '../../../services/logging.dart';
import '../../../services/same_flipper.dart';
import 'mfc_dump.dart';

/// What the NFC app is sent to read a card. Firmware that does not know it
/// refuses it.
const readUidRequest = 'read_uid';

/// A card as the Flipper read it. [atqa] is high byte first.
typedef HeldCard = ({List<int> uid, List<int> atqa, int sak});

/// Why a card could not be read.
enum CardReadError {
  notConnected,

  /// Another app is open on the Flipper.
  busy,

  /// The firmware does not know [readUidRequest].
  firmware,

  /// The Flipper did not answer, or went, or answered with something else.
  failed,
}

class CardReadException implements Exception {
  const CardReadException(this.error);

  final CardReadError error;

  @override
  String toString() => 'CardReadException(${error.name})';
}

/// One read: a reader is not read with twice.
abstract interface class CardReader {
  /// The card held to the Flipper, once one is; null when [cancel] came
  /// first. Throws [CardReadException], whatever went wrong.
  Future<HeldCard?> read();

  /// Ends a [read] still waiting for a card.
  void cancel();
}

/// The NFC app's answer to [readUidRequest], as
/// `nfc_protocol_support_scene_rpc_read_done` writes it:
/// `Card uid 04A1B2C3 atqa 0004 sak 08`. Null for anything else.
@visibleForTesting
HeldCard? parseHeldCard(String reply) {
  final match = _replyLine.firstMatch(reply.trim());
  if (match == null) return null;
  final uid = compactHexBytes(match[1]!)!;
  if (uid.length != 4 && uid.length != 7 && uid.length != 10) return null;
  return (
    uid: uid,
    atqa: compactHexBytes(match[2]!)!,
    sak: int.parse(match[3]!, radix: 16),
  );
}

final _replyLine = RegExp(
  r'^Card uid ((?:[0-9A-F]{2})+) atqa ([0-9A-F]{4}) sak ([0-9A-F]{2})$',
);

class FlipperCardReader implements CardReader {
  /// Bound to the Flipper in front of the user now. ADR 0002.
  FlipperCardReader(this._client)
    : _flipper = SameFlipper(_client),
      _app = EmulateService(client: _client) {
    // Failed by the link while nothing waits on it yet, it would be reported
    // as uncaught; the await below still gets the error.
    _reply.future.ignore();
  }

  final FlipperClient _client;
  final SameFlipper _flipper;

  /// Opens and closes the NFC app; nothing is emulated.
  final EmulateService _app;

  final _reply = Completer<String?>();

  @override
  void cancel() {
    if (!_reply.isCompleted) _reply.complete(null);
  }

  @override
  Future<HeldCard?> read() => _flipper.binding.run(() async {
    // From before the request: a card already at the Flipper's back is
    // answered for at once.
    final replies = _client.notificationStream.listen(_onFrame);
    final link = _client.connectionStream.listen((state) {
      // Another Flipper is not holding the card, nor sending its reply.
      final gone =
          !state.connected ||
          state.event == FlipperConnectionEvent.deviceChanged;
      if (gone && !_reply.isCompleted) {
        _reply.completeError(const CardReadException(CardReadError.failed));
      }
    });
    try {
      final opened = await _app.open(ArchiveCategory.nfc.flipperAppName!);
      if (!opened.isOk) {
        throw CardReadException(switch (opened.error) {
          EmulateError.notConnected => CardReadError.notConnected,
          EmulateError.busy => CardReadError.busy,
          _ => CardReadError.failed,
        });
      }
      // Cancelled, or the link gone, while the app opened.
      if (!_reply.isCompleted) {
        try {
          await _client.appDataExchange(
            DataExchangeRequest(data: utf8.encode(readUidRequest)),
          );
        } on FlipperRpcAppCmdErrorException {
          throw const CardReadException(CardReadError.firmware);
        }
      }
      final reply = await _reply.future;
      if (reply == null) return null;
      final card = parseHeldCard(reply);
      if (card == null) {
        // Its length and not itself: whatever the shape, it holds the UID.
        LogService.warn(
          '[CardReader] a reply of another shape, ${reply.length} long',
        );
        throw const CardReadException(CardReadError.failed);
      }
      return card;
    } on CardReadException {
      rethrow;
    } catch (e, st) {
      // A request cut by a disconnect fails with a StateError, not an
      // Exception; anything else is a bug, still shown as a failed read.
      final line = '[CardReader] read failed: ${LogService.describe(e, st)}';
      e is StateError || e is Exception
          ? LogService.warn(line)
          : LogService.error(line);
      throw const CardReadException(CardReadError.failed);
    } finally {
      await replies.cancel();
      await link.cancel();
      // The app stops polling as it closes.
      await _app.stop();
    }
  });

  void _onFrame(Main frame) {
    if (!frame.hasAppDataExchangeRequest() || _reply.isCompleted) return;
    final text = utf8.decode(
      frame.appDataExchangeRequest.data,
      allowMalformed: true,
    );
    if (text.startsWith('Card ')) _reply.complete(text);
  }
}
