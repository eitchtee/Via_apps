package com.kamofa.via_native

import android.content.Context
import android.util.Base64
import org.json.JSONArray
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * Marks the commands Via hands to Tasker. Tasker passes them back to an exported receiver, so
 * without this any app could make up a command.
 */
object CommandSignature {
    private const val PREFS = "via_native"
    private const val KEY = "secret"

    fun sign(context: Context, command: String?, from: String?, raw: String?, params: List<String>): String =
        hmac(context, JSONArray(listOf(command, from, raw) + params).toString())

    fun matches(
        context: Context,
        signature: String?,
        command: String?,
        from: String?,
        raw: String?,
        params: List<String>,
    ): Boolean =
        signature != null &&
            MessageDigest.isEqual(signature.toByteArray(), sign(context, command, from, raw, params).toByteArray())

    /** Keyed with a secret only this install knows. */
    fun hmac(context: Context, value: String): String {
        val mac = Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(secret(context), "HmacSHA256")) }
        return Base64.encodeToString(mac.doFinal(value.toByteArray()), Base64.NO_WRAP or Base64.URL_SAFE)
    }

    @Synchronized
    private fun secret(context: Context): ByteArray {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs.getString(KEY, null)?.let { return Base64.decode(it, Base64.NO_WRAP) }
        val secret = ByteArray(32).also { SecureRandom().nextBytes(it) }
        prefs.edit().putString(KEY, Base64.encodeToString(secret, Base64.NO_WRAP)).commit()
        return secret
    }
}
