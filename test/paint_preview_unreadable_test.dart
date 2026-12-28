// A drawing in the Pixel Draw library whose frames cannot be read.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/paint/project.dart';
import 'package:qunleashed/pages/tools/paint/project_preview.dart';
import 'package:qunleashed/theme/theme.dart';

import 'kept_lines.dart';

class _Unreadable extends Fake implements PaintProject {
  @override
  Future<PaintPreviewFrames> loadPreview({required bool full}) async =>
      throw const FileSystemException('denied');
}

void main() {
  // The spinner used to stay for as long as the page was open. #224
  testWidgets('shows that there is no picture, and logs why', (tester) async {
    recordKeptLines();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, Colors.orange),
        home: Builder(
          builder: (context) => ProjectPreview(
            project: _Unreadable(),
            full: false,
            colors: context.appColors,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
    expect(keptLines.single, contains('denied'));
  });
}
