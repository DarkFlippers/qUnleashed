// Stands in for the system clipboard in tests: answers the four message
// channels super_native_extensions talks to, so the real super_clipboard
// flow runs - register a provider, write it, read items back - in place of
// a mock on `SystemChannels.platform`.
//
// One context per file, installed once. The impl singletons
// (SystemClipboard._instance, ClipboardReaderImpl, ClipboardWriterImpl,
// ReaderManagerImpl, DataProviderManagerImpl) capture the context the first
// time they are built, and the first test in a file to touch one locks it in
// for every test after. So `installFakeSystemClipboard()` goes at the top of
// `main`, its handlers dispatch to whichever FakeSystemClipboard the running
// test made, and a test's constructor installs itself and hands back on
// teardown.

import 'dart:async';

import 'package:flutter/services.dart' show MethodCall;
import 'package:flutter_test/flutter_test.dart';
import 'package:irondash_message_channel/irondash_message_channel.dart';
import 'package:super_native_extensions/src/native/context.dart';

/// Every plain-text format any target's codec decodes: iOS and macOS want
/// the UTIs, Windows the CF name, everything else text/plain. A read hands
/// all four, so a `TargetPlatformVariant` finds its own.
const _plainTextFormats = <String>[
  'public.utf8-plain-text',
  'public.plain-text',
  'text/plain',
  'NativeShell_CF_13',
];

final _context = MockMessageChannelContext();

FakeSystemClipboard? _current;

bool _installed = false;

/// Puts the fake's context in place before any super_clipboard singleton is
/// built. Idempotent; call from `main` of every file that uses
/// [FakeSystemClipboard].
void installFakeSystemClipboard() {
  if (_installed) return;
  _installed = true;
  setContextOverride(_context);
  _context.registerMockMethodCallHandler('ClipboardReader', _onClipboardReader);
  _context.registerMockMethodCallHandler(
    'DataReaderManager',
    _onDataReaderManager,
  );
  _context.registerMockMethodCallHandler(
    'DataProviderManager',
    _onDataProviderManager,
  );
  _context.registerMockMethodCallHandler('ClipboardWriter', _onClipboardWriter);
}

int _nextHandle = 0;

FakeSystemClipboard get _need {
  final current = _current;
  if (current == null) {
    throw StateError(
      'a clipboard channel was answered with no FakeSystemClipboard current - '
      'the test forgot to make one',
    );
  }
  return current;
}

Future<Object?> _onClipboardReader(MethodCall call) async {
  final current = _need;
  switch (call.method) {
    case 'newClipboardReader':
      // The head of the read chain: a refusal and a held read both happen
      // here, before any item exists.
      current.reads++;
      if (current.gate case final gate?) await gate.future;
      if (current.readFailure case final failure?) throw failure;
      return {
        'handle': _nextHandle++,
        'finalizableHandle': FinalizableHandle(-1),
      };
  }
  return null;
}

Future<Object?> _onDataReaderManager(MethodCall call) async {
  switch (call.method) {
    case 'getItems':
      // An empty clipboard - and an iOS refusal, which arrives the same way -
      // holds no items at all.
      final current = _need;
      return current.text == null ? <int>[] : [_nextHandle++];
    case 'getItemInfo':
      final args = call.arguments as Map;
      final handles = (args['itemHandles'] as Iterable).cast<int>();
      return {
        'items': [
          for (final handle in handles)
            {
              'handle': handle,
              'formats': _plainTextFormats,
              'synthesizedFormats': <String>[],
              'readVirtualFileFormats': <String>[],
              'copyVirtualFileFormats': <String>[],
              'suggestedName': null,
              'fileUriFormat': null,
            },
        ],
      };
    case 'getItemData':
      // Every plain-text codec takes the string as it is, so the mock need
      // not encode it.
      return _need.text;
    case 'disposeReader':
      return null;
  }
  return null;
}

Future<Object?> _onDataProviderManager(MethodCall call) async {
  final current = _need;
  switch (call.method) {
    case 'registerDataProvider':
      final args = call.arguments as Map;
      current._suggestedName = args['suggestedName'] as String?;
      current._registered = null;
      current._lazyFormat = null;
      for (final representation
          in (args['representations'] as Iterable).cast<Map>()) {
        if (representation['type'] == 'simple') {
          current._registered = representation['data'] as String?;
        } else if (representation['type'] == 'lazy') {
          current._lazyFormat = representation['format'] as String?;
        }
      }
      return _nextHandle++;
    case 'unregisterDataProvider':
      // The write threw and the handles were disposed, taking the provider
      // back. Nothing to keep.
      return null;
  }
  return null;
}

Future<Object?> _onClipboardWriter(MethodCall call) async {
  final current = _need;
  switch (call.method) {
    case 'writeToClipboard':
      if (current.writeFailure case final failure?) throw failure;
      current.copied = current._registered;
      current.copiedName = current._suggestedName;
      current.copiedLazyFormat = current._lazyFormat;
      return null;
    case 'releaseDataProvider':
      return null;
  }
  return null;
}

/// The system clipboard, as one test sets it.
///
/// [text] is what a read finds; null is an empty clipboard, and an iOS
/// refusal arrives the same way. [readFailure] and [writeFailure] are thrown
/// where the platform would throw them - a read the platform could not
/// finish, a write the Binder cap refused. [gate] holds a read open until it
/// completes, for a test that edits while the clipboard is being read.
class FakeSystemClipboard {
  FakeSystemClipboard({
    this.text,
    this.readFailure,
    this.writeFailure,
    this.gate,
  }) {
    installFakeSystemClipboard();
    _current = this;
    addTearDown(() => _current = null);
  }

  /// What a read finds. Null is an empty clipboard, and an iOS refusal
  /// arrives the same way.
  final String? text;

  /// Thrown by a read instead of answering.
  final Object? readFailure;

  /// Thrown by a write instead of keeping the text.
  final Object? writeFailure;

  /// Awaited at the head of a read, before any item exists.
  final Completer<void>? gate;

  /// The last data a write landed - the text for a plain-text item, the
  /// encoded file reference for a file one - null if none has. The provider
  /// is registered before the write, so a write that threw never gets here.
  String? copied;

  /// The name the last landed write suggested, null if it suggested none -
  /// a text copy does, a file copy names its file. Set with [copied], so a
  /// write that threw leaves both at their previous values.
  String? copiedName;

  /// The MIME format of a lazy representation in the last landed write, or
  /// null when the value was supplied eagerly.
  String? copiedLazyFormat;

  /// How many times a read asked for a reader.
  int reads = 0;

  String? _registered;
  String? _lazyFormat;
  String? _suggestedName;
}
