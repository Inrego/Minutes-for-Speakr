package com.inrego.speakr_saf

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import java.io.File
import java.io.FileNotFoundException

/**
 * Minimal read-only provider that hands files in `<cache>/speakr_share/` to
 * the app picked in the share sheet.
 *
 * Hand-rolled instead of `androidx.core.content.FileProvider` so the plugin
 * keeps zero external dependencies (androidx.core is not otherwise declared
 * anywhere in the app's Android build). It only serves the share directory,
 * read-only, and only to apps the share intent grants a URI permission to
 * (`exported=false`, `grantUriPermissions=true` in the manifest).
 */
class SpeakrShareProvider : ContentProvider() {

    companion object {
        const val SHARE_DIR = "speakr_share"

        fun authority(context: Context) = "${context.packageName}.speakr_saf.share"

        fun shareRoot(context: Context) = File(context.cacheDir, SHARE_DIR)

        /**
         * Whether [file] lies strictly below [root] once both are made
         * canonical. Not `relativeToOrNull`, which returns a `../` path
         * rather than null for files outside the base.
         */
        fun isInside(file: File, root: File): Boolean {
            val r = root.canonicalFile.path
            return file.canonicalFile.path.startsWith(r + File.separator)
        }

        /** content:// URI for [file], which must live under [shareRoot]. */
        fun uriFor(context: Context, file: File): Uri {
            val root = shareRoot(context).canonicalFile
            val canonical = file.canonicalFile
            if (!isInside(canonical, root)) {
                throw IllegalArgumentException("$file is outside the share directory")
            }
            val relative = canonical.relativeTo(root)
            val builder = Uri.Builder().scheme("content").authority(authority(context))
            relative.invariantSeparatorsPath.split('/').forEach { builder.appendPath(it) }
            return builder.build()
        }

        fun mimeTypeFor(name: String): String {
            val ext = name.substringAfterLast('.', "").lowercase()
            return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                ?: "application/octet-stream"
        }
    }

    override fun onCreate(): Boolean = true

    private fun fileFor(uri: Uri): File {
        val ctx = context ?: throw FileNotFoundException("No context")
        val root = shareRoot(ctx).canonicalFile
        val file = File(root, uri.pathSegments.joinToString(File.separator)).canonicalFile
        // Reject anything that escapes the share root (e.g. "..").
        if (!isInside(file, root)) {
            throw FileNotFoundException("Not shareable: $uri")
        }
        if (!file.isFile) throw FileNotFoundException("Missing: $uri")
        return file
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw SecurityException("Read-only provider")
        return ParcelFileDescriptor.open(fileFor(uri), ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor {
        val file = fileFor(uri)
        val cols = projection?.filter {
            it == OpenableColumns.DISPLAY_NAME || it == OpenableColumns.SIZE
        }?.toTypedArray() ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        val row = cols.map {
            if (it == OpenableColumns.DISPLAY_NAME) file.name else file.length()
        }.toTypedArray()
        return MatrixCursor(cols, 1).apply { addRow(row) }
    }

    override fun getType(uri: Uri): String = mimeTypeFor(uri.lastPathSegment ?: "")

    override fun insert(uri: Uri, values: ContentValues?): Uri? =
        throw UnsupportedOperationException("Read-only provider")

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("Read-only provider")

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException("Read-only provider")
}
