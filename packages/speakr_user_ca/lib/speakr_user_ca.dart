import 'package:flutter/services.dart';

/// Android-only bridge to the user-installed CA certificates.
class SpeakrUserCa {
  SpeakrUserCa._();

  static const MethodChannel _channel =
      MethodChannel('com.inrego.speakr_user_ca');

  /// DER encodings of the CA certificates in Android's user credential
  /// store. Empty when none are installed. Only call on Android.
  static Future<List<Uint8List>> userCertificates() async {
    final raw = await _channel.invokeMethod<List<Object?>>('userCertificates');
    return [
      for (final cert in raw ?? const [])
        if (cert is Uint8List) cert,
    ];
  }
}
