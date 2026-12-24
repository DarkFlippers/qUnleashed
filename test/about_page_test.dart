// The privacy policy is reachable from inside the app after the question has
// been answered, which Google Play asks for. #705.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/about/page.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'firmware_fixture.dart';
import 'opened_urls.dart';
import 'pump_fresh.dart';

void main() {
  setUp(resetFirmwareState);

  testWidgets('About opens the privacy policy', (tester) async {
    final opened = recordOpenedUrls();

    // The test font is twice as wide as the app's, and the row of links under
    // the title is not built for that.
    await pumpFresh(tester, home: const AboutPage(), textScale: 0.5);
    await tester.pump();

    final button = find.text(l10nGlobal.commonPrivacyPolicy);
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await tester.pump();

    // Spelled out: the constant against itself would pass with any address.
    expect(opened, ['https://q.unleashedflip.com/legal/privacy-policy.html']);
  });
}
