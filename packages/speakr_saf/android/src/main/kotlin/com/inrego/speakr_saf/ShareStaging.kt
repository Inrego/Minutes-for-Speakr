package com.inrego.speakr_saf

import java.io.File
import java.io.IOException
import java.util.UUID

/**
 * Staging area layout for "Save as…" on Android: every export gets its own
 * `<root>/<random id>/` folder, so two exports in quick succession never
 * touch each other's file. Old exports are only removed once they are
 * [MAX_AGE_MS] old, because the receiving app may read the file lazily long
 * after the share sheet closed.
 *
 * Plain java.io only (no Android types), so it can be exercised on a JVM.
 */
object ShareStaging {
    /** How long a staged export stays readable before it may be pruned. */
    const val MAX_AGE_MS = 60L * 60L * 1000L

    /**
     * Removes stale exports from [root], then creates and returns a fresh,
     * empty, uniquely named folder for one new export.
     */
    fun newExportDir(root: File, nowMs: Long = System.currentTimeMillis()): File {
        pruneStale(root, nowMs)
        if (!root.isDirectory && !root.mkdirs() && !root.isDirectory) {
            throw IOException("Could not create $root")
        }
        repeat(3) {
            val dir = File(root, UUID.randomUUID().toString())
            if (dir.mkdir()) return dir
        }
        throw IOException("Could not create an export folder in $root")
    }

    /**
     * Deletes entries of [root] whose newest modification is at least
     * [maxAgeMs] before [nowMs]. A folder counts as fresh while anything
     * inside it is fresh, so a slow download into it is never cut short.
     */
    fun pruneStale(root: File, nowMs: Long, maxAgeMs: Long = MAX_AGE_MS) {
        val entries = root.listFiles() ?: return
        for (entry in entries) {
            if (nowMs - newestModification(entry) >= maxAgeMs) {
                entry.deleteRecursively()
            }
        }
    }

    private fun newestModification(file: File): Long =
        file.walkTopDown().maxOfOrNull { it.lastModified() } ?: 0L
}
