package com.example.cointrail

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteException
import android.database.sqlite.SQLiteOpenHelper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal class LocalStorage private constructor(context: Context) :
    SQLiteOpenHelper(context, "cointrail.db", null, DATABASE_VERSION) {
    companion object {
        private const val TAG = "CointrailStorage"
        private const val DATABASE_VERSION = 4
        private var instance: LocalStorage? = null

        @Synchronized
        fun get(context: Context): LocalStorage =
            instance ?: LocalStorage(context.applicationContext).also { instance = it }
    }

    private val inboxCacheDirectory = File(context.noBackupFilesDir, "inbox-cache")
    private val credentials = context.getSharedPreferences("cointrail_credentials", Context.MODE_PRIVATE)
    private val keystore = KeyStore.getInstance("AndroidKeyStore")

    override fun onCreate(db: SQLiteDatabase) {
        Log.d(TAG, "operation=database_create version=$DATABASE_VERSION")
        db.execSQL("CREATE TABLE app_values (key TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL)")
        db.execSQL(
            """
            CREATE TABLE transactions (
                hash TEXT NOT NULL PRIMARY KEY,
                amount_minor INTEGER NOT NULL,
                occurred_at_utc_us INTEGER NOT NULL,
                direction TEXT NOT NULL CHECK (direction IN ('debit', 'credit')),
                merchant TEXT NOT NULL,
                payment_instrument TEXT,
                description TEXT NOT NULL DEFAULT '',
                email_body TEXT,
                capture_metadata TEXT NOT NULL,
                category TEXT NOT NULL DEFAULT 'others',
                payment_mode TEXT NOT NULL DEFAULT 'others'
            )
            """.trimIndent(),
        )
        db.execSQL(
            "CREATE INDEX transactions_spending_idx ON transactions (direction, occurred_at_utc_us, amount_minor)",
        )
        Log.i(TAG, "operation=database_create version=$DATABASE_VERSION status=schema_created")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        Log.e(TAG, "operation=database_open code=unsupported_schema found=$oldVersion expected=$newVersion")
        throw SQLiteException("Unsupported database upgrade from version $oldVersion to $newVersion.")
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        fun required(name: String): String = requireNotNull(call.argument<String>(name))

        try {
            val response = when (call.method) {
                "listValues" -> listValues(required("prefix"))
                "writeValue" -> writeValue(required("key"), required("value"))
                "deleteValue" -> deleteValue(required("key"))
                "inboxCacheDirectory" -> inboxCacheDirectory.path
                "listTransactions" -> listTransactions()
                "existingTransactionHashes" -> existingTransactionHashes(
                    requireNotNull(call.argument<List<String>>("hashes")),
                )
                "insertTransaction" -> insertTransaction(call, required("hash"), required("captureMetadata"))
                "updateTransaction" -> {
                    updateTransaction(required("hash"), transactionValues(call))
                    null
                }
                "updateTransactionCategories" -> {
                    updateTransactionCategories(
                        requireNotNull(call.argument<List<String>>("hashes")),
                        required("category"),
                    )
                    null
                }
                "readTransactionEmailBody" -> readTransactionEmailBody(required("hash"))
                "deleteTransactions" -> {
                    deleteTransactions(requireNotNull(call.argument<List<String>>("hashes")))
                    null
                }
                "readSecret" -> readSecret(required("id"))
                "writeSecret" -> writeSecret(required("id"), required("password"))
                "deleteSecret" -> deleteSecret(required("id"))
                else -> return result.notImplemented()
            }
            result.success(response)
        } catch (error: IllegalArgumentException) {
            Log.e(TAG, "operation=${call.method} code=invalid_arguments type=${error.javaClass.simpleName}")
            result.error("invalid_arguments", "Invalid local storage arguments.", null)
        } catch (error: Exception) {
            Log.e(TAG, "operation=${call.method} code=storage_error type=${error.javaClass.simpleName}")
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

    private fun existingTransactionHashes(hashes: List<String>): List<String> = buildList {
        for (group in hashes.chunked(100)) {
            val placeholders = group.joinToString(",") { "?" }
            readableDatabase.rawQuery(
                "SELECT hash FROM transactions WHERE hash IN ($placeholders)",
                group.toTypedArray(),
            ).use { cursor ->
                while (cursor.moveToNext()) add(cursor.getString(0))
            }
        }
    }

    private fun listTransactions(): List<Map<String, Any?>> = readableDatabase.rawQuery(
        """
        SELECT hash, amount_minor, occurred_at_utc_us, direction, merchant,
               payment_instrument, description, capture_metadata, category, payment_mode
        FROM transactions ORDER BY rowid DESC
        """.trimIndent(),
        null,
    ).use { cursor ->
        buildList {
            while (cursor.moveToNext()) {
                add(
                    mapOf(
                        "hash" to cursor.getString(0),
                        "amountMinor" to cursor.getLong(1),
                        "occurredAtUtcUs" to cursor.getLong(2),
                        "direction" to cursor.getString(3),
                        "merchant" to cursor.getString(4),
                        "paymentInstrument" to cursor.getString(5),
                        "description" to cursor.getString(6),
                        "captureMetadata" to cursor.getString(7),
                        "category" to cursor.getString(8),
                        "paymentMode" to cursor.getString(9),
                    ),
                )
            }
        }
    }

    private fun transactionValues(call: MethodCall) = ContentValues().apply {
        put("amount_minor", requireNotNull(call.argument<Number>("amountMinor")).toLong())
        put("occurred_at_utc_us", requireNotNull(call.argument<Number>("occurredAtUtcUs")).toLong())
        put("direction", requireNotNull(call.argument<String>("direction")))
        put("merchant", requireNotNull(call.argument<String>("merchant")))
        put("payment_instrument", call.argument<String>("paymentInstrument"))
        put("description", requireNotNull(call.argument<String>("description")))
        put("category", requireNotNull(call.argument<String>("category")))
        put("payment_mode", requireNotNull(call.argument<String>("paymentMode")))
    }

    private fun insertTransaction(call: MethodCall, hash: String, metadata: String): Boolean {
        val values = transactionValues(call).apply {
            put("hash", hash)
            put("email_body", call.argument<String>("emailBody"))
            put("capture_metadata", metadata)
        }
        val db = writableDatabase
        db.beginTransactionNonExclusive()
        try {
            val exists = db.rawQuery("SELECT 1 FROM transactions WHERE hash = ?", arrayOf(hash))
                .use { it.moveToFirst() }
            if (!exists) db.insertOrThrow("transactions", null, values)
            db.setTransactionSuccessful()
            return !exists
        } finally {
            db.endTransaction()
        }
    }

    private fun updateTransaction(hash: String, values: ContentValues) {
        check(writableDatabase.update("transactions", values, "hash = ?", arrayOf(hash)) == 1)
    }

    private fun updateTransactionCategories(hashes: List<String>, category: String) {
        val db = writableDatabase
        db.beginTransactionNonExclusive()
        try {
            db.compileStatement("UPDATE transactions SET category = ? WHERE hash = ?").use { statement ->
                statement.bindString(1, category)
                for (hash in hashes) {
                    statement.bindString(2, hash)
                    check(statement.executeUpdateDelete() == 1)
                }
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    private fun readTransactionEmailBody(hash: String): String? {
        val db = readableDatabase
        val size = db.rawQuery(
            "SELECT length(CAST(email_body AS BLOB)) FROM transactions WHERE hash = ?",
            arrayOf(hash),
        ).use { cursor ->
            if (!cursor.moveToFirst() || cursor.isNull(0)) return null
            cursor.getInt(0)
        }
        val body = ByteArray(size)
        val chunkSize = 64 * 1024
        for (offset in 0 until size step chunkSize) {
            val byteCount = minOf(chunkSize, size - offset)
            db.rawQuery(
                "SELECT substr(CAST(email_body AS BLOB), ?, ?) FROM transactions WHERE hash = ?",
                arrayOf((offset + 1).toString(), byteCount.toString(), hash),
            ).use { cursor ->
                check(cursor.moveToFirst() && !cursor.isNull(0))
                val chunk = cursor.getBlob(0)
                check(chunk.size == byteCount)
                chunk.copyInto(body, destinationOffset = offset)
            }
        }
        return body.toString(Charsets.UTF_8)
    }

    private fun deleteTransactions(hashes: List<String>) {
        val db = writableDatabase
        db.beginTransactionNonExclusive()
        try {
            db.compileStatement("DELETE FROM transactions WHERE hash = ?").use { statement ->
                for (hash in hashes) {
                    statement.bindString(1, hash)
                    statement.executeUpdateDelete()
                }
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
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

    @Synchronized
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
