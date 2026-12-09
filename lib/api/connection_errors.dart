import 'dart:io';

import 'package:dio/dio.dart';

/// User-facing message for a failed connection probe to [baseUrl].
///
/// A TLS handshake failure (typically a server certificate signed by a CA
/// this device does not trust) is called out separately: lumping it in with
/// "could not reach" sent users chasing DNS and firewalls (issue #15).
String describeConnectionFailure(DioException e, String baseUrl) {
  final code = e.response?.statusCode;
  if (code == 401 || code == 403) {
    return 'Token rejected by the server (HTTP $code).';
  }
  if (code != null) return 'Server replied with HTTP $code.';
  if (e.error is TlsException || e.type == DioExceptionType.badCertificate) {
    return "Could not verify $baseUrl's TLS certificate. If the server uses "
        'a private CA, install that CA certificate on this device.';
  }
  return 'Could not reach $baseUrl. Check the URL and network.';
}
