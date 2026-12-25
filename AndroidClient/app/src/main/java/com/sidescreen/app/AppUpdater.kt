package com.sidescreen.app

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.SystemClock
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.FileProvider
import androidx.lifecycle.lifecycleScope
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

private const val RELEASES_URL = "https://github.com/wanggc1724-spec/opensidepad/releases/latest"
private const val DOWNLOAD_URL = "$RELEASES_URL/download/"
private const val CHECK_INTERVAL_MS = 24 * 60 * 60 * 1000L

private fun updDiag(msg: String) = DiagLog.log("UP", msg)

/** The APK of the latest release, as its SHA256SUMS.txt lists it. */
data class ApkRelease(
    val version: String,
    val sha256: String,
) {
    val fileName get() = "OpenSidePad-$version-android.apk"

    fun isNewerThan(installed: String): Boolean {
        val new = numbers(version)
        val old = numbers(installed)
        for (i in 0 until maxOf(new.size, old.size)) {
            val difference = new.getOrElse(i) { 0 } - old.getOrElse(i) { 0 }
            if (difference != 0) return difference > 0
        }
        return false
    }

    companion object {
        private val LINE = Regex("""([0-9a-f]{64}) [ *]OpenSidePad-(\d+(?:\.\d+)*)-android\.apk""")

        fun parse(sums: String): ApkRelease? =
            sums.lineSequence().firstNotNullOfOrNull { LINE.matchEntire(it.trim()) }?.let {
                ApkRelease(version = it.groupValues[2], sha256 = it.groupValues[1])
            }

        private fun numbers(version: String) = version.substringBefore('-').split('.').map { it.toIntOrNull() ?: 0 }
    }
}

/**
 * Offers the APK of the latest GitHub release when it is newer than this app. Nothing is
 * downloaded before the user agrees, and Android asks once more before installing; it also
 * refuses an APK that isn't signed with the same key. The .debug build never checks: a
 * release would install next to it, not over it.
 */
class AppUpdater(
    private val activity: AppCompatActivity,
    private val isIdle: () -> Boolean,
) {
    private var lastCheck: Long? = null

    /** Call when the app is idle (not streaming), typically from onResume. */
    fun checkForUpdate() {
        val now = SystemClock.elapsedRealtime()
        val checkedRecently = lastCheck?.let { now - it < CHECK_INTERVAL_MS } ?: false
        if (activity.packageName.endsWith(".debug") || checkedRecently) return
        lastCheck = now
        activity.lifecycleScope.launch {
            try {
                val sums =
                    withContext(Dispatchers.IO) {
                        open("SHA256SUMS.txt").inputStream.use { it.reader().readText() }
                    }
                val release = ApkRelease.parse(sums)
                val installed = activity.packageManager.getPackageInfo(activity.packageName, 0).versionName.orEmpty()
                updDiag("Installed $installed, latest ${release?.version}")
                if (release == null || !release.isNewerThan(installed)) return@launch
                // A stream may have started meanwhile: ask on the next idle resume.
                if (isIdle()) offer(release) else lastCheck = null
            } catch (e: IOException) {
                updDiag("Update check failed: $e")
                lastCheck = null
            }
        }
    }

    private fun offer(release: ApkRelease) {
        MaterialAlertDialogBuilder(activity)
            .setTitle("OpenSidePad ${release.version} is available")
            .setMessage(
                "It downloads from GitHub, then Android asks you to install it. " +
                    "Your settings and pairings stay.",
            )
            .setPositiveButton("Update") { _, _ -> update(release) }
            .setNegativeButton("Later", null)
            .show()
    }

    private fun update(release: ApkRelease) {
        val dialog =
            MaterialAlertDialogBuilder(activity)
                .setTitle("Downloading OpenSidePad ${release.version}")
                .setMessage("0%")
                .setNegativeButton("Cancel", null)
                .setCancelable(false)
                .show()
        val job =
            activity.lifecycleScope.launch {
                try {
                    install(download(release, dialog))
                } catch (e: IOException) {
                    failed(e)
                } catch (e: ActivityNotFoundException) {
                    failed(e)
                } finally {
                    dialog.dismiss()
                }
            }
        dialog.setOnDismissListener { job.cancel() }
    }

    private suspend fun download(
        release: ApkRelease,
        dialog: AlertDialog,
    ): File =
        withContext(Dispatchers.IO) {
            val folder = File(activity.cacheDir, "updates")
            folder.deleteRecursively()
            folder.mkdirs()
            val apk = File(folder, release.fileName)
            val connection = open(release.fileName)
            val size = connection.contentLengthLong
            val digest = MessageDigest.getInstance("SHA-256")
            var done = 0L
            var shown = 0L
            connection.inputStream.use { input ->
                apk.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        output.write(buffer, 0, count)
                        digest.update(buffer, 0, count)
                        done += count
                        val percent = if (size > 0) done * 100 / size else 0
                        if (percent != shown) {
                            shown = percent
                            activity.runOnUiThread { dialog.setMessage("$percent%") }
                        }
                    }
                }
            }
            val sha256 = digest.digest().joinToString("") { "%02x".format(it) }
            if (sha256 != release.sha256) {
                apk.delete()
                throw IOException("The download is damaged")
            }
            apk
        }

    private fun install(apk: File) {
        updDiag("Installing ${apk.name}")
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", apk)
        activity.startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
        )
    }

    private fun failed(e: Exception) {
        updDiag("Update failed: $e")
        MaterialAlertDialogBuilder(activity)
            .setTitle("Update failed")
            .setMessage("${e.message}\n\nYou can also download it in the browser.")
            .setPositiveButton("Open page") { _, _ ->
                try {
                    activity.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(RELEASES_URL)))
                } catch (e: ActivityNotFoundException) {
                    updDiag("No browser: $e")
                }
            }.setNegativeButton("Close", null)
            .show()
    }

    private fun open(file: String): HttpURLConnection {
        val connection = URL(DOWNLOAD_URL + file).openConnection() as HttpURLConnection
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        val status = connection.responseCode
        if (status != HttpURLConnection.HTTP_OK) throw IOException("GitHub answered $status")
        return connection
    }
}
