package dev.linwood.lw_file_system

import android.content.ContentResolver
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.provider.DocumentsContract
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import kotlin.test.Test
import kotlin.test.assertContentEquals
import org.mockito.MockedStatic
import org.mockito.Mockito.*

class LwFileSystemPluginTest {
    private val plugin = LwFileSystemPlugin()
    private val resolver = mock(ContentResolver::class.java)
    private val root = mock(Uri::class.java)
    private val folder = mock(Uri::class.java)
    private val source = mock(Uri::class.java)
    private val target = mock(Uri::class.java)
    private val result = mock(MethodChannel.Result::class.java)
    private val rootNames = mutableListOf("Lecture", "Math")
    private val folderNames = mutableListOf<String>()
    private val sourceChildren = mock(Uri::class.java)
    private lateinit var docs: MockedStatic<DocumentsContract>

    private fun listChildren(uri: Uri, names: List<String>, onClose: () -> Unit = {}) {
        `when`(resolver.query(eq(uri), any(), isNull(), isNull(), isNull())).thenAnswer {
            val cursor = mock(Cursor::class.java)
            var row = -1
            `when`(cursor.moveToNext()).thenAnswer { ++row < names.size }
            `when`(cursor.getString(1)).thenAnswer { names[row] }
            `when`(cursor.getString(0)).thenAnswer { names[row] }
            doAnswer { onClose(); null }.`when`(cursor).close()
            cursor
        }
    }

    private fun metadata(uri: Uri, mime: String) {
        val cursor = mock(Cursor::class.java)
        `when`(cursor.moveToFirst()).thenReturn(true)
        `when`(cursor.getString(0)).thenReturn(mime)
        `when`(resolver.query(eq(uri), any(), isNull(), isNull(), isNull())).thenReturn(cursor)
    }

    private fun withProvider(test: () -> Unit) {
        val binding = mock(FlutterPlugin.FlutterPluginBinding::class.java)
        val context = mock(Context::class.java)
        val messenger = mock(BinaryMessenger::class.java)
        `when`(binding.applicationContext).thenReturn(context)
        `when`(binding.binaryMessenger).thenReturn(messenger)
        `when`(context.contentResolver).thenReturn(resolver)
        plugin.onAttachedToEngine(binding)
        val rootChildren = mock(Uri::class.java)
        val folderChildren = mock(Uri::class.java)
        listChildren(rootChildren, rootNames)
        listChildren(folderChildren, folderNames)
        metadata(folder, DocumentsContract.Document.MIME_TYPE_DIR)
        metadata(source, "application/octet-stream")
        metadata(target, "application/octet-stream")

        mockStatic(Uri::class.java).use { uris ->
            uris.`when`<Uri> { Uri.parse("content://tree") }.thenReturn(root)
            mockStatic(DocumentsContract::class.java).use {
                docs = it
                docs.`when`<String> { DocumentsContract.getTreeDocumentId(root) }.thenReturn("root")
                docs.`when`<String> { DocumentsContract.getDocumentId(root) }.thenReturn("root")
                docs.`when`<String> { DocumentsContract.getDocumentId(folder) }.thenReturn("Math")
                docs.`when`<String> { DocumentsContract.getDocumentId(source) }.thenReturn("Lecture")
                docs.`when`<String> { DocumentsContract.getDocumentId(target) }.thenReturn("Math/Lecture")
                docs.`when`<Uri> { DocumentsContract.buildDocumentUriUsingTree(root, "root") }.thenReturn(root)
                docs.`when`<Uri> { DocumentsContract.buildDocumentUriUsingTree(root, "Math") }.thenReturn(folder)
                docs.`when`<Uri> { DocumentsContract.buildDocumentUriUsingTree(root, "Lecture") }.thenReturn(source)
                docs.`when`<Uri> { DocumentsContract.buildDocumentUriUsingTree(folder, "Lecture") }.thenReturn(target)
                docs.`when`<Uri> {
                    DocumentsContract.buildChildDocumentsUriUsingTree(root, "root")
                }.thenReturn(rootChildren)
                docs.`when`<Uri> {
                    DocumentsContract.buildChildDocumentsUriUsingTree(folder, "Math")
                }.thenReturn(folderChildren)
                docs.`when`<Uri> {
                    DocumentsContract.buildChildDocumentsUriUsingTree(source, "Lecture")
                }.thenReturn(sourceChildren)
                test()
            }
        }
    }

    private fun move(destination: String = "Math/Lecture") {
        plugin.onMethodCall(MethodCall("safMoveAsset", mapOf(
            "rootUri" to "content://tree", "path" to "Lecture", "newPath" to destination
        )), result)
    }

    @Test
    fun moveRefusesExistingDestinationBeforeMutatingEitherDocument() = withProvider {
        folderNames.add("Lecture")
        move()
        docs.verify({ DocumentsContract.deleteDocument(resolver, target) }, never())
        docs.verify({ DocumentsContract.moveDocument(resolver, source, root, folder) }, never())
        verify(result).error("saf_error", "Destination already exists: Math/Lecture", null)
    }

    @Test
    fun failedDirectoryListingDoesNotDeleteSource() = withProvider {
        val directory = DocumentsContract.Document.MIME_TYPE_DIR
        metadata(source, directory)
        metadata(target, directory)
        docs.`when`<Uri> {
            DocumentsContract.createDocument(resolver, folder, directory, "Lecture")
        }.thenAnswer { folderNames.add("Lecture"); target }
        // A provider returning no cursor did not confirm an empty directory.
        move()
        docs.verify({ DocumentsContract.deleteDocument(resolver, source) }, never())
        verify(result).error(eq("saf_error"), anyString(), isNull())
    }

