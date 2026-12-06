package com.example.elio

import android.Manifest
import android.content.ContentResolver
import android.content.ContentUris
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.util.LruCache
import android.util.Size
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

sealed class CompanionException(val code: String, message: String) : Exception(message) {
    class PermissionDenied(message: String) : CompanionException("PERMISSION_DENIED", message)
    class MediaNotFound(message: String) : CompanionException("MEDIA_NOT_FOUND", message)
    class InvalidUri(message: String) : CompanionException("INVALID_URI", message)
    class ProviderError(message: String) : CompanionException("PROVIDER_ERROR", message)
    class SessionInvalid(message: String) : CompanionException("SESSION_INVALID", message)
    class SessionExpired(message: String) : CompanionException("SESSION_EXPIRED", message)
    class Cancelled(message: String = "Transfer cancelled") : CompanionException("CANCELLED", message)
}

/** Keeps selected URI capabilities in the Android process. Dart can stage only a selected token. */
class CompanionMediaBridge(private val activity: MainActivity, messenger: BinaryMessenger) {
    private data class Item(
        val token: String, val session: String, val uri: Uri, val volume: String,
        val mediaId: Long, val generation: Long, val version: String,
        val name: String, val mime: String, val size: Long, val expires: Long,
        val dateAdded: Long = 0L, val duration: Long = 0L,
        // Expiry is enforced on the monotonic clock (immune to clock changes);
        // `expires` is only the wall-clock value sent to the receiver.
        val expiresRealtime: Long = 0L,
    ) {
        fun data(): Map<String, Any> = mapOf(
            "token" to token, "sessionId" to session, "uri" to uri.toString(),
            "androidApi" to Build.VERSION.SDK_INT,
            "volume" to volume, "mediaId" to mediaId, "generation" to generation,
            "storeVersion" to version, "name" to name, "mimeType" to mime,
            "size" to size, "expiresAt" to expires,
            "dateAdded" to dateAdded, "duration" to duration,
        )
    }

    private val channel = MethodChannel(messenger, "elio/android_companion")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val random = SecureRandom()
    private val cancelled = AtomicBoolean(false)
    private val available = mutableMapOf<String, Item>()
    private val selected = mutableMapOf<String, Item>()
    private val staged = mutableMapOf<String, File>()
    private val thumbnailCache = object : LruCache<String, ByteArray>(30 * 1024 * 1024) {
        override fun sizeOf(key: String, value: ByteArray): Int = value.size
    }
    private var pending: MethodChannel.Result? = null
    private val maxItemBytes = 4L * 1024 * 1024 * 1024

    // New photos and videos tell the open picker to reload. Bursts (a video
    // flips IS_PENDING and gets thumbnails) are merged into one event.
    private val events = MethodChannel(messenger, "elio/android_companion_events")
    private val notifyChanged = Runnable { events.invokeMethod("mediaChanged", null) }
    private val mediaObserver = object : ContentObserver(main) {
        override fun onChange(selfChange: Boolean) {
            main.removeCallbacks(notifyChanged)
            main.postDelayed(notifyChanged, 500)
        }
    }

