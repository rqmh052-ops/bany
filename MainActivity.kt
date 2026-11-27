package com.bynux.app

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.KeyStore
import java.util.UUID
import java.util.concurrent.Executors
import java.util.zip.ZipInputStream
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    private var nativeChannel: MethodChannel? = null
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        nativeChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "github_uploader/native",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                handleCall(call, result)
            }
        }
    }

    override fun onDestroy() {
        nativeChannel?.setMethodCallHandler(null)
        nativeChannel = null
        ioExecutor.shutdown()
        super.onDestroy()
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "saveToken" -> {
                    val token = call.argument<String>("token").orEmpty()
                    SecureTokenStore.save(applicationContext, token)
                    result.success(true)
                }
                "getToken" -> {
                    result.success(SecureTokenStore.read(applicationContext))
                }
                "deleteToken" -> {
                    SecureTokenStore.clear(applicationContext)
                    result.success(true)
                }
                "getLang" -> {
                    val prefs = applicationContext.getSharedPreferences("bynux_prefs", Context.MODE_PRIVATE)
                    val lang = prefs.getString("lang", "ar") ?: "ar"
                    result.success(if (lang == "en") "en" else "ar")
                }
                "saveLang" -> {
                    val lang = if (call.argument<String>("lang") == "en") "en" else "ar"
                    val prefs = applicationContext.getSharedPreferences("bynux_prefs", Context.MODE_PRIVATE)
                    prefs.edit().putString("lang", lang).apply()
                    result.success(true)
                }
                "extractZip" -> {
                    val zipPath = call.argument<String>("zipPath").orEmpty()
                    if (zipPath.isEmpty()) {
                        result.error("invalid_args", "مسار ملف ZIP فارغ", null)
                        return
                    }
                    ioExecutor.execute {
                        try {
                            val data = ZipExtractor.extract(applicationContext, File(zipPath))
                            mainHandler.post { result.success(data) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("zip_error", t.message ?: "فشل فك ضغط الملف", null)
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        } catch (t: Throwable) {
            result.error("native_error", t.message ?: t.javaClass.simpleName, null)
        }
    }
}

/** تخزين التوكن مشفراً عبر Android Keystore (AES-256-GCM) داخل SharedPreferences خاصة بالتطبيق. */
private object SecureTokenStore {
    private const val PREFS_NAME = "gh_uploader_secure"
    private const val KEY_TOKEN = "token_enc"
    private const val KEY_ALIAS = "gh_uploader_aes_key"
    private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"

    private fun getOrCreateKey(): SecretKey {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val existing = ks.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry
        if (existing != null) return existing.secretKey
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        gen.init(spec)
        return gen.generateKey()
    }

    fun save(context: Context, token: String) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        val iv = cipher.iv
        val encrypted = cipher.doFinal(token.toByteArray(Charsets.UTF_8))
        val payload = Base64.encodeToString(iv, Base64.NO_WRAP) + ":" +
            Base64.encodeToString(encrypted, Base64.NO_WRAP)
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_TOKEN, payload)
            .apply()
    }

    fun read(context: Context): String? {
        val raw = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_TOKEN, null) ?: return null
        val parts = raw.split(":", limit = 2)
        if (parts.size != 2) return null
        return try {
            val iv = Base64.decode(parts[0], Base64.NO_WRAP)
            val data = Base64.decode(parts[1], Base64.NO_WRAP)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(128, iv))
            String(cipher.doFinal(data), Charsets.UTF_8)
        } catch (_: Throwable) {
            clear(context)
            null
        }
    }

    fun clear(context: Context) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .remove(KEY_TOKEN)
            .apply()
    }
}

/** فك ضغط ZIP محلياً بأمان: يمنع المسارات الخطرة، يتجاهل __MACOSX و.DS_Store، ويزيل مجلد الجذر الواحد. */
private object ZipExtractor {
    private const val MAX_FILE_BYTES = 100L * 1024L * 1024L // 100 MB

