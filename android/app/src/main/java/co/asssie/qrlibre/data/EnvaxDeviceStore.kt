package co.asssie.qrlibre.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** ENVAX credentials are isolated from the legacy email pairing token. */
internal class EnvaxDeviceStore(context: Context) {
    private val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun load(): EnvaxDeviceCredentials? {
        val encrypted = prefs.getString(KEY_TOKEN, null) ?: return null
        val workspace = prefs.getString(KEY_WORKSPACE, null) ?: return null
        val device = prefs.getString(KEY_DEVICE, null) ?: return null
        val token = decrypt(encrypted) ?: return null
        return EnvaxDeviceCredentials(workspace, device, token)
    }

    fun save(credentials: EnvaxDeviceCredentials): Boolean {
        val encrypted = encrypt(credentials.token) ?: return false
        prefs.edit()
            .putString(KEY_WORKSPACE, credentials.workspaceId)
            .putString(KEY_DEVICE, credentials.deviceId)
            .putString(KEY_TOKEN, encrypted)
            .apply()
        return true
    }

    fun clear() {
        prefs.edit().clear().apply()
        runCatching {
            KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
                .takeIf { it.containsAlias(KEY_ALIAS) }
                ?.deleteEntry(KEY_ALIAS)
        }
    }

    private fun encrypt(value: String): String? = runCatching {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key())
        Base64.encodeToString(cipher.iv + cipher.doFinal(value.toByteArray()), Base64.NO_WRAP)
    }.getOrNull()

    private fun decrypt(value: String): String? = runCatching {
        val bytes = Base64.decode(value, Base64.NO_WRAP)
        require(bytes.size > IV_BYTES)
        Cipher.getInstance(TRANSFORMATION).apply {
            init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes.copyOfRange(0, IV_BYTES)))
        }.doFinal(bytes.copyOfRange(IV_BYTES, bytes.size)).toString(Charsets.UTF_8)
    }.getOrNull()

    private fun key(): SecretKey {
        val store = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (store.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE).apply {
            init(
                KeyGenParameterSpec.Builder(
                    KEY_ALIAS,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build(),
            )
        }.generateKey()
    }

    private companion object {
        const val PREFS = "envax_sync"
        const val ANDROID_KEYSTORE = "AndroidKeyStore"
        const val KEY_ALIAS = "envax-pay-device-token"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val IV_BYTES = 12
        const val KEY_WORKSPACE = "workspace_id"
        const val KEY_DEVICE = "device_id"
        const val KEY_TOKEN = "token"
    }
}