    init {
        for (collection in listOf(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, MediaStore.Video.Media.EXTERNAL_CONTENT_URI)) {
            activity.contentResolver.registerContentObserver(collection, true, mediaObserver)
        }
        activity.cacheDir.listFiles()?.filter { it.name.startsWith("elio-stage-") }?.forEach { it.delete() }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getDeviceName" -> {
                    result.success(getDeviceName())
                }
                "checkPermissions" -> {
                    val isPartial = Build.VERSION.SDK_INT >= 34 &&
                        activity.checkSelfPermission(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == PackageManager.PERMISSION_GRANTED &&
                        activity.checkSelfPermission(Manifest.permission.READ_MEDIA_IMAGES) != PackageManager.PERMISSION_GRANTED
                    result.success(mapOf(
                        "granted" to permitted(),
                        "partial" to isPartial,
                    ))
                }
                "requestPermissions" -> {
                    if (permitted()) {
                        val isPartial = Build.VERSION.SDK_INT >= 34 &&
                            activity.checkSelfPermission(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == PackageManager.PERMISSION_GRANTED &&
                            activity.checkSelfPermission(Manifest.permission.READ_MEDIA_IMAGES) != PackageManager.PERMISSION_GRANTED
                        result.success(mapOf("granted" to true, "partial" to isPartial))
                    } else {
                        pending = result
                        activity.requestPermissions(permissions(), 43001)
                    }
                }
                "queryMedia" -> {
                    worker.execute {
                        try {
                            val rows = gallery()
                            available.clear()
                            rows.forEach { available[it.token] = it }
                            main.post { result.success(rows.map { it.data() }) }
                        } catch (ce: CompanionException) {
                            main.post { result.error(ce.code, ce.message, null) }
                        } catch (e: Exception) {
                            main.post { result.error("QUERY_FAILED", e.message ?: "Query failed", null) }
                        }
                    }
                }
                "thumbnail" -> {
                    val token = call.argument<String>("token")
                    val width = call.argument<Int>("width") ?: 256
                    val height = call.argument<Int>("height") ?: 256
                    if (token == null) {
                        result.error("INVALID", "Missing token", null)
                    } else {
                        worker.execute {
                            val bytes = getThumbnailBytes(token, width, height)
                            main.post { result.success(bytes) }
                        }
                    }
                }
                "confirmSelection" -> {
                    val tokens = call.argument<List<String>>("tokens") ?: emptyList()
                    if (tokens.isEmpty() || tokens.size > 100) {
                        result.error("INVALID_SELECTION", "Select 1 to 100 items", null)
                    } else {
                        staged.values.forEach { it.delete() }
                        staged.clear()
                        selected.clear()
                        try {
                            val picked = mutableListOf<Item>()
                            for (tok in tokens) {
                                val item = available[tok] ?: selected[tok]
                                    ?: throw CompanionException.SessionInvalid("Item expired or not found")
                                selected[tok] = item
                                picked.add(item)
                            }
                            result.success(picked.map { it.data() })
                        } catch (ce: CompanionException) {
                            result.error(ce.code, ce.message, null)
                        }
                    }
                }
                "select" -> select(result)
                "stage" -> {
                    val token = call.argument<String>("token")
                    if (token == null) {
                        result.error("INVALID", "Selection token missing", null)
                    } else {
                        cancelled.set(false)
                        worker.execute {
                            try {
                                val data = stage(token)
                                main.post { result.success(data) }
                            } catch (ce: CompanionException) {
                                main.post { result.error(ce.code, ce.message, null) }
                            } catch (error: Exception) {
                                main.post { result.error("STAGE_FAILED", error.message ?: "Stage failed", null) }
                            }
                        }
                    }
                }
                "cancel" -> { cancelled.set(true); result.success(null) }
                "release" -> {
                    val token = call.argument<String>("token")
                    staged.remove(token)?.delete()
                    result.success(null)
                }
                "clear" -> {
                    cancelled.set(true)
                    selected.clear()
                    staged.values.forEach { it.delete() }
                    staged.clear()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun id(): String = ByteArray(32).also { random.nextBytes(it) }
        .let { Base64.getUrlEncoder().encodeToString(it) }

    private fun permissions(): Array<String> = when {
        Build.VERSION.SDK_INT >= 34 -> arrayOf(
            Manifest.permission.READ_MEDIA_IMAGES,
            Manifest.permission.READ_MEDIA_VIDEO,
            Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED,
            Manifest.permission.ACCESS_MEDIA_LOCATION,
        )
        Build.VERSION.SDK_INT >= 33 -> arrayOf(
            Manifest.permission.READ_MEDIA_IMAGES,
            Manifest.permission.READ_MEDIA_VIDEO,
            Manifest.permission.ACCESS_MEDIA_LOCATION,
        )
        Build.VERSION.SDK_INT >= 29 -> arrayOf(
            Manifest.permission.READ_EXTERNAL_STORAGE,
            Manifest.permission.ACCESS_MEDIA_LOCATION,
        )
        else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
    }

    private fun permitted() = when {
        Build.VERSION.SDK_INT >= 34 -> {
            activity.checkSelfPermission(Manifest.permission.READ_MEDIA_IMAGES) == PackageManager.PERMISSION_GRANTED ||
            activity.checkSelfPermission(Manifest.permission.READ_MEDIA_VIDEO) == PackageManager.PERMISSION_GRANTED ||
            activity.checkSelfPermission(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == PackageManager.PERMISSION_GRANTED
        }
        Build.VERSION.SDK_INT >= 33 -> {
            activity.checkSelfPermission(Manifest.permission.READ_MEDIA_IMAGES) == PackageManager.PERMISSION_GRANTED ||
            activity.checkSelfPermission(Manifest.permission.READ_MEDIA_VIDEO) == PackageManager.PERMISSION_GRANTED
        }
        else -> activity.checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
    }

    private fun select(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 30) {
            result.error("UNSUPPORTED", "Android 11 or newer is required", null)
        } else if (!permitted()) {
            pending = result
            activity.requestPermissions(permissions(), 43001)
        } else {
            worker.execute {
                try {
                    val rows = gallery()
                    available.clear()
                    rows.forEach { available[it.token] = it }
                    main.post { result.success(rows.map { it.data() }) }
                } catch (ce: CompanionException) {
                    main.post { result.error(ce.code, ce.message, null) }
                } catch (error: Exception) {
                    main.post { result.error("QUERY_FAILED", error.message ?: "Media query failed", null) }
                }
            }
        }
    }

    fun onPermissions(requestCode: Int) {
        if (requestCode != 43001) return
        val result = pending ?: return
        pending = null
        val isPartial = Build.VERSION.SDK_INT >= 34 &&
            activity.checkSelfPermission(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == PackageManager.PERMISSION_GRANTED &&
            activity.checkSelfPermission(Manifest.permission.READ_MEDIA_IMAGES) != PackageManager.PERMISSION_GRANTED
        if (permitted()) {
            result.success(mapOf("granted" to true, "partial" to isPartial))
        } else {
            result.error("PERMISSION_DENIED", "Media access denied", null)
        }
    }

    private fun getThumbnailBytes(token: String, width: Int, height: Int): ByteArray? {
        val item = available[token] ?: selected[token] ?: return null
        val cacheKey = "$token-$width-$height"
        thumbnailCache.get(cacheKey)?.let { return it }

        return try {
            val size = Size(width.coerceIn(64, 1280), height.coerceIn(64, 1280))
            val bitmap = activity.contentResolver.loadThumbnail(item.uri, size, null)
            val stream = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.JPEG, 80, stream)
            val bytes = stream.toByteArray()
            thumbnailCache.put(cacheKey, bytes)
            bytes
        } catch (_: Exception) {
            null
        }
    }

    private fun gallery(): List<Item> {
        if (!permitted()) {
            throw CompanionException.PermissionDenied("Media permission not granted")
        }
        val session = id()
        val expires = System.currentTimeMillis() + 10 * 60 * 1000
        val expiresRealtime = SystemClock.elapsedRealtime() + 10 * 60 * 1000
        val columns = arrayOf(
            MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.MIME_TYPE, MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.GENERATION_MODIFIED,
            MediaStore.MediaColumns.DATE_ADDED,
            MediaStore.MediaColumns.DURATION,
        )
        // A reload keeps the token of media it already knows (same file, same
        // generation) so selections and cached thumbnails stay valid.
        val known = available.values.toList().associateBy { "${it.volume}:${it.mediaId}:${it.generation}" }
        val result = mutableListOf<Item>()
        for (collection in listOf(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, MediaStore.Video.Media.EXTERNAL_CONTENT_URI)) {
            val args = Bundle().apply {
                putString(ContentResolver.QUERY_ARG_SQL_SELECTION, "${MediaStore.MediaColumns.IS_PENDING}=0 AND ${MediaStore.MediaColumns.IS_TRASHED}=0")
                putString(ContentResolver.QUERY_ARG_SQL_SORT_ORDER, "${MediaStore.MediaColumns.DATE_ADDED} DESC")
                putInt(ContentResolver.QUERY_ARG_LIMIT, 500)
            }
            try {
                activity.contentResolver.query(collection, columns, args, null)?.use { cursor ->
                    val volume = collection.pathSegments[0]
                    val version = MediaStore.getVersion(activity, volume)
                        ?: throw CompanionException.ProviderError("MediaStore version unavailable for volume $volume")
                    while (cursor.moveToNext() && result.size < 1000) {
                        val mediaId = cursor.getLong(0)
                        val name = cursor.getString(1) ?: continue
                        val mime = cursor.getString(2) ?: continue
                        val size = cursor.getLong(3)
                        val dateAdded = if (!cursor.isNull(5)) cursor.getLong(5) else 0L
                        val duration = if (!cursor.isNull(6)) cursor.getLong(6) else 0L
                        if (size <= 0 || size > maxItemBytes ||
                            !(mime.startsWith("image/") || mime.startsWith("video/"))) continue
                        val generation = cursor.getLong(4)
                        val token = known["$volume:$mediaId:$generation"]?.token ?: id()
                        result.add(Item(token, session, ContentUris.withAppendedId(collection, mediaId),
                            volume, mediaId, generation, version, name, mime, size, expires,
                            dateAdded, duration, expiresRealtime))
                    }
                }
            } catch (e: SecurityException) {
                throw CompanionException.PermissionDenied("Permission denied reading media collection: ${e.message}")
            }
        }
        return result
    }

    private fun requery(item: Item) {
        if (!permitted()) {
            throw CompanionException.PermissionDenied("Media access permission revoked")
        }
        if (SystemClock.elapsedRealtime() >= item.expiresRealtime) {
            throw CompanionException.SessionExpired("Selection expired. Select the items again.")
        }
        if (MediaStore.getVersion(activity, item.volume) != item.version) {
            throw CompanionException.SessionInvalid("MediaStore version changed")
        }
        val columns = arrayOf(
            MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.MIME_TYPE, MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.GENERATION_MODIFIED,
            MediaStore.MediaColumns.IS_PENDING, MediaStore.MediaColumns.IS_TRASHED,
        )
        try {
            activity.contentResolver.query(item.uri, columns, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) throw CompanionException.MediaNotFound("Selected item no longer exists in MediaStore: ${item.name}")
                val matches = cursor.getLong(0) == item.mediaId &&
                    cursor.getString(1) == item.name && cursor.getString(2) == item.mime &&
                    cursor.getLong(3) == item.size && cursor.getLong(4) == item.generation &&
                    cursor.getInt(5) == 0 && cursor.getInt(6) == 0
                if (!matches || cursor.moveToNext()) {
                    throw CompanionException.SessionInvalid("Selected item modified or replaced in MediaStore: ${item.name}")
                }
                return
            }
        } catch (ce: CompanionException) {
            throw ce
        } catch (e: SecurityException) {
            throw CompanionException.PermissionDenied("Permission denied during requery: ${e.message}")
        } catch (e: IllegalArgumentException) {
            throw CompanionException.InvalidUri("Invalid URI during requery: ${e.message}")
        } catch (e: Exception) {
            throw CompanionException.ProviderError("Error querying MediaStore: ${e.message}")
        }
        throw CompanionException.MediaNotFound("Selected media URI unavailable: ${item.uri}")
    }

    private fun openOriginalStream(item: Item): InputStream {
        if (item.uri.scheme != "content" || item.uri.authority != "media") {
            throw CompanionException.InvalidUri("Unsupported media URI: ${item.uri}")
        }
        val targetUris = mutableListOf<Uri>()

        // If ACCESS_MEDIA_LOCATION is granted on Android 10+, prioritize setRequireOriginal
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            activity.checkSelfPermission(Manifest.permission.ACCESS_MEDIA_LOCATION) == PackageManager.PERMISSION_GRANTED) {
            try {
                targetUris.add(MediaStore.setRequireOriginal(item.uri))
            } catch (_: Exception) {}
        }
        targetUris.add(item.uri)

        // Also check if canonicalize produces a distinct volume URI (e.g. external_primary)
        try {
            activity.contentResolver.canonicalize(item.uri)?.let { canonical ->
                if (canonical != item.uri && !targetUris.contains(canonical)) {
                    targetUris.add(canonical)
                }
            }
        } catch (_: Exception) {}

        var lastSecurityException: SecurityException? = null
        var lastFileNotFoundException: FileNotFoundException? = null

        for (u in targetUris) {
            // 1. Try standard openInputStream
            try {
                val stream = activity.contentResolver.openInputStream(u)
                if (stream != null) return stream
            } catch (e: SecurityException) {
                lastSecurityException = e
            } catch (e: FileNotFoundException) {
                lastFileNotFoundException = e
            } catch (e: IllegalArgumentException) {
                throw CompanionException.InvalidUri("Invalid URI for content resolver: ${e.message}")
            }

            // 2. Try openAssetFileDescriptor
            try {
                val afd = activity.contentResolver.openAssetFileDescriptor(u, "r")
                if (afd != null) {
                    val stream = afd.createInputStream()
                    if (stream != null) return stream
                }
            } catch (e: SecurityException) {
                lastSecurityException = e
            } catch (e: FileNotFoundException) {
                lastFileNotFoundException = e
            } catch (_: Exception) {}

            // 3. Try openFileDescriptor
            try {
                val pfd = activity.contentResolver.openFileDescriptor(u, "r")
                if (pfd != null) {
                    return ParcelFileDescriptor.AutoCloseInputStream(pfd)
                }
            } catch (e: SecurityException) {
                lastSecurityException = e
            } catch (e: FileNotFoundException) {
                lastFileNotFoundException = e
            } catch (e: IllegalArgumentException) {
                throw CompanionException.InvalidUri("Invalid URI for file descriptor: ${e.message}")
            }
        }

        if (lastSecurityException != null) {
            throw CompanionException.PermissionDenied(
                "Permission denied opening original stream: ${lastSecurityException.message}"
            )
        }
        if (lastFileNotFoundException != null) {
            throw CompanionException.MediaNotFound(
                "Original media file not found on disk: ${lastFileNotFoundException.message}"
            )
        }
        throw CompanionException.ProviderError("Content provider returned null stream for URI: ${item.uri}")
    }

    private fun readOriginal(item: Item, output: File?): String {
        val digest = MessageDigest.getInstance("SHA-256")
        var count = 0L
        val stream = openOriginalStream(item)
        try {
            stream.use { input ->
                val sink = output?.let { FileOutputStream(it) }
                try {
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        if (cancelled.get()) throw CompanionException.Cancelled("Transfer cancelled")
                        val n = input.read(buffer)
                        if (n < 0) break
                        count += n
                        if (count > item.size) {
                            throw CompanionException.ProviderError(
                                "Original grew during read (read > ${item.size} bytes)"
                            )
                        }
                        sink?.write(buffer, 0, n)
                        digest.update(buffer, 0, n)
                    }
                    sink?.fd?.sync()
                } finally {
                    sink?.close()
                }
            }
        } catch (e: CompanionException) {
            throw e
        } catch (e: SecurityException) {
            throw CompanionException.PermissionDenied("Permission denied during stream read: ${e.message}")
        } catch (e: FileNotFoundException) {
            throw CompanionException.MediaNotFound("Media file not found during read: ${e.message}")
        } catch (e: IOException) {
            throw CompanionException.ProviderError("I/O error during stream read: ${e.message}")
        }

        if (count != item.size) {
            throw CompanionException.ProviderError(
                "Original size mismatch (read $count bytes, expected ${item.size} bytes)"
            )
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun stage(token: String): Map<String, Any> {
        val item = selected[token] ?: available[token]
            ?: throw CompanionException.SessionInvalid("Item was not selected or session expired")
        selected[token] = item
        if (staged.isNotEmpty()) throw CompanionException.SessionInvalid("Another item is already staged")
        requery(item)
        val file = File(activity.cacheDir, "elio-stage-$token")
        try {
            val hash = readOriginal(item, file)
            requery(item)
            val verifyHash = readOriginal(item, null)
            if (verifyHash != hash) {
                throw CompanionException.SessionInvalid("Original changed during staging verification")
            }
            requery(item)
            if (cancelled.get()) throw CompanionException.Cancelled("Transfer cancelled")
            staged[token] = file
            return item.data() + mapOf("sha256" to hash, "cachePath" to file.absolutePath)
        } catch (error: Exception) {
            file.delete()
            throw error
        }
    }

    private fun getDeviceName(): String {
        try {
            val customName = android.provider.Settings.Global.getString(
                activity.contentResolver,
                android.provider.Settings.Global.DEVICE_NAME
            )
            if (!customName.isNullOrBlank()) {
                return customName.trim()
            }
        } catch (_: Exception) {}

        val manufacturer = Build.MANUFACTURER.orEmpty().trim()
        val model = Build.MODEL.orEmpty().trim()
        if (model.isBlank()) {
            return if (manufacturer.isNotBlank()) capitalize(manufacturer) else "Android Phone"
        }
        if (manufacturer.isBlank()) {
            return model
        }
        return if (model.lowercase().startsWith(manufacturer.lowercase())) {
            capitalize(model)
        } else {
            "${capitalize(manufacturer)} $model"
        }
    }

    private fun capitalize(s: String): String =
        s.replaceFirstChar { if (it.isLowerCase()) it.titlecase() else it.toString() }

    fun close() {
        main.removeCallbacks(notifyChanged)
        activity.contentResolver.unregisterContentObserver(mediaObserver)
        cancelled.set(true)
        pending?.error("CANCELLED", "Companion closed", null)
        staged.values.forEach { it.delete() }
        thumbnailCache.evictAll()
        worker.shutdownNow()
    }
}
