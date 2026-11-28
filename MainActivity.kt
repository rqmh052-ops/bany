package com.bynbuild.app

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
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
            "bynbuild/native",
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
                    val prefs = applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    val lang = prefs.getString("lang", "ar") ?: "ar"
                    result.success(if (lang == "en") "en" else "ar")
                }
                "saveLang" -> {
                    val lang = if (call.argument<String>("lang") == "en") "en" else "ar"
                    val prefs = applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    prefs.edit().putString("lang", lang).apply()
                    result.success(true)
                }
                "getProjectsFilter" -> {
                    val prefs = applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    val mode = prefs.getString("projects_filter2", "app_only") ?: "app_only"
                    result.success(if (mode == "app_only") "app_only" else "all")
                }
                "saveProjectsFilter" -> {
                    val mode = if (call.argument<String>("mode") == "app_only") "app_only" else "all"
                    val prefs = applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    prefs.edit().putString("projects_filter2", mode).apply()
                    result.success(true)
                }
                "cacheGet" -> {
                    val prefs = applicationContext.getSharedPreferences("bynbuild_cache", Context.MODE_PRIVATE)
                    result.success(prefs.getString(call.argument<String>("key").orEmpty(), null))
                }
                "cachePut" -> {
                    val prefs = applicationContext.getSharedPreferences("bynbuild_cache", Context.MODE_PRIVATE)
                    prefs.edit()
                        .putString(call.argument<String>("key").orEmpty(), call.argument<String>("value").orEmpty())
                        .apply()
                    result.success(true)
                }
                "cacheClear" -> {
                    applicationContext.getSharedPreferences("bynbuild_cache", Context.MODE_PRIVATE)
                        .edit().clear().apply()
                    result.success(true)
                }
                "keepScreenOn" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    runOnUiThread {
                        if (on) {
                            window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                    }
                    result.success(true)
                }
                "saveDeviceFlow" -> {
                    val prefs = applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    prefs.edit()
                        .putString("df_device_code", call.argument<String>("deviceCode").orEmpty())
                        .putString("df_user_code", call.argument<String>("userCode").orEmpty())
                        .putString("df_verification_uri", call.argument<String>("verificationUri").orEmpty())
                        .putInt("df_interval", call.argument<Int>("interval") ?: 5)
                        .putLong("df_expires_at", (call.argument<Number>("expiresAtMs") ?: 0L).toLong())
                        .apply()
                    result.success(true)
                }
                "getDeviceFlow" -> {
                    val prefs = applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    val deviceCode = prefs.getString("df_device_code", null)
                    val userCode = prefs.getString("df_user_code", null)
                    val uri = prefs.getString("df_verification_uri", null)
                    val interval = prefs.getInt("df_interval", 5)
                    val expiresAt = prefs.getLong("df_expires_at", 0L)
                    if (deviceCode.isNullOrEmpty() || userCode.isNullOrEmpty() || expiresAt <= 0L) {
                        result.success(null)
                    } else {
                        result.success(
                            mapOf(
                                "deviceCode" to deviceCode,
                                "userCode" to userCode,
                                "verificationUri" to (uri ?: "https://github.com/login/device"),
                                "interval" to interval,
                                "expiresAtMs" to expiresAt,
                            )
                        )
                    }
                }
                "clearDeviceFlow" -> {
                    val prefs = applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    prefs.edit()
                        .remove("df_device_code")
                        .remove("df_user_code")
                        .remove("df_verification_uri")
                        .remove("df_interval")
                        .remove("df_expires_at")
                        .apply()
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
                "extractAndSaveApk" -> {
                    val zipPath = call.argument<String>("zipPath").orEmpty()
                    val baseName = call.argument<String>("baseName").orEmpty()
                    if (zipPath.isEmpty()) {
                        result.error("invalid_args", "مسار ملف الأرشيف فارغ", null)
                        return
                    }
                    ioExecutor.execute {
                        try {
                            val data = ApkExtractor.extractAndSave(applicationContext, File(zipPath), baseName)
                            mainHandler.post { result.success(data) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("apk_error", t.message ?: "تعذر استخراج وحفظ ملف APK", null)
                            }
                        }
                    }
                }
                "extractApkPrivate" -> {
                    val zipPath = call.argument<String>("zipPath").orEmpty()
                    val baseName = call.argument<String>("baseName").orEmpty()
                    if (zipPath.isEmpty()) {
                        result.error("invalid_args", "مسار ملف الأرشيف فارغ", null)
                        return
                    }
                    ioExecutor.execute {
                        try {
                            val data = ApkExtractor.extractPrivate(applicationContext, File(zipPath), baseName)
                            mainHandler.post { result.success(data) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("apk_error", t.message ?: "تعذر استخراج ملف APK", null)
                            }
                        }
                    }
                }
                "saveApkToDownloads" -> {
                    val path = call.argument<String>("path").orEmpty()
                    val name = call.argument<String>("name").orEmpty()
                    ioExecutor.execute {
                        try {
                            val data = ApkExtractor.saveToDownloads(applicationContext, File(path), name)
                            mainHandler.post { result.success(data) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("apk_error", t.message ?: "تعذر حفظ الملف في التنزيلات", null)
                            }
                        }
                    }
                }
                "canInstallApks" -> {
                    val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        packageManager.canRequestPackageInstalls()
                    } else {
                        true
                    }
                    result.success(ok)
                }
                "installApk" -> {
                    val path = call.argument<String>("path").orEmpty()
                    val file = File(path)
                    if (!file.isFile) {
                        result.error("invalid_args", "ملف APK غير موجود", null)
                        return
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
                        // أول مرة: نفتح صفحة السماح بالتثبيت من هذا التطبيق، ويُكمل التثبيت عند العودة
                        try {
                            val i = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(i)
                        } catch (_: Throwable) {
                        }
                        result.success("needs_permission")
                        return
                    }
                    registerInstallReceiver()
                    ioExecutor.execute {
                        try {
                            startInstallSession(file)
                            mainHandler.post { result.success("started") }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("install_error", t.message ?: "تعذر بدء التثبيت", null)
                            }
                        }
                    }
                }
                "shareApk" -> {
                    val uriStr = call.argument<String>("uri").orEmpty()
                    val ok = ApkExtractor.share(this, uriStr)
                    result.success(ok)
                }
                else -> result.notImplemented()
            }
        } catch (t: Throwable) {
            result.error("native_error", t.message ?: t.javaClass.simpleName, null)
        }
    }

    private var installReceiver: BroadcastReceiver? = null

    private fun notifyInstall(status: String, message: String) {
        mainHandler.post {
            nativeChannel?.invokeMethod(
                "installStatus",
                mapOf("status" to status, "message" to message),
            )
        }
    }

    private fun registerInstallReceiver() {
        if (installReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
                val msg = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: ""
                when (status) {
                    PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                        val confirm: Intent? = if (Build.VERSION.SDK_INT >= 33) {
                            intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                        } else {
                            @Suppress("DEPRECATION")
                            intent.getParcelableExtra(Intent.EXTRA_INTENT)
                        }
                        if (confirm != null) {
                            confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            try {
                                startActivity(confirm)
                            } catch (_: Throwable) {
                            }
                        }
                        notifyInstall("pending", "")
                    }
                    PackageInstaller.STATUS_SUCCESS -> notifyInstall("success", "")
                    PackageInstaller.STATUS_FAILURE_ABORTED -> notifyInstall("cancelled", msg)
                    else -> notifyInstall("failure", msg)
                }
            }
        }
        val filter = IntentFilter(ACTION_INSTALL_RESULT)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(receiver, filter)
        }
        installReceiver = receiver
    }

    /** يكتب ملف APK داخل جلسة PackageInstaller ثم يلتزم بها؛ النتيجة تصل عبر الـ receiver. */
    private fun startInstallSession(file: File) {
        val installer = packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setSize(file.length())
        val sessionId = installer.createSession(params)
        installer.openSession(sessionId).use { session ->
            FileInputStream(file).use { input ->
                session.openWrite("app.apk", 0, file.length()).use { out ->
                    input.copyTo(out, 64 * 1024)
                    session.fsync(out)
                }
            }
            val intent = Intent(ACTION_INSTALL_RESULT).setPackage(packageName)
            var flags = PendingIntent.FLAG_UPDATE_CURRENT
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) flags = flags or PendingIntent.FLAG_MUTABLE
            val pending = PendingIntent.getBroadcast(this, sessionId, intent, flags)
            session.commit(pending.intentSender)
        }
    }

    override fun onDestroy() {
        installReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: Throwable) {
            }
        }
        installReceiver = null
        super.onDestroy()
    }

    companion object {
        private const val PREFS_NAME = "bynbuild_prefs"
        private const val ACTION_INSTALL_RESULT = "com.bynbuild.app.INSTALL_RESULT"
    }
}

