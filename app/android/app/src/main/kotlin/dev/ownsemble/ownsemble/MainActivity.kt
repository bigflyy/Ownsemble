package dev.ownsemble.ownsemble

import android.content.Context
import android.content.pm.ApplicationInfo
import android.os.Build
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/// The app's one activity. "ownsemble/vk_login" is the login page
/// (VkLoginWindow.kt); the engine and its other channels are the app's
/// (AppEngine and MediaBridge in MediaBridge.kt, AndroidChannel below).
class MainActivity : FlutterActivity() {
    private var loginWindow: VkLoginWindow? = null

    /// The arguments main() gets (lib/main.dart AppOptions: --muted,
    /// --data-dir, --vk-session, --mpv ...) come from the starting intent's
    /// "dart_entrypoint_args" extra, which any other app can set, since this
    /// activity is exported. Only a debug build (agent checks:
    /// adb shell am start ... --esal dart_entrypoint_args --muted) takes
    /// them. Read as a string list: Flutter's own reading casts the extra and
    /// crashes the app when it is another type (seen with --esa).
    override fun getDartEntrypointArgs(): List<String>? {
        val debuggable = (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        if (!debuggable) return null
        return intent?.getStringArrayListExtra("dart_entrypoint_args")
    }

    /// The engine is the app's, not this activity's (AppEngine in
    /// MediaBridge.kt): it outlives the activity, so a song plays on after
    /// the app is swiped away from Recents, and a new activity shows the
    /// running app again.
    override fun provideFlutterEngine(context: Context): FlutterEngine = AppEngine.get(context)

    /// Back with no place left in the app (lib/ui/library_screen_phone.dart
    /// lets SystemNavigator.pop through) puts the app away, as Android does
    /// for a launcher's first screen, instead of Flutter's default of
    /// finishing the activity: that ended the engine and the music with it
    /// (plan 14 C2, seen on the emulator: the process died in libmpv).
    override fun popSystemNavigator(): Boolean {
        moveTaskToBack(true)
        return true
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        loginWindow?.dispose()
        loginWindow = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        loginWindow = VkLoginWindow(this, flutterEngine.dartExecutor.binaryMessenger)
    }
}

/// The channel "ownsemble/android": what the Dart side cannot do by itself
/// (lib/platform/platform_features.dart, lib/vk/sealed_session_folder.dart).
/// Bound to the engine with the app's context, not an activity's: the
/// engine outlives the activity (AppEngine), and a sync after a swipe-away
/// may still seal a session.
object AndroidChannel {
    fun attach(context: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "ownsemble/android")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // The app's own files folder: the data folder lives in it.
                    "filesDir" -> result.success(context.filesDir.absolutePath)
                    // The app's folder in shared storage, which adb reads
                    // on a release build (plan 17 D6 tab-switch times).
                    "externalFilesDir" -> result.success(
                        context.getExternalFilesDir(null)?.absolutePath,
                    )
                    // The phone's name as its owner sees it ("Redmi Note 14
                    // Pro"), for Your devices; the model when none is set.
                    "deviceName" -> result.success(
                        Settings.Global.getString(context.contentResolver, "device_name")
                            ?.takeIf { it.isNotBlank() }
                            ?: "${Build.MANUFACTURER} ${Build.MODEL}",
                    )
                    "seal", "open" -> {
                        val bytes = call.arguments as? ByteArray
                        if (bytes == null) {
                            result.error("bad_arguments", null, null)
                        } else {
                            try {
                                result.success(
                                    if (call.method == "seal") SessionSeal.seal(bytes)
                                    else SessionSeal.open(bytes),
                                )
                            } catch (error: NotOurs) {
                                // Proven not sealed by this key: the Dart side
                                // forgets the file (sealed_session_folder.dart).
                                result.error(error.code, null, null)
                            } catch (error: Exception) {
                                // The kind of failure only, never the bytes;
                                // the Dart side keeps the file for next start.
                                result.error(error.javaClass.simpleName, null, null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
}

/// Bytes this app's key did not seal: [code] is "not_ours" or "no_key".
class NotOurs(val code: String) : Exception(code)

/// Seals kept VK sessions with AES-GCM under a key made inside the Android
/// Keystore: the key cannot be read out, so a sealed file copied off the
/// phone, or left from an earlier install, cannot be opened.
object SessionSeal {
    private const val KEY_ALIAS = "ownsemble-sessions"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val IV_BYTES = 12
    private const val TAG_BITS = 128

    /// The 12-byte IV, then the sealed bytes with their tag.
    fun seal(plain: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, existingKey() ?: newKey())
        val iv = cipher.iv
        check(iv.size == IV_BYTES)
        return iv + cipher.doFinal(plain)
    }

    /// Never makes a key: with none, nothing sealed can be ours (the app was
    /// reinstalled, which removes its Keystore keys).
    fun open(sealed: ByteArray): ByteArray {
        if (sealed.size <= IV_BYTES) throw NotOurs("not_ours")
        val key = existingKey() ?: throw NotOurs("no_key")
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(
            Cipher.DECRYPT_MODE,
            key,
            GCMParameterSpec(TAG_BITS, sealed, 0, IV_BYTES),
        )
        try {
            return cipher.doFinal(sealed, IV_BYTES, sealed.size - IV_BYTES)
        } catch (error: AEADBadTagException) {
            throw NotOurs("not_ours")
        }
    }

    private fun existingKey(): SecretKey? {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        return store.getKey(KEY_ALIAS, null) as? SecretKey
    }

    @Synchronized
    private fun newKey(): SecretKey {
        existingKey()?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return generator.generateKey()
    }
}
