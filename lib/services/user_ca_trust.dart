import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:speakr_user_ca/speakr_user_ca.dart';

bool _installed = false;

/// Makes dart:io trust the CA certificates the user installed in Android's
/// user credential store (GitHub issue #15).
///
/// dart:io's TLS stack on Android only trusts the system root store, so a
/// Speakr server behind a private CA fails the handshake even when the CA is
/// installed on the phone and browsers accept it. This adds the user CAs to
/// [SecurityContext.defaultContext], which every `HttpClient()` without an
/// explicit context uses: Dio's default adapter and just_audio's local
/// header-injecting proxy alike.
///
/// [SecurityContext.defaultContext] is per isolate, so call this in every
/// isolate that makes requests (the UI isolate and the WorkManager
/// background isolate). Safe to call repeatedly; no-op off Android
/// (iOS, macOS and Windows already use the OS trust store). Never throws:
/// a failure leaves the system roots in place, which is the old behaviour.
Future<void> trustUserInstalledCas() async {
  if (_installed || kIsWeb || !Platform.isAndroid) return;
  _installed = true;
  try {
    final certs = await SpeakrUserCa.userCertificates();
    final added = addTrustedCertificates(SecurityContext.defaultContext, certs);
    debugPrint('[tls] trusting $added of ${certs.length} user-installed CA(s)');
  } catch (e) {
    debugPrint('[tls] could not load user-installed CAs: $e');
  }
}

/// Adds each DER-encoded certificate in [derCerts] to [context] as a trusted
/// root and returns how many were accepted. A certificate BoringSSL rejects
/// (malformed, or already present) is skipped so one bad entry in the user
/// store cannot block the rest.
@visibleForTesting
int addTrustedCertificates(SecurityContext context, Iterable<Uint8List> derCerts) {
  var added = 0;
  for (final der in derCerts) {
    try {
      context.setTrustedCertificatesBytes(utf8.encode(derToPem(der)));
      added++;
    } on TlsException catch (e) {
      debugPrint('[tls] skipped a user-installed CA: ${e.message}');
    }
  }
  return added;
}

/// PEM-armours a DER certificate. [SecurityContext] accepts PEM or PKCS12,
/// not raw DER, which is what Android's KeyStore hands back.
@visibleForTesting
String derToPem(Uint8List der) {
  final b64 = base64.encode(der);
  final buf = StringBuffer('-----BEGIN CERTIFICATE-----\n');
  for (var i = 0; i < b64.length; i += 64) {
    buf.writeln(b64.substring(i, i + 64 > b64.length ? b64.length : i + 64));
  }
  buf.write('-----END CERTIFICATE-----\n');
  return buf.toString();
}
