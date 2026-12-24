// Which columns the file table has room for. The size goes once the name would
// get less than kFileNameMinWidth; past that the name only narrows.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/browser/columns.dart';
import 'package:qunleashed/pages/archive/browser/controller.dart';

void main() {
  final entries = [RemoteEntry(path: '/ext/notes.txt', size: 64, isDir: false)];

  List<SizedFileCol> at(double width) =>
      layoutFileColumns(fileColumns(), width, entries);
  List<String?> shown(double width) => [
    for (final c in at(width)) c.col.sortKey,
  ];

  test('the size goes once the name would be too narrow', () {
    final others = at(1000).fold(0.0, (sum, c) => sum + (c.width ?? 0));
    // 16 is the padding at the two ends of a row.
    final enough = others + 16 + kFileNameMinWidth;

    expect(shown(enough), ['name', 'type', 'size']);
    expect(shown(enough - 1), ['name', 'type']);
  });

  test('and nothing else does, however narrow it is', () {
    expect(shown(10), ['name', 'type']);
  });
}
