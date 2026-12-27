package tech.leafyserver.yappitron

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.content.ContextCompat
import androidx.exifinterface.media.ExifInterface
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Native Android media handler for `tech.leafyserver.yappitron/media`:
 * - `encodePhoto`: decodes HEIC/HEIF/AVIF/TIFF/JPEG/PNG/WebP natively, applies EXIF orientation,
 *   strips all EXIF/GPS/XMP metadata, optionally downscales long edge, and encodes PNG (if alpha
 *   pixels are present) or JPEG at the requested quality.
 * - `saveToGallery`: writes images/videos through MediaStore without storage permissions on API 29+.
 * - `openAppSettings`: opens Android's App Info settings screen.
 */
class YapMediaHandler(private val context: Context) : MethodChannel.MethodCallHandler {

    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "encodePhoto" -> {
                val bytes = call.argument<ByteArray>("bytes")
                if (bytes == null || bytes.isEmpty()) {
                    result.error("INVALID_ARGS", "encodePhoto requires non-empty bytes", null)
                    return
                }
                val maxEdge = call.argument<Number>("maxEdge")?.toInt()
                val quality = (call.argument<Number>("quality")?.toInt() ?: 85).coerceIn(1, 100)
                // Re-encoding raw pixel data always strips EXIF/GPS/XMP metadata.
                val stripMetadata = call.argument<Boolean>("stripMetadata") ?: true
                val squareCrop = call.argument<Boolean>("squareCrop") ?: false
                val forceJpeg = call.argument<Boolean>("forceJpeg") ?: false

                executor.execute {
                    try {
                        val encoded = encodePhotoInternal(
                            bytes,
                            maxEdge,
                            quality,
                            stripMetadata,
                            squareCrop,
                            forceJpeg
                        )
                        mainHandler.post { result.success(encoded) }
                    } catch (t: Throwable) {
                        mainHandler.post {
                            result.error("ENCODE_FAILED", t.message ?: "Failed to encode photo", null)
                        }
                    }
                }
            }

            "saveToGallery" -> {
                val bytes = call.argument<ByteArray>("bytes")
                val name = call.argument<String>("name").orEmpty()
                val mime = call.argument<String>("mime").orEmpty()
                if (bytes == null || bytes.isEmpty()) {
                    result.success(false)
                    return
                }
                executor.execute {
                    var saved = false
                    try {
                        saved = saveToGalleryInternal(bytes, name, mime)
                    } catch (_: Throwable) {
                        saved = false
                    } finally {
                        mainHandler.post { result.success(saved) }
                    }
                }
            }

            "openAppSettings" -> {
                result.success(openAppSettingsInternal())
            }

