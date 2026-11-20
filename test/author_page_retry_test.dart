import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/catalog/author_page.dart';
import 'package:qunleashed/pages/apps/catalog/controller.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/models/author.dart';

import 'firmware_fixture.dart';

/// Retrying an author page that failed to load.
///
/// Each load makes its own controller, and a controller listens to the
/// catalog's process-wide notifiers until it is disposed. A retry used to
/// assign the new one over the old without disposing it, so every retry left
/// one more listener behind for the life of the process.
void main() {
  const author = AppAuthor(id: 'someone', name: 'Someone');
  const summary = AuthorSummary(author: author, counts: {'application': 1});

  testWidgets('a retry disposes the controller it replaces, and only that', (
    tester,
  ) async {
    final made = <_FailingController>[];
    final (device, _) = mountedDevice();

    await tester.pumpWidget(
      wrapWithDevice(
        AuthorPage(
          author: author,
          fetchAuthor: (_) async => summary,
          newController: (id, family) {
            final ctrl = _FailingController(id, family);
            made.add(ctrl);
            return ctrl;
          },
        ),
        device,
      ),
    );
    await tester.pumpAndSettle();

    expect(made, hasLength(1));
    expect(find.text('Retry'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(made, hasLength(2));
    expect(made.first.disposed, isTrue);
    expect(made.last.disposed, isFalse);

    await closeDevice(tester, device);

    // Leaving the page still disposes the one it held.
    expect(made.last.disposed, isTrue);
  });
}

/// A controller whose load fails, so the page shows its retry button.
class _FailingController extends AppsCatalogController {
  _FailingController(String authorId, CatalogFamily family)
    : super(authorId: authorId, family: family);

  bool disposed = false;

  @override
  Future<void> initialize() async => throw StateError('offline');

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}
