// What the app's own update starts the download with, and how the window
// reads it back. The two ends run in different processes - the old version
// and the new one - so what one writes the other must read whole.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/windows_setup/switches.dart';

void main() {
  const request = AppUpdateRequest(
    appPid: 4242,
    log: r'C:\Users\Іван Петренко\AppData\Local\Temp\qunleashed-update\setup.log',
    ready: r'C:\Users\Іван Петренко\AppData\Local\Temp\qunleashed-update\update-window.ready',
  );

  group('AppUpdateRequest', () {
    test('reads back what it writes', () {
      final read = AppUpdateRequest.tryParse(request.toArgs())!;
      expect(read.appPid, 4242);
      expect(read.log, request.log);
      expect(read.ready, request.ready);
    });

    test('is spelled the same in every version', () {
      // The old version writes it and the new one reads it, so a renamed
      // switch is an update the new download cannot read - which both ends'
      // own constants agreeing would never show.
      const args = [
        '--update',
        '--app-pid=7',
        r'--log=C:\t\setup.log',
        r'--ready=C:\t\update-window.ready',
      ];
      final read = AppUpdateRequest.tryParse(args)!;
      expect(read.appPid, 7);
      expect(read.log, r'C:\t\setup.log');
      expect(read.ready, r'C:\t\update-window.ready');
      expect(read.toArgs(), args);
    });

    test('starts no argument with a slash', () {
      // Which would have the download run the setup with no window.
      expect(request.toArgs().where((a) => a.startsWith('/')), isEmpty);
    });

    test('is not one without the switch', () {
      final args = request.toArgs()..remove(AppUpdateRequest.updateSwitch);
      expect(AppUpdateRequest.tryParse(args), isNull);
      expect(AppUpdateRequest.tryParse(const []), isNull);
    });

    test('is not one with a value missing or unreadable', () {
      for (final dropped in [
        AppUpdateRequest.appPidSwitch,
        AppUpdateRequest.logSwitch,
        readySwitch,
      ]) {
        final args = request.toArgs()
          ..removeWhere((a) => a.startsWith('$dropped='));
        expect(AppUpdateRequest.tryParse(args), isNull, reason: dropped);
      }
      for (final pid in ['', 'abc', '0', '-1']) {
        final args = [
          for (final arg in request.toArgs())
            if (arg.startsWith('${AppUpdateRequest.appPidSwitch}='))
              '${AppUpdateRequest.appPidSwitch}=$pid'
            else
              arg,
        ];
        expect(AppUpdateRequest.tryParse(args), isNull, reason: pid);
      }
    });

    test('runs the setup silently, waiting for the app, which it starts '
        'again', () {
      expect(request.setupSwitches, [
        '/VERYSILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        '/CLOSEAPPLICATIONS',
        '/WAITPID=4242',
        '/RELAUNCH=1',
        '/LOG=${request.log}',
      ]);
    });
  });

  group('switchValue', () {
    test('is the first value given, and only a value', () {
      expect(switchValue(['--a=1', '--a=2'], '--a'), '1');
      expect(switchValue(['--a=', '--a'], '--a'), isNull);
      expect(switchValue(['--ab=1'], '--a'), isNull);
      expect(switchValue(['--a=x=y'], '--a'), 'x=y');
    });
  });
}
