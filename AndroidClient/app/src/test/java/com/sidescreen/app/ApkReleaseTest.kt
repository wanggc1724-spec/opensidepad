package com.sidescreen.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ApkReleaseTest {
    private val hash = "aa68bc0f27c3a8c0203aa825c028342eb3000d5e8fe8029827601244f496190f"

    @Test
    fun findsTheApkAmongTheOtherFiles() {
        val sums = "${"0".repeat(64)}  OpenSidePad-1.4.1-mac-universal.dmg\n$hash  OpenSidePad-1.4.2-android.apk\n"
        assertEquals(ApkRelease("1.4.2", hash), ApkRelease.parse(sums))
        assertEquals("OpenSidePad-1.4.2-android.apk", ApkRelease.parse(sums)?.fileName)
    }

    @Test
    fun aReleaseWithoutAnApkIsNoUpdate() {
        assertNull(ApkRelease.parse("$hash  OpenSidePad-1.4.3-mac-universal.dmg"))
        assertNull(ApkRelease.parse("<html>Sign in to the Wi-Fi</html>"))
        assertNull(ApkRelease.parse("$hash  OpenSidePad-../../x-android.apk"))
    }

    @Test
    fun comparesVersionsByNumber() {
        assertTrue(ApkRelease("1.4.10", hash).isNewerThan("1.4.9"))
        assertTrue(ApkRelease("1.5", hash).isNewerThan("1.4.9"))
        assertFalse(ApkRelease("1.4.2", hash).isNewerThan("1.4.2"))
        assertFalse(ApkRelease("1.4.2", hash).isNewerThan("1.5.0"))
    }
}
