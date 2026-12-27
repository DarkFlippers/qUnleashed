// The source bundle of a catalog app comes from the network, and is unpacked
// here before it is built on this computer. #29
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:dartufbt/dartufbt.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/assembler/build_service.dart';

void main() {
  late Directory base;
  late Directory root;

  setUp(() {
    base = Directory.systemTemp.createTempSync('assembler_unpack');
    // Two levels down, so an entry that got out still lands in [base].
    root = Directory('${base.path}/bundles/app')..createSync(recursive: true);
  });
  tearDown(() => base.deleteSync(recursive: true));

  /// Every file below [base] after a bundle with [files] was unpacked, by path
  /// from there, with what it holds.
  Future<Map<String, String>> unpack(Map<String, String> files) async {
    final archive = Archive();
    files.forEach((name, content) {
      archive.addFile(ArchiveFile.string(name, content));
    });
    await AssemblerBuildService.unpackBundle(
      ZipEncoder().encodeBytes(archive),
      root,
      UfbtLogger(),
    );
    String below(File file) => file.path
        .substring(base.path.length + 1)
        .replaceAll(Platform.pathSeparator, '/');
    return {
      for (final file in base.listSync(recursive: true).whereType<File>())
        below(file): file.readAsStringSync(),
    };
  }

  test('puts every file under the root', () async {
    expect(
      await unpack({
        'code/application.fam': 'App()',
        'code/src/main.c': 'int main;',
      }),
      {
        'bundles/app/code/application.fam': 'App()',
        'bundles/app/code/src/main.c': 'int main;',
      },
    );
  });

  test('skips an entry that would leave the root, and goes on', () async {
    expect(
      await unpack({
        '../evil': 'out',
        'code/../../evil': 'out',
        'code/main.c': 'int main;',
      }),
      {'bundles/app/code/main.c': 'int main;'},
    );
  });

  // Windows cannot write below a folder named `.. `. If this entry were not
  // skipped, the unpack would stop and the build would go to the server.
  test('skips a parent segment with a space behind it, and goes on', () async {
    expect(await unpack({'.. /evil': 'out', 'code/main.c': 'int main;'}), {
      'bundles/app/code/main.c': 'int main;',
    });
  });

  test('drops a "." folder from a path, and keeps the file', () async {
    expect(await unpack({'code/./main.c': 'int main;'}), {
      'bundles/app/code/main.c': 'int main;',
    });
  });
}
