package com.example.elio

import android.app.Activity
import android.content.ContentResolver
import android.content.ContentUris
import android.content.Intent
import android.content.IntentSender
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Production-capable, safe native Android MediaStore Trash adapter.
 * Uses MediaStore.createTrashRequest on Android 11+ (API 30+).
 * 
 * Safety invariants:
 * 1. Strictly requires API 30+; refuses execution on older Android versions.
 * 2. Uses Android's system confirmation UI (IntentSender).
 * 3. Never performs direct filesystem deletion or ContentResolver.delete.
 * 4. Never performs permanent deletion.
 * 5. Re-queries MediaStore immediately prior to trash request to verify immutable source identity.
 * 6. Verifies actual IS_TRASHED outcome in MediaStore following system dialog completion.
 */
class MediaStoreTrashBridge(
    private val activity: Activity,
    messenger: BinaryMessenger
) {
    companion object {
        const val CHANNEL_NAME = "elio/android_mediastore_move"
        const val REQUEST_CODE_TRASH = 43101
        const val MAX_BATCH_SIZE = 50
    }

    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val worker = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private var activeTrashPendingResult: MethodChannel.Result? = null
    private var activeBatchItems: List<Map<String, Any>>? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "checkCapability" -> {
                    val supported = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
                    result.success(
                        mapOf(
                            "supported" to supported,
                            "strategy" to "trash",
                            "androidApiLevel" to Build.VERSION.SDK_INT,
                            "requiresSystemDialog" to true,
                            "isDryRunOnly" to false,
                            "reason" to if (supported) "MediaStore.createTrashRequest available" else "Requires Android 11 (API 30) or newer"
                        )
                    )
                }

                "requestTrashBatch" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
                        result.error(
                            "UNSUPPORTED_API",
                            "MediaStore trash operations require Android 11 (API 30) or newer",
                            null
                        )
                        return@setMethodCallHandler
                    }

                    if (activeTrashPendingResult != null) {
                        result.error(
                            "OPERATION_IN_PROGRESS",
                            "Another MediaStore trash confirmation dialog is already active",
                            null
                        )
                        return@setMethodCallHandler
                    }

                    val rawItems = call.argument<List<Map<String, Any>>>("items")
                    if (rawItems.isNullOrEmpty()) {
                        result.error("INVALID_ARGUMENTS", "items list must not be empty", null)
                        return@setMethodCallHandler
                    }

                    if (rawItems.size > MAX_BATCH_SIZE) {
                        result.error(
                            "BATCH_SIZE_EXCEEDED",
                            "Batch size exceeds maximum limit of $MAX_BATCH_SIZE items",
                            null
                        )
                        return@setMethodCallHandler
                    }

                    Log.d("ELIO_MOVE", "[ELIO_MOVE] Kotlin bridge entered: requestTrashBatch with ${rawItems.size} item(s)")
                    worker.execute {
                        handleTrashRequest(rawItems, result)
                    }
                }

                "queryItemStatus" -> {
                    val uriString = call.argument<String>("uri")
                    val mediaId = (call.argument<Number>("mediaId"))?.toLong()
                    if (uriString == null || mediaId == null) {
                        result.error("INVALID_ARGUMENTS", "uri and mediaId are required", null)
                        return@setMethodCallHandler
                    }

                    worker.execute {
                        val status = checkItemStatus(Uri.parse(uriString), mediaId)
                        mainHandler.post { result.success(status) }
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    /**
     * Validates source items against current MediaStore state, builds the trash request,
     * and launches the system IntentSender.
     */
    private fun handleTrashRequest(
        items: List<Map<String, Any>>,
        result: MethodChannel.Result
    ) {
        val resolver = activity.contentResolver
        val urisToTrash = mutableListOf<Uri>()
        val validatedItems = mutableListOf<Map<String, Any>>()

        // Step 1: Pre-condition check - re-query each item in MediaStore
        for (item in items) {
            val uriStr = item["uri"] as? String ?: continue
            val expectedMediaId = (item["mediaId"] as? Number)?.toLong() ?: -1L
            val expectedName = item["name"] as? String ?: ""
            val expectedSize = (item["size"] as? Number)?.toLong() ?: -1L
            val expectedGeneration = (item["generation"] as? Number)?.toLong() ?: -1L

            val uri = Uri.parse(uriStr)
            Log.d("ELIO_MOVE", "[ELIO_MOVE] MediaStore preflight check: uri=$uri, expectedId=$expectedMediaId, gen=$expectedGeneration")
            val validation = validateSourceItem(resolver, uri, expectedMediaId, expectedName, expectedSize, expectedGeneration)

            if (!validation.isValid) {
                Log.w("ELIO_MOVE", "[ELIO_MOVE] MediaStore preflight failed for uri=$uriStr: ${validation.reason}")
                mainHandler.post {
                    result.success(
                        mapOf(
                            "status" to "aborted",
                            "error" to "Source item identity altered or missing: ${validation.reason}",
                            "failedItemUri" to uriStr,
                            "items" to emptyList<Map<String, Any>>()
                        )
                    )
                }
                return
            }

            Log.d("ELIO_MOVE", "[ELIO_MOVE] MediaStore preflight passed for uri=$uriStr")
            urisToTrash.add(uri)
            validatedItems.add(item)
        }

        // Step 2: Request IntentSender from MediaStore
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                Log.d("ELIO_MOVE", "[ELIO_MOVE] Calling MediaStore.createTrashRequest for ${urisToTrash.size} URI(s)")
                val pendingIntent = MediaStore.createTrashRequest(resolver, urisToTrash, true)
                val intentSender = pendingIntent.intentSender

                mainHandler.post {
                    activeTrashPendingResult = result
                    activeBatchItems = validatedItems
                    try {
                        Log.d("ELIO_MOVE", "[ELIO_MOVE] Launching IntentSender system confirmation for ${urisToTrash.size} item(s)")
                        activity.startIntentSenderForResult(
                            intentSender,
                            REQUEST_CODE_TRASH,
                            null,
                            0,
                            0,
                            0
                        )
                    } catch (e: IntentSender.SendIntentException) {
                        Log.e("ELIO_MOVE", "[ELIO_MOVE] Failed to launch MediaStore IntentSender: ${e.message}")
                        activeTrashPendingResult = null
                        activeBatchItems = null
                        result.error("INTENT_SENDER_FAILED", "Failed to launch MediaStore system dialog: ${e.message}", null)
                    }
                }
            }
        } catch (e: Exception) {
            Log.e("ELIO_MOVE", "[ELIO_MOVE] Failed to create trash request: ${e.message}")
            mainHandler.post {
                result.error("CREATE_TRASH_FAILED", "Failed to create trash request: ${e.message}", null)
            }
        }
    }

    private data class SourceValidation(val isValid: Boolean, val reason: String? = null)

    /**
     * Strict pre-condition validation ensuring MediaStore item is identical to verified copy.
     */
    private fun validateSourceItem(
        resolver: ContentResolver,
        uri: Uri,
        expectedId: Long,
        expectedName: String,
        expectedSize: Long,
        expectedGeneration: Long
    ): SourceValidation {
        val columns = arrayOf(
            MediaStore.MediaColumns._ID,
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.GENERATION_MODIFIED,
            MediaStore.MediaColumns.IS_PENDING,
            MediaStore.MediaColumns.IS_TRASHED
        )

        try {
            resolver.query(uri, columns, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) {
                    return SourceValidation(false, "Item not found in MediaStore")
                }

                val actualId = cursor.getLong(0)
                val actualName = cursor.getString(1)
                val actualSize = cursor.getLong(2)
                val actualGen = cursor.getLong(3)
                val isPending = cursor.getInt(4)
                val isTrashed = cursor.getInt(5)

                if (actualId != expectedId) {
                    return SourceValidation(false, "Media ID mismatch (expected: $expectedId, actual: $actualId)")
                }
                if (actualName != expectedName) {
                    return SourceValidation(false, "Filename mismatch (expected: $expectedName, actual: $actualName)")
                }
                if (actualSize != expectedSize) {
                    return SourceValidation(false, "File size mismatch (expected: $expectedSize, actual: $actualSize)")
                }
                if (actualGen != expectedGeneration) {
                    return SourceValidation(false, "Generation modified mismatch (item was edited on device)")
                }
                if (isPending != 0) {
                    return SourceValidation(false, "Item is currently pending another operation")
                }
                if (isTrashed != 0) {
                    return SourceValidation(false, "Item is already marked as trashed")
                }

                return SourceValidation(true)
            } ?: return SourceValidation(false, "Query returned null cursor")
        } catch (e: Exception) {
            return SourceValidation(false, "Query exception: ${e.message}")
        }
    }

    /**
     * Handles Activity result from Android's system confirmation dialog.
     */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE_TRASH) return false

        Log.d("ELIO_MOVE", "[ELIO_MOVE] onActivityResult: requestCode=$requestCode, resultCode=$resultCode")
        val pending = activeTrashPendingResult ?: return false
        val batch = activeBatchItems ?: emptyList()
        activeTrashPendingResult = null
        activeBatchItems = null

        if (resultCode != Activity.RESULT_OK) {
            // User tapped "Deny" / "Cancel" or dismissed the system dialog
            Log.d("ELIO_MOVE", "[ELIO_MOVE] System dialog result: user cancelled / denied (resultCode=$resultCode)")
            pending.success(
                mapOf(
                    "status" to "user_denied",
                    "resultCode" to resultCode,
                    "items" to batch.map {
                        mapOf(
                            "moveOpId" to (it["moveOpId"] ?: ""),
                            "uri" to (it["uri"] ?: ""),
                            "outcome" to "user_denied",
                            "isTrashed" to false
                        )
                    }
                )
            )
            return true
        }

        // User confirmed in system dialog! Now independently verify the actual MediaStore trash status
        Log.d("ELIO_MOVE", "[ELIO_MOVE] System dialog result: approved (resultCode=RESULT_OK). Verifying IS_TRASHED in MediaStore...")
        worker.execute {
            val outcomes = mutableListOf<Map<String, Any>>()
            val resolver = activity.contentResolver

            for (item in batch) {
                val uriStr = item["uri"] as? String ?: ""
                val moveOpId = item["moveOpId"] as? String ?: ""
                val mediaId = (item["mediaId"] as? Number)?.toLong() ?: -1L
                val uri = Uri.parse(uriStr)

                val verification = verifyTrashStatus(resolver, uri, mediaId)
                Log.d("ELIO_MOVE", "[ELIO_MOVE] MediaStore postflight item: uri=$uriStr, outcome=${verification["outcome"]}, isTrashed=${verification["isTrashed"]}")
                outcomes.add(
                    mapOf(
                        "moveOpId" to moveOpId,
                        "uri" to uriStr,
                        "outcome" to verification["outcome"].toString(),
                        "isTrashed" to (verification["isTrashed"] == true)
                    )
                )
            }

            mainHandler.post {
                pending.success(
                    mapOf(
                        "status" to "completed",
                        "resultCode" to resultCode,
                        "items" to outcomes
                    )
                )
            }
        }

        return true
    }

    /**
     * Queries MediaStore with MATCH_INCLUDE to inspect IS_TRASHED flag.
     */
    private fun verifyTrashStatus(resolver: ContentResolver, uri: Uri, mediaId: Long): Map<String, Any> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            return mapOf("outcome" to "uncertain", "isTrashed" to false)
        }

        val columns = arrayOf(
            MediaStore.MediaColumns._ID,
            MediaStore.MediaColumns.IS_TRASHED
        )

        // Query with MATCH_INCLUDE so trashed items are returned
        val queryArgs = Bundle().apply {
            putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE)
        }

        try {
            resolver.query(uri, columns, queryArgs, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val isTrashed = cursor.getInt(1) == 1
                    return if (isTrashed) {
                        mapOf("outcome" to "trashed", "isTrashed" to true)
                    } else {
                        mapOf("outcome" to "active", "isTrashed" to false)
                    }
                }
            }

            // If not found even with MATCH_INCLUDE, verify if it was deleted or missing
            return mapOf("outcome" to "missing", "isTrashed" to false)
        } catch (e: Exception) {
            return mapOf("outcome" to "uncertain", "isTrashed" to false, "error" to (e.message ?: ""))
        }
    }

    private fun checkItemStatus(uri: Uri, mediaId: Long): Map<String, Any> {
        val resolver = activity.contentResolver
        return verifyTrashStatus(resolver, uri, mediaId)
    }

    fun close() {
        activeTrashPendingResult?.error("CANCELLED", "Bridge destroyed", null)
        activeTrashPendingResult = null
        activeBatchItems = null
        worker.shutdownNow()
    }
}
