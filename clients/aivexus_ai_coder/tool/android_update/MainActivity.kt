package dev.aivexus.aivexus_ai_coder

import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

// Restricted custom inspection adapter derived from the first-party AIVEXUS
// Android updater profile (Library 638ce3b75d81887f6ae671d0953496f2cc2598bc).
// NOT a compatible implementation of the original full AndroidIntentHandler.
// Installation remains deliberately held pending an immutable OS staging and
// consent/lifecycle implementation qualified on real Android.
class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val appId = "dev.aivexus.aivexus_ai_coder"
    private val maxBytes = 256L * 1024L * 1024L
    private val maxBuild = 2100000000L
    private val versionPattern = Regex("[0-9]{1,4}\\.[0-9]{1,4}\\.[0-9]{1,4}(-beta\\.[0-9]{1,4})?")
    private val admission = VerificationAdmission()
    private data class Proof(val path: String, val values: Map<String, Any>, val nonce: String)
    private var pendingProof: Proof? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "dev.aivexus.aivexus_ai_coder/update")
            .setMethodCallHandler { call, result ->
                // No exported receiver, service, URI grant, installer intent
                // or default trusted certificate is enabled by this adapter.
                try {
                    when (call.method) {
                        "stagingRoot" -> result.success(stagingRoot().path)
                        "getInstallDiagnostics" -> result.success(identity(installed()))
                        "verifyApk" -> {
                            pendingProof = null
                            // Admit at most one expensive archive/hash job,
                            // including its UI completion. A busy request revokes
                            // the older proof but cannot enqueue more work.
                            val request = admission.begin()
                            if (request == null) {
                                result.success(null)
                                return@setMethodCallHandler
                            }
                            try {
                                val path = requireNotNull(call.argument<String>("apkPath"))
                                worker.execute {
                                    val proof = runCatching {
                                        val file = privateCandidate(path)
                                        val identity = inspect(file) ?: error("No candidate identity")
                                        Proof(file.path, identity, UUID.randomUUID().toString())
                                    }.getOrNull()
                                    runOnUiThread {
                                        if (!admission.finish(request) || isFinishing || isDestroyed) {
                                            result.success(null)
                                        } else {
                                            pendingProof = proof
                                            result.success(if (proof == null) null else proof.values + ("nonce" to proof.nonce))
                                        }
                                    }
                                }
                            } catch (error: Exception) {
                                // Malformed input or failed executor submission
                                // has not created a worker job; return its slot.
                                admission.finish(request)
                                throw error
                            }
                        }
                        "openApkInstaller" -> {
                            // Consume once before checking arguments, including
                            // a denied/malformed request. No replay or URI grant.
                            val proof = pendingProof
                            pendingProof = null
                            admission.invalidate()
                            val matched = proof != null &&
                                call.argument<String>("nonce") == proof.nonce &&
                                call.argument<String>("apkPath") == proof.path &&
                                call.argument<String>("signerSha256") == proof.values["signatureSha256"] &&
                                call.argument<String>("fileSha256") == proof.values["fileSha256"] &&
                                call.argument<String>("versionName") == proof.values["versionName"] &&
                                call.argument<Number>("versionCode")?.toLong() == proof.values["versionCode"] &&
                                call.argument<String>("predecessorVersionName") == proof.values["predecessorVersionName"] &&
                                call.argument<Number>("predecessorVersionCode")?.toLong() == proof.values["predecessorVersionCode"] &&
                                call.argument<String>("predecessorSignerSha256") == proof.values["predecessorSignerSha256"]
                            if (!matched || proof == null) {
                                result.success(false)
                                return@setMethodCallHandler
                            }
                            val fresh = identity(installed())
                            if (fresh == null ||
                                fresh["versionName"] != proof.values["predecessorVersionName"] ||
                                fresh["versionCode"] != proof.values["predecessorVersionCode"] ||
                                fresh["signatureSha256"] != proof.values["predecessorSignerSha256"]) {
                                result.success(false)
                                return@setMethodCallHandler
                            }
                            // HOLD: a FileProvider grant after hash verification
                            // is not immutable OS staging. Do not start an
                            // installer or claim success until the native
                            // PackageInstaller lifecycle is qualified.
                            result.success(false)
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.success(null)
                }
            }
    }

    private fun stagingRoot(): File {
        val root = File(cacheDir.canonicalFile, "aivexus-coder-updates")
        if (!root.isDirectory) require(root.mkdir())
        require(root.canonicalFile == root && root.isDirectory)
        return root
    }

    private fun privateCandidate(path: String): File {
        val file = File(path).absoluteFile
        val root = stagingRoot()
        require(file == file.canonicalFile && file.name == "app-release.apk" &&
            file.parentFile?.parentFile == root &&
            file.parentFile?.name?.startsWith("public-candidate-") == true &&
            file.isFile && file.canRead() && file.length() in 1L..maxBytes)
        return file
    }

    @Suppress("DEPRECATION")
    private fun flags() = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES

    @Suppress("DEPRECATION")
    private fun installed() = packageManager.getPackageInfo(packageName, flags())

    @Suppress("DEPRECATION")
    private fun identity(info: PackageInfo): Map<String, Any>? {
        if (info.packageName != appId || packageName != appId) return null
        val versionName = info.versionName ?: return null
        if (!versionPattern.matches(versionName)) return null
        val build = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
        if (build !in 1L..maxBuild) return null
        val signers = if (Build.VERSION.SDK_INT >= 28) info.signingInfo?.apkContentsSigners else info.signatures
        val signer = signers?.singleOrNull() ?: return null
        return mapOf("packageName" to appId, "versionName" to versionName, "versionCode" to build,
            "signatureSha256" to hex(MessageDigest.getInstance("SHA-256").digest(signer.toByteArray())))
    }

    @Suppress("DEPRECATION")
    private fun inspect(file: File): Map<String, Any>? {
        val current = identity(installed()) ?: return null
        val info = packageManager.getPackageArchiveInfo(file.path, flags()) ?: return null
        if (!info.splitNames.isNullOrEmpty()) return null
        val proof = identity(info) ?: return null
        if (proof["signatureSha256"] != current["signatureSha256"] ||
            (proof["versionCode"] as Long) <= (current["versionCode"] as Long)) return null
        return proof + mapOf("fileSha256" to digest(file), "sizeBytes" to file.length(),
            "valid" to true, "hasSplitConfig" to false,
            "predecessorVersionName" to requireNotNull(current["versionName"]),
            "predecessorVersionCode" to requireNotNull(current["versionCode"]),
            "predecessorSignerSha256" to requireNotNull(current["signatureSha256"]))
    }

    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
    private fun digest(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        var count = 0L
        file.inputStream().use { stream ->
            val buf = ByteArray(32768)
            while (true) {
                val n = stream.read(buf)
                if (n <= 0) break
                count += n
                require(count <= maxBytes)
                md.update(buf, 0, n)
            }
        }
        require(count == file.length())
        return hex(md.digest())
    }

    override fun onDestroy() {
        pendingProof = null
        admission.close()
        worker.shutdown()
        super.onDestroy()
    }
}
