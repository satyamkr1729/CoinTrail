package com.example.cointrail

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    private var storageChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val storage = LocalStorage(applicationContext)
        storageChannel = MethodChannel(
            messenger,
            "cointrail/storage",
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).also { it.setMethodCallHandler(storage::handle) }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        storageChannel?.setMethodCallHandler(null)
        storageChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}

private class LocalStorage(context: Context) : SQLiteOpenHelper(context, "cointrail.db", null, 1) {
    private val inboxCacheDirectory = File(context.noBackupFilesDir, "inbox-cache")
    private val credentials = context.getSharedPreferences("cointrail_credentials", Context.MODE_PRIVATE)
    private val keystore = KeyStore.getInstance("AndroidKeyStore")

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("CREATE TABLE app_values (key TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL)")
        db.execSQL("CREATE TABLE transactions (hash TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) = Unit

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        fun required(name: String): String = requireNotNull(call.argument<String>(name))

        try {
            val response = when (call.method) {
                "listValues" -> listValues(required("prefix"))
                "writeValue" -> writeValue(required("key"), required("value"))
                "deleteValue" -> deleteValue(required("key"))
                "inboxCacheDirectory" -> inboxCacheDirectory.path
                "listTransactions" -> listTransactions()
                "insertTransaction" -> insertTransaction(required("hash"), required("value"))
                "deleteTransaction" -> {
                    writableDatabase.delete("transactions", "hash = ?", arrayOf(required("hash")))
                    null
                }
                "readSecret" -> readSecret(required("id"))
                "writeSecret" -> writeSecret(required("id"), required("password"))
                "deleteSecret" -> deleteSecret(required("id"))
                else -> return result.notImplemented()
            }
            result.success(response)
        } catch (error: IllegalArgumentException) {
            Log.e("CointrailStorage", "operation=${call.method} code=invalid_arguments type=${error.javaClass.simpleName}")
            result.error("invalid_arguments", "Invalid local storage arguments.", null)
        } catch (error: Exception) {
            Log.e("CointrailStorage", "operation=${call.method} code=storage_error type=${error.javaClass.simpleName}")
            result.error("storage_error", "Local storage could not complete this operation.", null)
        }
    }

    private fun listValues(prefix: String): List<String> {
        val database = readableDatabase
        // A saved email can exceed a CursorWindow's capacity for a single row.
        return database.compileStatement("SELECT value FROM app_values WHERE key = ?").use { value ->
            database.rawQuery(
                "SELECT key FROM app_values WHERE instr(key, ?) = 1 OR ? = '' ORDER BY key",
                arrayOf(prefix, prefix),
            ).use { keys ->
                buildList {
                    while (keys.moveToNext()) {
                        value.bindString(1, keys.getString(0))
                        add(value.simpleQueryForString())
                    }
                }
            }
        }
    }

    private fun writeValue(key: String, value: String): Nothing? {
        val values = ContentValues().apply {
            put("key", key)
            put("value", value)
        }
        check(writableDatabase.insertWithOnConflict("app_values", null, values, SQLiteDatabase.CONFLICT_REPLACE) != -1L)
        return null
    }

    private fun deleteValue(key: String): Nothing? {
        writableDatabase.delete("app_values", "key = ?", arrayOf(key))
        return null
    }

    private fun listTransactions(): List<String> = readableDatabase.rawQuery(
        "SELECT value FROM transactions ORDER BY rowid DESC",
        null,
    ).use { cursor ->
        buildList { while (cursor.moveToNext()) add(cursor.getString(0)) }
    }

    private fun insertTransaction(hash: String, value: String): Boolean {
        val values = ContentValues().apply {
            put("hash", hash)
            put("value", value)
        }
        return writableDatabase.insertWithOnConflict("transactions", null, values, SQLiteDatabase.CONFLICT_IGNORE) != -1L
    }

    private fun writeSecret(id: String, password: String): Nothing? {
        val key = secretKey(create = true) ?: error("Credential key unavailable")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        cipher.updateAAD(id.toByteArray(Charsets.UTF_8))
        val encrypted = cipher.doFinal(password.toByteArray(Charsets.UTF_8))
        val value = Base64.encodeToString(cipher.iv, Base64.NO_WRAP) + ":" +
            Base64.encodeToString(encrypted, Base64.NO_WRAP)
        check(credentials.edit().putString(id, value).commit())
        return null
    }

    private fun readSecret(id: String): String? {
        val value = credentials.getString(id, null) ?: return null
        val key = secretKey(create = false) ?: error("Credential key unavailable")
        val parts = value.split(":", limit = 2)
        check(parts.size == 2)
        val iv = Base64.decode(parts[0], Base64.NO_WRAP)
        val encrypted = Base64.decode(parts[1], Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
        cipher.updateAAD(id.toByteArray(Charsets.UTF_8))
        return String(cipher.doFinal(encrypted), Charsets.UTF_8)
    }

    private fun deleteSecret(id: String): Nothing? {
        check(credentials.edit().remove(id).commit())
        return null
    }

    private fun secretKey(create: Boolean): SecretKey? {
        val alias = "cointrail_mailbox_credentials"
        keystore.load(null)
        val key = keystore.getKey(alias, null) as? SecretKey
        if (key != null || !create) return key

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build(),
        )
        return generator.generateKey()
    }
}