    @Test
    fun cannotMoveDirectoryInsideItself() = withProvider {
        metadata(source, DocumentsContract.Document.MIME_TYPE_DIR)
        listChildren(sourceChildren, emptyList())
        move("Lecture/Sub/Lecture")
        docs.verify({ DocumentsContract.createDocument(resolver, source,
            DocumentsContract.Document.MIME_TYPE_DIR, "Sub") }, never())
        verify(result).error(eq("saf_error"), anyString(), isNull())
    }

    @Test
    fun destinationAppearingDuringFallbackIsNotOverwritten() = withProvider {
        docs.`when`<Uri> {
            DocumentsContract.moveDocument(resolver, source, root, folder)
        }.thenAnswer { folderNames.add("Lecture"); null }
        `when`(resolver.openInputStream(source)).thenReturn(byteArrayOf(1).inputStream())
        move()
        verify(resolver, never()).openOutputStream(target, "wt")
        docs.verify({ DocumentsContract.deleteDocument(resolver, source) }, never())
        verify(result).error(eq("saf_error"), anyString(), isNull())
    }

    @Test
    fun destinationDirectoryAppearingDuringFallbackIsNotMerged() = withProvider {
        val directory = DocumentsContract.Document.MIME_TYPE_DIR
        metadata(source, directory)
        metadata(target, directory)
        listChildren(sourceChildren, emptyList())
        docs.`when`<Uri> {
            DocumentsContract.moveDocument(resolver, source, root, folder)
        }.thenAnswer { folderNames.add("Lecture"); null }
        move()
        verify(result).error("saf_error", "Destination already exists: Math/Lecture", null)
        docs.verify({ DocumentsContract.deleteDocument(resolver, source) }, never())
    }

    @Test
    fun directoryGainingANoteDuringFallbackIsNotDeleted() = withProvider {
        val directory = DocumentsContract.Document.MIME_TYPE_DIR
        metadata(source, directory)
        metadata(target, directory)
        val children = mutableListOf<String>()
        listChildren(sourceChildren, children) { children.add("Not copied") }
        docs.`when`<Uri> {
            DocumentsContract.createDocument(resolver, folder, directory, "Lecture")
        }.thenAnswer { folderNames.add("Lecture"); target }
        move()
        docs.verify({ DocumentsContract.deleteDocument(resolver, source) }, never())
        verify(result).error(eq("saf_error"), anyString(), isNull())
    }

    @Test
    fun destinationReplacedAfterCopyRetainsSource() = withProvider {
        val created = mock(Uri::class.java)
        metadata(created, "application/octet-stream")
        `when`(resolver.openInputStream(source)).thenReturn(byteArrayOf(1).inputStream())
        `when`(resolver.openOutputStream(created, "wt")).thenReturn(ByteArrayOutputStream())
        docs.`when`<Uri> {
            DocumentsContract.createDocument(resolver, folder, "application/octet-stream", "Lecture")
        }.thenAnswer { folderNames.add("Lecture"); created }
        move()
        docs.verify({ DocumentsContract.deleteDocument(resolver, source) }, never())
        verify(result).error(eq("saf_error"), anyString(), isNull())
    }

    @Test
    fun emptyDirectoryCanMoveByFallback() = withProvider {
        val directory = DocumentsContract.Document.MIME_TYPE_DIR
        metadata(source, directory)
        metadata(target, directory)
        listChildren(sourceChildren, emptyList())
        docs.`when`<Uri> {
            DocumentsContract.createDocument(resolver, folder, directory, "Lecture")
        }.thenAnswer { folderNames.add("Lecture"); target }
        docs.`when`<Boolean> { DocumentsContract.deleteDocument(resolver, source) }.thenReturn(true)
        move()
        verify(result).success(true)
    }

    @Test
    fun fallbackDeletesSourceOnlyAfterTargetIsAvailable() = withProvider {
        val data = byteArrayOf(1, 2, 3)
        val output = ByteArrayOutputStream()
        `when`(resolver.openInputStream(source)).thenReturn(data.inputStream())
        `when`(resolver.openOutputStream(target, "wt")).thenReturn(output)
        docs.`when`<Uri> {
            DocumentsContract.createDocument(resolver, folder, "application/octet-stream", "Lecture")
        }.thenAnswer { folderNames.add("Lecture"); target }
        docs.`when`<Boolean> { DocumentsContract.deleteDocument(resolver, source) }.thenAnswer {
            assertContentEquals(data, output.toByteArray())
            true
        }
        move()
        docs.verify { DocumentsContract.deleteDocument(resolver, source) }
        verify(result).success(true)
    }

    @Test
    fun successfulNativeMoveDoesNotCopyOrDelete() = withProvider {
        metadata(target, "Lecture")
        docs.`when`<Uri> {
            DocumentsContract.moveDocument(resolver, source, root, folder)
        }.thenReturn(target)
        move()
        verify(result).success(true)
        verify(resolver, never()).openInputStream(source)
        docs.verify({ DocumentsContract.deleteDocument(resolver, source) }, never())
    }

    @Test
    fun unresolvedDestinationRetainsSourceAfterCopy() = withProvider {
        `when`(resolver.openInputStream(source)).thenReturn(byteArrayOf(1).inputStream())
        `when`(resolver.openOutputStream(target, "wt")).thenReturn(ByteArrayOutputStream())
        docs.`when`<Uri> {
            DocumentsContract.createDocument(resolver, folder, "application/octet-stream", "Lecture")
        }.thenReturn(target)
        move()
        verify(resolver).openOutputStream(target, "wt")
        docs.verify({ DocumentsContract.deleteDocument(resolver, source) }, never())
        verify(result).error(eq("saf_error"), anyString(), isNull())
    }
}