/** تخزين التوكن مشفراً عبر Android Keystore (AES-256-GCM) داخل SharedPreferences خاصة بالتطبيق. */
private object SecureTokenStore {
    private const val PREFS_NAME = "bynbuild_secure"
    private const val KEY_TOKEN = "token_enc"
    private const val KEY_ALIAS = "bynbuild_aes_key"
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
        val workDir = File(context.cacheDir, "bynbuild_zip_${UUID.randomUUID()}")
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

                        val checkTarget = File(workDir, cleanRel)
                        if (!checkTarget.canonicalPath.startsWith(canonicalRoot)) {
                            throw SecurityException("مسار خارج المجلد المسموح: ${entry.name}")
                        }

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

/** استخراج ملف APK من أرشيف artifact وحفظه في التنزيلات (MediaStore على أندرويد 10+ وتوافق مع الأقدم). */
private object ApkExtractor {
    private const val APK_MIME = "application/vnd.android.package-archive"

    private fun safeFileName(raw: String): String {
        val cleaned = raw.replace(Regex("[^A-Za-z0-9._-]"), "_").trim('_')
        val base = if (cleaned.isEmpty()) "bynBuild-app" else cleaned
        return if (base.lowercase().endsWith(".apk")) base else "$base.apk"
    }

    /** يفك ملف APK من أرشيف الـ artifact إلى مجلد خاص بالتطبيق ويحذف الـ ZIP بعدها. */
    fun extractPrivate(context: Context, zipFile: File, preferredName: String): Map<String, Any?> {
        if (!zipFile.isFile) throw IllegalArgumentException("ملف الأرشيف غير موجود")
        val dir = File(context.filesDir, "apk")
        dir.deleteRecursively()
        if (!dir.mkdirs()) throw IllegalStateException("تعذر إنشاء مجلد التطبيقات")
        val buffer = ByteArray(64 * 1024)
        var entryName = ""
        var outFile: File? = null
        try {
            ZipInputStream(BufferedInputStream(FileInputStream(zipFile))).use { zis ->
                while (true) {
                    val entry = zis.nextEntry ?: break
                    try {
                        if (!entry.isDirectory && entry.name.lowercase().endsWith(".apk")) {
                            entryName = entry.name.substringAfterLast('/').substringAfterLast('\\')
                            val name = safeFileName(if (preferredName.isNotBlank()) preferredName else entryName)
                            val target = File(dir, name)
                            FileOutputStream(target).use { fos ->
                                while (true) {
                                    val n = zis.read(buffer)
                                    if (n <= 0) break
                                    fos.write(buffer, 0, n)
                                }
                            }
                            outFile = target
                            break
                        }
                    } finally {
                        zis.closeEntry()
                    }
                }
            }
        } finally {
            zipFile.delete()
        }
        val apk = outFile
        if (apk == null || !apk.isFile || apk.length() == 0L) {
            throw IllegalStateException("لم يتم العثور على ملف APK داخل حزمة البناء")
        }
        return mapOf(
            "path" to apk.absolutePath,
            "fileName" to apk.name,
            "size" to apk.length(),
        )
    }