            else -> result.notImplemented()
        }
    }

    fun dispose() {
        executor.shutdown()
    }

    private fun encodePhotoInternal(
        bytes: ByteArray,
        maxEdge: Int?,
        quality: Int,
        @Suppress("UNUSED_PARAMETER") stripMetadata: Boolean,
        squareCrop: Boolean,
        forceJpeg: Boolean
    ): Map<String, Any> {
        var working = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            decodeWithImageDecoder(bytes, maxEdge, squareCrop)
        } else {
            decodeLegacy(bytes, maxEdge, squareCrop)
        }

        try {
            if (squareCrop) {
                val side = min(working.width, working.height)
                val x = (working.width - side) / 2
                val y = (working.height - side) / 2
                if (working.width != side || working.height != side) {
                    val cropped = Bitmap.createBitmap(working, x, y, side, side)
                    if (cropped !== working) {
                        working.recycle()
                        working = cropped
                    }
                }
                if (maxEdge != null && maxEdge > 0 && side > maxEdge) {
                    val scaled = Bitmap.createScaledBitmap(working, maxEdge, maxEdge, true)
                    if (scaled !== working) {
                        working.recycle()
                        working = scaled
                    }
                }
            }

            if (forceJpeg && working.hasAlpha()) {
                val flat = Bitmap.createBitmap(working.width, working.height, Bitmap.Config.ARGB_8888)
                val canvas = Canvas(flat)
                canvas.drawColor(Color.WHITE)
                canvas.drawBitmap(working, 0f, 0f, null)
                working.recycle()
                working = flat
            }

            val width = working.width
            val height = working.height

            if (forceJpeg) {
                val maxAvatarBytes = 200 * 1024
                val qualities = linkedSetOf(quality, 85, 72, 55).filter { it <= quality }.ifEmpty { listOf(quality) }
                var encodedBytes = ByteArray(0)
                for (q in qualities) {
                    val output = ByteArrayOutputStream()
                    val ok = working.compress(Bitmap.CompressFormat.JPEG, q, output)
                    if (!ok) {
                        throw IllegalStateException("Bitmap.compress failed for image/jpeg")
                    }
                    encodedBytes = output.toByteArray()
                    if (encodedBytes.size <= maxAvatarBytes) {
                        break
                    }
                }
                return mapOf(
                    "bytes" to encodedBytes,
                    "mime" to "image/jpeg",
                    "width" to width,
                    "height" to height
                )
            }

            val usePng = hasRealTransparency(working)
            val format = if (usePng) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG
            val mime = if (usePng) "image/png" else "image/jpeg"

            val output = ByteArrayOutputStream()
            val ok = working.compress(format, quality, output)
            if (!ok) {
                throw IllegalStateException("Bitmap.compress failed for $mime")
            }

            return mapOf(
                "bytes" to output.toByteArray(),
                "mime" to mime,
                "width" to width,
                "height" to height
            )
        } finally {
            working.recycle()
        }
    }

    @androidx.annotation.RequiresApi(Build.VERSION_CODES.P)
    private fun decodeWithImageDecoder(bytes: ByteArray, maxEdge: Int?, squareCrop: Boolean): Bitmap {
        val source = ImageDecoder.createSource(ByteBuffer.wrap(bytes))
        return ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val srcW = info.size.width
            val srcH = info.size.height
            val refEdge = if (squareCrop) min(srcW, srcH) else max(srcW, srcH)
            if (maxEdge != null && maxEdge > 0 && refEdge > maxEdge) {
                val scale = maxEdge.toDouble() / refEdge.toDouble()
                val targetW = max(1, (srcW * scale).roundToInt())
                val targetH = max(1, (srcH * scale).roundToInt())
                decoder.setTargetSize(targetW, targetH)
            }
        }
    }

    private fun decodeLegacy(bytes: ByteArray, maxEdge: Int?, squareCrop: Boolean): Bitmap {
        val orientation = try {
            ExifInterface(ByteArrayInputStream(bytes)).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL
            )
        } catch (_: Exception) {
            ExifInterface.ORIENTATION_NORMAL
        }

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            throw IllegalArgumentException("Unsupported or corrupt image data")
        }

        var sampleSize = 1
        if (maxEdge != null && maxEdge > 0) {
            val refEdge = if (squareCrop) min(bounds.outWidth, bounds.outHeight) else max(bounds.outWidth, bounds.outHeight)
            while (refEdge / (sampleSize * 2) >= maxEdge) {
                sampleSize *= 2
            }
        }

        val decodeOpts = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        var bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, decodeOpts)
            ?: throw IllegalArgumentException("Failed to decode bitmap")

        val matrix = exifMatrix(orientation)
        if (!matrix.isIdentity) {
            val rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
            if (rotated !== bitmap) {
                bitmap.recycle()
                bitmap = rotated
            }
        }

        if (!squareCrop) {
            val longEdge = max(bitmap.width, bitmap.height)
            if (maxEdge != null && maxEdge > 0 && longEdge > maxEdge) {
                val scale = maxEdge.toDouble() / longEdge.toDouble()
                val targetW = max(1, (bitmap.width * scale).roundToInt())
                val targetH = max(1, (bitmap.height * scale).roundToInt())
                val scaled = Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
                if (scaled !== bitmap) {
                    bitmap.recycle()
                    bitmap = scaled
                }
            }
        }

        return bitmap
    }

    private fun exifMatrix(orientation: Int): Matrix = Matrix().apply {
        when (orientation) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> postScale(-1f, 1f)
            ExifInterface.ORIENTATION_ROTATE_180 -> postRotate(180f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                postRotate(90f)
                postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_90 -> postRotate(90f)
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                postRotate(-90f)
                postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_270 -> postRotate(270f)
        }
    }

    private fun hasRealTransparency(bitmap: Bitmap): Boolean {
        if (!bitmap.hasAlpha()) return false
        val width = bitmap.width
        val height = bitmap.height
        val row = IntArray(width)
        for (y in 0 until height) {
            bitmap.getPixels(row, 0, width, 0, y, width, 1)
            for (x in 0 until width) {
                if ((row[x] ushr 24) < 0xFF) {
                    return true
                }
            }
        }
        return false
    }

    private fun saveToGalleryInternal(bytes: ByteArray, rawName: String, rawMime: String): Boolean {
        val mime = normalizeGalleryMime(rawMime, rawName)
        val isVideo = mime.startsWith("video/")
        val safeName = sanitizeFilename(rawName, mime)

        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            saveViaMediaStore(bytes, safeName, mime, isVideo)
        } else {
            saveLegacyExternal(bytes, safeName, mime, isVideo)
        }
    }

    private fun normalizeGalleryMime(rawMime: String, rawName: String): String {
        val trimmed = rawMime.trim().lowercase()
        if (trimmed.startsWith("image/") || trimmed.startsWith("video/")) {
            return trimmed
        }
        val ext = rawName
            .substringAfterLast('/')
            .substringAfterLast('\\')
            .substringAfterLast('.', "")
            .lowercase()
        return when (ext) {
            "jpg", "jpeg" -> "image/jpeg"
            "png" -> "image/png"
            "webp" -> "image/webp"
            "gif" -> "image/gif"
            "heic", "heif" -> "image/heic"
            "mp4", "m4v" -> "video/mp4"
            "mov" -> "video/quicktime"
            "webm" -> "video/webm"
            else -> "image/jpeg"
        }
    }

    @androidx.annotation.RequiresApi(Build.VERSION_CODES.Q)
    private fun saveViaMediaStore(
        bytes: ByteArray,
        displayName: String,
        mime: String,
        isVideo: Boolean
    ): Boolean {
        val resolver = context.contentResolver
        var itemUri: Uri? = null
        return try {
            val collection = if (isVideo) {
                MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            } else {
                MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            }
            val relativeDir = if (isVideo) {
                "${Environment.DIRECTORY_MOVIES}/Yappitron"
            } else {
                "${Environment.DIRECTORY_PICTURES}/Yappitron"
            }

            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
                put(MediaStore.MediaColumns.MIME_TYPE, mime)
                put(MediaStore.MediaColumns.RELATIVE_PATH, relativeDir)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }

            val inserted = resolver.insert(collection, values) ?: return false
            itemUri = inserted

            resolver.openOutputStream(inserted)?.use { stream ->
                stream.write(bytes)
                stream.flush()
            } ?: throw IllegalStateException("openOutputStream returned null")

            val done = ContentValues().apply {
                put(MediaStore.MediaColumns.IS_PENDING, 0)
            }
            resolver.update(inserted, done, null, null)
            true
        } catch (_: Throwable) {
            itemUri?.let { uri ->
                try {
                    resolver.delete(uri, null, null)
                } catch (_: Throwable) {
                }
            }
            false
        }
    }

    @Suppress("DEPRECATION")
    private fun saveLegacyExternal(
        bytes: ByteArray,
        displayName: String,
        mime: String,
        isVideo: Boolean
    ): Boolean {
        return try {
            if (ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.WRITE_EXTERNAL_STORAGE
                ) != PackageManager.PERMISSION_GRANTED
            ) {
                return false
            }
            val baseDir = Environment.getExternalStoragePublicDirectory(
                if (isVideo) Environment.DIRECTORY_MOVIES else Environment.DIRECTORY_PICTURES
            )
            val targetDir = File(baseDir, "Yappitron").apply { mkdirs() }
            val targetFile = uniqueFile(targetDir, displayName)
            targetFile.writeBytes(bytes)
            MediaScannerConnection.scanFile(
                context,
                arrayOf(targetFile.absolutePath),
                arrayOf(mime),
                null
            )
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun openAppSettingsInternal(): Boolean {
        return try {
            val intent = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", context.packageName, null)
            ).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun sanitizeFilename(rawName: String, mime: String): String {
        val cleaned = rawName
            .substringAfterLast('/')
            .substringAfterLast('\\')
            .replace(Regex("[^A-Za-z0-9._-]"), "_")
            .trim('.')
            .take(120)
        if (cleaned.isNotEmpty()) return cleaned

        val ext = when (mime.lowercase()) {
            "image/png" -> "png"
            "image/webp" -> "webp"
            "image/gif" -> "gif"
            "video/mp4" -> "mp4"
            "video/quicktime" -> "mov"
            "video/webm" -> "webm"
            else -> "jpg"
        }
        return "yappitron_${System.currentTimeMillis()}.$ext"
    }

    private fun uniqueFile(dir: File, filename: String): File {
        var candidate = File(dir, filename)
        if (!candidate.exists()) return candidate
        val dot = filename.lastIndexOf('.')
        val stem = if (dot > 0) filename.substring(0, dot) else filename
        val ext = if (dot > 0) filename.substring(dot) else ""
        var counter = 1
        while (candidate.exists()) {
            candidate = File(dir, "${stem}_$counter$ext")
            counter++
        }
        return candidate
    }
}
