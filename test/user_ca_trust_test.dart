import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speakr_app/api/connection_errors.dart';
import 'package:speakr_app/services/user_ca_trust.dart';

// Throwaway test PKI (EC P-256, valid until 2126), generated with openssl for
// this test only: a private root CA, and a localhost server cert it signed.
// Nothing outside this file trusts it.
const _caPem = '''
-----BEGIN CERTIFICATE-----
MIIBqzCCAVGgAwIBAgIUHOtc0bpZHijz8l1E7KsDCzafDewwCgYIKoZIzj0EAwIw
IjEgMB4GA1UEAwwXTWludXRlcyBUZXN0IFByaXZhdGUgQ0EwIBcNMjYxMTI4MjIw
MTM4WhgPMjEyNjExMDQyMjAxMzhaMCIxIDAeBgNVBAMMF01pbnV0ZXMgVGVzdCBQ
cml2YXRlIENBMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE3wbXVZUsXQLNigx/
iWnuPsqmmciVySpV1E0cohSqL+2wvC0D4lTd3zBOyIiJYj1FI1CmVa5+kMldKv+y
lELgNKNjMGEwHQYDVR0OBBYEFH2eJuikub2dshzf2OsqCS1cMQEWMB8GA1UdIwQY
MBaAFH2eJuikub2dshzf2OsqCS1cMQEWMA8GA1UdEwEB/wQFMAMBAf8wDgYDVR0P
AQH/BAQDAgEGMAoGCCqGSM49BAMCA0gAMEUCIBcCNcWlGhe5hQWwe9FWbzanw/5w
CKt79iVr2m/s8/p/AiEAg+EbXaRAT5BCOMp+Bl2Mr/ZpuTFqCrRB7Wf4dsNjysk=
-----END CERTIFICATE-----
''';

const _serverCertPem = '''
-----BEGIN CERTIFICATE-----
MIIBuTCCAV6gAwIBAgIUJA5gXhEgR75K4QcKPXaeDfsV8VkwCgYIKoZIzj0EAwIw
IjEgMB4GA1UEAwwXTWludXRlcyBUZXN0IFByaXZhdGUgQ0EwIBcNMjYxMTI4MjIw
MTM4WhgPMjEyNjExMDQyMjAxMzhaMBQxEjAQBgNVBAMMCWxvY2FsaG9zdDBZMBMG
ByqGSM49AgEGCCqGSM49AwEHA0IABNsBsuYsqNPqSyfyOJJjPmzdSa66K1GjcE0v
gtAip7YFY/4d2wJTXYykIzShHwi2GgCGlP90zKm7r4J5uVq+zsWjfjB8MBoGA1Ud
EQQTMBGCCWxvY2FsaG9zdIcEfwAAATAJBgNVHRMEAjAAMBMGA1UdJQQMMAoGCCsG
AQUFBwMBMB0GA1UdDgQWBBRKtBc0XPCOpFEIGw/uB4dcLLKtyzAfBgNVHSMEGDAW
gBR9nibopLm9nbIc39jrKgktXDEBFjAKBggqhkjOPQQDAgNJADBGAiEAsCBnCYaZ
08/GmECuf+na7NLySfuSzMcqCMhmTTwCZPoCIQDu2LPyQ2XQbBC58ni9f7FnH/LA
hkC6ezSH6IvpuOLudw==
-----END CERTIFICATE-----
''';

const _serverKeyPem = '''
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQghLKMFbO26I2vnMdO
zbtvx7jwQDzP7UXLaQAX9WXa8NqhRANCAATbAbLmLKjT6ksn8jiSYz5s3UmuuitR
o3BNL4LQIqe2BWP+HdsCU12MpCM0oR8IthoAhpT/dMypu6+Ceblavs7F
-----END PRIVATE KEY-----
''';

/// The DER bytes Android's AndroidCAStore would hand back for the CA.
Uint8List _pemToDer(String pem) => base64.decode(
      pem
          .split('\n')
          .where((l) => l.isNotEmpty && !l.startsWith('-----'))
          .join(),
    );