    fun saveToDownloads(context: Context, apk: File, preferredName: String): Map<String, Any?> {
        if (!apk.isFile) throw IllegalArgumentException("ملف APK غير موجود")
        val finalName = safeFileName(if (preferredName.isNotBlank()) preferredName else apk.name)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, finalName)
                put(MediaStore.Downloads.MIME_TYPE, APK_MIME)
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val resolver = context.contentResolver
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("تعذر حفظ الملف في مجلد التنزيلات")
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(apk).use { inp -> inp.copyTo(out, 64 * 1024) }
                } ?: throw IllegalStateException("تعذر فتح مجلد التنزيلات للكتابة")
                val done = ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }
                resolver.update(uri, done, null, null)
            } catch (t: Throwable) {
                resolver.delete(uri, null, null)
                throw t
            }
            return mapOf(
                "uri" to uri.toString(),
                "fileName" to finalName,
                "displayPath" to "Downloads/$finalName",
            )
        } else {
            @Suppress("DEPRECATION")
            val publicDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            val targetDir = if (publicDir != null && (publicDir.exists() || publicDir.mkdirs()) && publicDir.canWrite()) {
                publicDir
            } else {
                context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: context.filesDir
            }
            targetDir.mkdirs()
            val outFile = File(targetDir, finalName)
            FileInputStream(apk).use { inp -> FileOutputStream(outFile).use { out -> inp.copyTo(out, 64 * 1024) } }
            return mapOf(
                "uri" to Uri.fromFile(outFile).toString(),
                "fileName" to finalName,
                "displayPath" to outFile.absolutePath,
            )
        }
    }

    fun extractAndSave(context: Context, zipFile: File, preferredName: String): Map<String, Any?> {
        if (!zipFile.isFile) throw IllegalArgumentException("ملف الأرشيف غير موجود")
        val tmpApk = File(context.cacheDir, "bynbuild_apk_${UUID.randomUUID()}.apk")
        var entryFileName = ""
        val buffer = ByteArray(64 * 1024)
        var found = false

        try {
            ZipInputStream(BufferedInputStream(FileInputStream(zipFile))).use { zis ->
                while (true) {
                    val entry = zis.nextEntry ?: break
                    try {
                        if (!entry.isDirectory && entry.name.lowercase().endsWith(".apk")) {
                            entryFileName = entry.name.substringAfterLast('/').substringAfterLast('\\')
                            FileOutputStream(tmpApk).use { fos ->
                                while (true) {
                                    val n = zis.read(buffer)
                                    if (n <= 0) break
                                    fos.write(buffer, 0, n)
                                }
                            }
                            found = true
                            break
                        }
                    } finally {
                        zis.closeEntry()
                    }
                }
            }
            if (!found || !tmpApk.isFile || tmpApk.length() == 0L) {
                throw IllegalStateException("لم يتم العثور على ملف APK داخل حزمة البناء")
            }

            val finalName = safeFileName(
                if (preferredName.isNotBlank()) preferredName else entryFileName
            )

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, finalName)
                    put(MediaStore.Downloads.MIME_TYPE, APK_MIME)
                    put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val resolver = context.contentResolver
                val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                    ?: throw IllegalStateException("تعذر حفظ الملف في مجلد التنزيلات")
                try {
                    resolver.openOutputStream(uri)?.use { out ->
                        FileInputStream(tmpApk).use { inp ->
                            inp.copyTo(out, 64 * 1024)
                        }
                    } ?: throw IllegalStateException("تعذر فتح مجلد التنزيلات للكتابة")
                    val done = ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }
                    resolver.update(uri, done, null, null)
                } catch (t: Throwable) {
                    resolver.delete(uri, null, null)
                    throw t
                }
                return mapOf(
                    "uri" to uri.toString(),
                    "fileName" to finalName,
                    "displayPath" to "Downloads/$finalName",
                )
            } else {
                @Suppress("DEPRECATION")
                val publicDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                val targetDir = if (publicDir != null && (publicDir.exists() || publicDir.mkdirs()) && publicDir.canWrite()) {
                    publicDir
                } else {
                    context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: context.filesDir
                }
                targetDir.mkdirs()
                val outFile = File(targetDir, finalName)
                FileInputStream(tmpApk).use { inp ->
                    FileOutputStream(outFile).use { out ->
                        inp.copyTo(out, 64 * 1024)
                    }
                }
                return mapOf(
                    "uri" to Uri.fromFile(outFile).toString(),
                    "fileName" to finalName,
                    "displayPath" to outFile.absolutePath,
                )
            }
        } finally {
            tmpApk.delete()
        }
    }

    fun share(context: Context, uriStr: String): Boolean {
        if (uriStr.isBlank()) return false
        return try {
            val uri = Uri.parse(uriStr)
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = APK_MIME
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(intent, "مشاركة / فتح ملف APK").apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(chooser)
            true
        } catch (_: Throwable) {
            false
        }
    }
}
