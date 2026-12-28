package top.rayleighlin.meeting_summary

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.file.Files

class UpdateFileTest {
    @get:Rule val cache = TemporaryFolder()

    private val digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    @Test fun acceptsOnlyFilesMatchingTheSignedDigest() {
        val apk = File(cache.newFolder("meeting-summary-updates"), "MeetingSummary.apk")
        apk.writeText("abc")
        assertEquals(apk.canonicalFile, verifiedApkFile(cache.root, apk.path, digest))
        apk.appendText("!")
        assertThrows(IllegalArgumentException::class.java) {
            verifiedApkFile(cache.root, apk.path, digest)
        }
    }

    @Test fun rejectsFilesOutsideTheUpdateDirectoryAndIncompleteDownloads() {
        val directory = cache.newFolder("meeting-summary-updates")
        val outside = cache.newFile("other.apk").also { it.writeText("abc") }
        val partial = File(directory, "download.part").also { it.writeText("abc") }
        val link = File(directory, "link.apk")
        Files.createSymbolicLink(link.toPath(), outside.toPath())
        for (file in listOf(outside, File(directory, "../other.apk"), partial, link)) {
            assertThrows(IllegalArgumentException::class.java) {
                verifiedApkFile(cache.root, file.path, digest)
            }
        }
    }
}
