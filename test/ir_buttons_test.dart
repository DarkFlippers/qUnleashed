import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/ir_buttons.dart';

const _header = 'Filetype: IR signals file\nVersion: 1\n';

String _button(String name) =>
    '# \nname: $name\ntype: parsed\nprotocol: NEC\n'
    'address: 04 00 00 00\ncommand: 08 00 00 00\n';

List<(String, int?)> _parse(String text) => [
  for (final b in parseIrButtons(utf8.encode(text))) (b.name, b.index),
];

/// The names have to be the firmware's own, byte for byte: a press by name is
/// compared with `strcmp`.
void main() {
  test('lists the buttons in the order of the file', () {
    expect(_parse('$_header${_button('Power')}${_button('Vol_up')}'), [
      ('Power', null),
      ('Vol_up', null),
    ]);
  });

  test('reads a file with Windows line breaks', () {
    final text = '$_header${_button('Power')}'.replaceAll('\n', '\r\n');
    expect(_parse(text), [('Power', null)]);
  });

  test('keeps the spaces of a name', () {
    expect(_parse('$_header${_button(' Vol up ')}'), [(' Vol up ', null)]);
  });

  // By name the firmware sends the first of them.
  test('asks for the second button of a name by its place', () {
    expect(
      _parse(
        '$_header${_button('Power')}${_button('Mute')}${_button('Power')}',
      ),
      [('Power', null), ('Mute', null), ('Power', 2)],
    );
  });

  test('asks for a name that is not UTF-8 by its place', () {
    final bytes = [
      ...utf8.encode('$_header${_button('Power')}name: '),
      0xC3,
      0x0A,
    ];
    expect(parseIrButtons(bytes).last.index, 1);
  });

  // The firmware's list ends there, so a later button has no place in it.
  test('stops at an empty name', () {
    expect(_parse('$_header${_button('Power')}name: \n${_button('Mute')}'), [
      ('Power', null),
    ]);
  });

  test('takes no buttons from a universal remote library', () {
    expect(
      _parse('Filetype: IR library file\nVersion: 1\n${_button('Power')}'),
      isEmpty,
    );
  });
}