void main() {
  final caDer = _pemToDer(_caPem);

  group('derToPem', () {
    test('round-trips the DER bytes in 64-column PEM armour', () {
      final pem = derToPem(caDer);
      expect(pem.trim(), _caPem.trim());
      expect(_pemToDer(pem), caDer);
    });

    test('handles a body that is an exact multiple of 64 columns', () {
      final der = Uint8List.fromList(List.filled(48, 7)); // 64 base64 chars
      final lines = derToPem(der).trim().split('\n');
      expect(lines, hasLength(3));
      expect(lines[1], hasLength(64));
    });
  });

  group('addTrustedCertificates', () {
    test('adds a valid CA and skips malformed entries without throwing', () {
      final ctx = SecurityContext(withTrustedRoots: false);
      final added = addTrustedCertificates(ctx, [
        Uint8List.fromList(utf8.encode('not a certificate')),
        caDer,
      ]);
      expect(added, 1);
    });

    test('empty user store adds nothing', () {
      expect(
        addTrustedCertificates(SecurityContext(withTrustedRoots: false), []),
        0,
      );
    });
  });

  group('TLS against a private-CA server', () {
    late HttpServer server;
    late Uri url;

    setUp(() async {
      final serverCtx = SecurityContext()
        ..useCertificateChainBytes(utf8.encode(_serverCertPem))
        ..usePrivateKeyBytes(utf8.encode(_serverKeyPem));
      server = await HttpServer.bindSecure('localhost', 0, serverCtx);
      server.listen((req) {
        req.response
          ..write('ok')
          ..close();
      });
      url = Uri.parse('https://localhost:${server.port}/');
    });

    tearDown(() => server.close(force: true));

    Future<String> get(SecurityContext ctx) async {
      final client = HttpClient(context: ctx);
      try {
        final res = await (await client.getUrl(url)).close();
        return await res.transform(utf8.decoder).join();
      } finally {
        client.close(force: true);
      }
    }

    test('fails the handshake when the CA is not trusted (the bug)', () async {
      await expectLater(
        get(SecurityContext(withTrustedRoots: false)),
        throwsA(isA<HandshakeException>()),
      );
    });

    test('connects once the user-installed CA has been added (the fix)',
        () async {
      final ctx = SecurityContext(withTrustedRoots: false);
      addTrustedCertificates(ctx, [caDer]);
      expect(await get(ctx), 'ok');
    });

    test('onboarding names the certificate, not the network, on failure',
        () async {
      final dio = Dio()
        ..httpClientAdapter = _untrustingAdapter();
      try {
        await dio.getUri<dynamic>(url);
        fail('expected a TLS failure');
      } on DioException catch (e) {
        final msg = describeConnectionFailure(e, 'https://localhost');
        expect(msg, contains('TLS certificate'));
        expect(msg, isNot(contains('Could not reach')));
      } finally {
        dio.close(force: true);
      }
    });
  });

  group('describeConnectionFailure', () {
    DioException err({int? status, Object? error}) => DioException(
          requestOptions: RequestOptions(),
          error: error,
          response: status == null
              ? null
              : Response<void>(
                  requestOptions: RequestOptions(),
                  statusCode: status,
                ),
        );

    test('auth failure', () {
      expect(describeConnectionFailure(err(status: 401), 'u'),
          'Token rejected by the server (HTTP 401).');
    });

    test('other HTTP status', () {
      expect(describeConnectionFailure(err(status: 500), 'u'),
          'Server replied with HTTP 500.');
    });

    test('plain network failure', () {
      expect(
        describeConnectionFailure(
            err(error: const SocketException('refused')), 'https://x'),
        'Could not reach https://x. Check the URL and network.',
      );
    });
  });
}

/// Dio adapter whose HttpClient trusts nothing, standing in for Android's
/// system-roots-only dart:io before the fix.
IOHttpClientAdapter _untrustingAdapter() => IOHttpClientAdapter(
      createHttpClient: () =>
          HttpClient(context: SecurityContext(withTrustedRoots: false)),
    );