    private fun sanitizePath(rawName: String): String? {
        val normalized = rawName.replace('\\', '/')
        if (normalized.isEmpty()) return null
        if (normalized.startsWith("/") || normalized.matches(Regex("^[A-Za-z]:/.*"))) {
            throw SecurityException("مسار مطلق غير مسموح داخل الأرشيف: $rawName")
        }
        val rawParts = normalized.split('/').filter { it.isNotEmpty() }
        val parts = mutableListOf<String>()
        for (p in rawParts) {
            if (p == "..") {
                throw SecurityException("مسار خطر غير مسموح داخل الأرشيف: $rawName")
            }
            if (p == ".") continue
            if (p == "__MACOSX") return null
            parts.add(p)
        }
        if (parts.isEmpty()) return null
        if (parts.last() == ".DS_Store") return null
        return parts.joinToString("/")
    }

    fun extract(context: Context, zipFile: File): Map<String, Any?> {
        if (!zipFile.isFile) throw IllegalArgumentException("ملف ZIP غير موجود")
        val workDir = File(context.cacheDir, "gh_zip_${UUID.randomUUID()}")
        if (!workDir.mkdirs()) throw IllegalStateException("تعذر إنشاء مجلد مؤقت لفك الضغط")
        val canonicalRoot = workDir.canonicalPath + File.separator

        val rawFiles = mutableListOf<Triple<String, File, Long>>()
        val skippedLarge = mutableListOf<String>()
        val buffer = ByteArray(64 * 1024)
        var counter = 0

        try {
            ZipInputStream(BufferedInputStream(FileInputStream(zipFile))).use { zis ->
                while (true) {
                    val entry = zis.nextEntry ?: break
                    try {
                        if (entry.isDirectory) continue
                        val cleanRel = sanitizePath(entry.name) ?: continue

                        // فحص المسار القانوني لمنع Zip Slip
                        val checkTarget = File(workDir, cleanRel)
                        if (!checkTarget.canonicalPath.startsWith(canonicalRoot)) {
                            throw SecurityException("مسار خارج المجلد المسموح: ${entry.name}")
                        }

                        // نحفظ الملف باسم مسطح مؤقت لتفادي أي تعارض أسماء أو مسارات طويلة على أندرويد
                        val outFile = File(workDir, "f_${counter++}.bin")
                        var total = 0L
                        var tooLarge = false
                        FileOutputStream(outFile).use { fos ->
                            while (true) {
                                val read = zis.read(buffer)
                                if (read <= 0) break
                                total += read
                                if (total > MAX_FILE_BYTES) {
                                    tooLarge = true
                                    break
                                }
                                fos.write(buffer, 0, read)
                            }
                        }
                        if (tooLarge) {
                            outFile.delete()
                            skippedLarge.add(cleanRel)
                        } else {
                            rawFiles.add(Triple(cleanRel, outFile, total))
                        }
                    } finally {
                        zis.closeEntry()
                    }
                }
            }
        } catch (t: Throwable) {
            workDir.deleteRecursively()
            throw t
        }

        // إذا كان كل المحتوى داخل مجلد جذر واحد فقط، نزيل هذا المجلد ونرفع ما بداخله
        val allPaths = rawFiles.map { it.first } + skippedLarge
        var stripPrefix: String? = null
        if (allPaths.isNotEmpty() && allPaths.all { it.contains('/') }) {
            val firstRoot = allPaths.first().substringBefore('/')
            if (firstRoot.isNotEmpty() && allPaths.all { it.startsWith("$firstRoot/") }) {
                stripPrefix = "$firstRoot/"
            }
        }

        fun strip(path: String): String =
            if (stripPrefix != null && path.startsWith(stripPrefix)) {
                path.removePrefix(stripPrefix)
            } else {
                path
            }

        val finalFiles = rawFiles.map { (rel, file, size) ->
            mapOf(
                "path" to strip(rel),
                "absPath" to file.absolutePath,
                "size" to size,
            )
        }
        val finalSkipped = skippedLarge.map { strip(it) }

        return mapOf(
            "outDir" to workDir.absolutePath,
            "files" to finalFiles,
            "skippedLarge" to finalSkipped,
        )
    }
}
