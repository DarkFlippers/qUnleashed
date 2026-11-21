import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A loopback HTTPS server, for a test of code that takes `https` origins
/// only - the catalog's `CatalogServer.normalize` among them.
///
/// The certificate is for `127.0.0.1` and nothing else, made for these tests
/// and trusted by them alone: [bindLoopbackTls] installs, for the rest of the
/// test, an [HttpOverrides] whose clients accept it on that host,
/// and puts back what was there before. The app's `AppHttp.client` is one
/// client per isolate, so the first test in a file to reach it fixes what it
/// trusts: bind before that.
///
/// Generated with `openssl req -x509 -newkey ec -pkeyopt
/// ec_paramgen_curve:prime256v1 -nodes -days 36500 -subj /CN=127.0.0.1
/// -addext subjectAltName=IP:127.0.0.1`. The key is not a secret: it signs
/// nothing but a loopback socket in a test.
Future<HttpServer> bindLoopbackTls() async {
  final previous = HttpOverrides.current;
  HttpOverrides.global = _TrustLoopback();
  addTearDown(() => HttpOverrides.global = previous);
  return HttpServer.bindSecure(
    InternetAddress.loopbackIPv4,
    0,
    SecurityContext()
      ..useCertificateChainBytes(utf8.encode(_certificate))
      ..usePrivateKeyBytes(utf8.encode(_key)),
  );
}

/// The origin [server] answers on.
String loopbackOrigin(HttpServer server) => 'https://127.0.0.1:${server.port}';

class _TrustLoopback extends HttpOverrides {
  /// Accepts this certificate, on the loopback host, and no other: pinned
  /// byte for byte rather than added as a root, because Apple's trust policy
  /// refuses a self-signed server certificate valid this long and a short one
  /// would expire under the suite.
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..badCertificateCallback = (cert, host, port) =>
            host == '127.0.0.1' && _sameBytes(cert.der, _certificateDer);
}

final List<int> _certificateDer = base64.decode(
  _certificate
      .split('\n')
      .where((line) => line.isNotEmpty && !line.startsWith('-----'))
      .join(),
);

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

const _certificate = '''
-----BEGIN CERTIFICATE-----
MIIBbzCCARWgAwIBAgIUSAgSX83FF2Kx37fvPTnSP80NUmEwCgYIKoZIzj0EAwIw
FDESMBAGA1UEAwwJMTI3LjAuMC4xMCAXDTI2MTEyMTAxMDk1MFoYDzIxMjYxMDI4
MDEwOTUwWjAUMRIwEAYDVQQDDAkxMjcuMC4wLjEwWTATBgcqhkjOPQIBBggqhkjO
PQMBBwNCAAR5SKvvlz4TB11gE1WQ3eFpkbD2d6g6XUOo0OpM24OSjE5n2taNDkIv
sZgvSVY0b5MNU4RBEyojUr8nX5q6yclUo0MwQTAdBgNVHQ4EFgQUGTdEHF/6S4NP
SuAb89LjBAH9oK0wDwYDVR0TAQH/BAUwAwEB/zAPBgNVHREECDAGhwR/AAABMAoG
CCqGSM49BAMCA0gAMEUCIQCaJWBw6YjqtK99Sz4tXE6qBAM4MTbiNiSBbOl4mefD
bAIgXc/Z4+SU/0/qUA3pBihZoh/+IWc57/yc4vw7H2tGobI=
-----END CERTIFICATE-----
''';

const _key = '''
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgCvCDdA8Zu19cGDFq
j+uQ24JAv7vv1CTyVR+MsCl5XKOhRANCAAR5SKvvlz4TB11gE1WQ3eFpkbD2d6g6
XUOo0OpM24OSjE5n2taNDkIvsZgvSVY0b5MNU4RBEyojUr8nX5q6yclU
-----END PRIVATE KEY-----
''';
