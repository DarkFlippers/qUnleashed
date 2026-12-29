// Every file in `tool/` starts with plain `dart run`, which has no Flutter.
//
// `flutter analyze` cannot say so: it resolves `dart:ui` wherever it is
// imported. The hardnested bench stopped compiling when `native.dart`, which it
// imports, began to log (#517), and nobody knew for four weeks (#821).
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ratchet.dart';

/// Packages a tool may use, each of them plain Dart.
///
/// Named rather than worked out: whether a package needs Flutter is in its own
/// pubspec and in those of everything below it.
const _plainPackages = {'ffi'};

void main() {
  test('no tool reaches Flutter through what it imports', () {
    final tools = gitVisibleFiles('tool/*.dart');
    expect(tools, isNotEmpty);

    final problems = <String>[];
    for (final tool in tools) {
      final seen = {tool};
      final queue = [tool];
      while (queue.isNotEmpty) {
        final file = queue.removeLast();
        final unit = parseUnit(File(file).readAsStringSync(), path: file);
        for (final directive
            in unit.directives.whereType<UriBasedDirective>()) {
          final uri = Uri.parse(directive.uri.stringValue!);
          switch (uri.scheme) {
            case 'dart' when uri.path != 'ui':
              break;
            case 'package' when uri.pathSegments.first == 'qunleashed':
              final next = 'lib/${uri.pathSegments.skip(1).join('/')}';
              if (seen.add(next)) queue.add(next);
            case 'package' when _plainPackages.contains(uri.pathSegments.first):
              break;
            case '':
              final next = Uri.file(file, windows: false).resolveUri(uri).path;
              if (seen.add(next)) queue.add(next);
            default:
              problems.add('$tool: $file imports $uri');
          }
        }
      }
    }

    expect(
      problems,
      isEmpty,
      reason:
          'These need Flutter, or may. Have the tool import less, or add the '
          'package to _plainPackages if it is plain Dart.',
    );
  });
}
