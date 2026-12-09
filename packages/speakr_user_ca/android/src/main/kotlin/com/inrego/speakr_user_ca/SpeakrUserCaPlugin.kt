package com.inrego.speakr_user_ca

import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore

/**
 * Returns the CA certificates the user installed under
 * Settings -> Security -> Install a certificate -> CA certificate.
 *
 * dart:io's BoringSSL stack on Android only loads the system root store
 * (/system/etc/security/cacerts); the user store lives in a directory apps
 * cannot read. The platform's "AndroidCAStore" KeyStore exposes both, with
 * user-added entries under aliases prefixed "user:". We hand only those to
 * Dart, which adds them on top of the system roots it already trusts.
 */
class SpeakrUserCaPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "com.inrego.speakr_user_ca"
        private const val USER_ALIAS_PREFIX = "user:"
        private const val TAG = "SpeakrUserCa"
    }

    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "userCertificates" -> try {
                result.success(userCertificates())
            } catch (e: Exception) {
                result.error("keystore_error", e.message, null)
            }
            else -> result.notImplemented()
        }
    }

    /**
     * DER encodings of every user-installed CA certificate. An entry that
     * cannot be read or encoded is skipped, so one bad certificate in the
     * user store does not hide the others.
     */
    private fun userCertificates(): List<ByteArray> {
        val store = KeyStore.getInstance("AndroidCAStore").apply { load(null) }
        return store.aliases().toList()
            .filter { it.startsWith(USER_ALIAS_PREFIX) }
            .mapNotNull { alias ->
                try {
                    store.getCertificate(alias)?.encoded
                } catch (e: Exception) {
                    Log.w(TAG, "Skipping unreadable user CA $alias", e)
                    null
                }
            }
    }
}
