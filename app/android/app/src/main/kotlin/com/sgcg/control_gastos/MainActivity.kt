package com.sgcg.control_gastos

import android.net.Uri
import android.content.Intent
import android.provider.OpenableColumns
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.text.PDFTextStripper
import java.io.File

class MainActivity : FlutterActivity() {
    private val channelName = "com.sgcg.control_gastos/receipt_ocr"
    private val recognizer by lazy {
        TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
    }
    private val shareChannelName = "com.sgcg.control_gastos/shared_files"
    private var pendingSharedFiles: List<Map<String, String>> = emptyList()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        PDFBoxResourceLoader.init(applicationContext)
        pendingSharedFiles = copySharedFiles(intent)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                if (call.method == "extractPdfText") {
                    val pdfPath = call.argument<String>("path")
                    if (pdfPath.isNullOrBlank() || !File(pdfPath).isFile) {
                        result.error("PDF_NOT_FOUND", "No se encontró el PDF.", null)
                    } else {
                        Thread {
                            try {
                                val text = PDDocument.load(File(pdfPath)).use { document ->
                                    if (document.numberOfPages > 10) {
                                        throw IllegalArgumentException("El PDF supera las 10 páginas.")
                                    }
                                    PDFTextStripper().getText(document)
                                }
                                runOnUiThread { result.success(text) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error("PDF_TEXT_FAILED", "No se pudo extraer el texto interno del PDF.", error.message)
                                }
                            }
                        }.start()
                    }
                    return@setMethodCallHandler
                }
                if (call.method != "recognizeImage") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }

                val imagePath = call.argument<String>("path")
                if (imagePath.isNullOrBlank() || !File(imagePath).isFile) {
                    result.error("IMAGE_NOT_FOUND", "No se encontró la imagen.", null)
                    return@setMethodCallHandler
                }

                try {
                    val image = InputImage.fromFilePath(this, Uri.fromFile(File(imagePath)))
                    recognizer.process(image)
                        .addOnSuccessListener { text -> result.success(text.text) }
                        .addOnFailureListener { error ->
                            result.error("OCR_FAILED", "No se pudo leer la imagen.", error.message)
                        }
                } catch (error: Exception) {
                    result.error("OCR_FAILED", "No se pudo abrir la imagen.", error.message)
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, shareChannelName)
            .setMethodCallHandler { call, result ->
                if (call.method == "takePendingFiles") {
                    result.success(pendingSharedFiles)
                    pendingSharedFiles = emptyList()
                } else {
                    result.notImplemented()
                }
            }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        pendingSharedFiles = copySharedFiles(intent)
    }

    private fun copySharedFiles(source: Intent?): List<Map<String, String>> {
        if (source == null) return emptyList()
        val uris = when (source.action) {
            Intent.ACTION_SEND -> listOfNotNull(
                if (android.os.Build.VERSION.SDK_INT >= 33) {
                    source.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    (source.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri)
                }
            )
            Intent.ACTION_SEND_MULTIPLE -> {
                @Suppress("DEPRECATION")
                source.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.toList().orEmpty()
            }
            else -> emptyList()
        }
        return uris.take(10).mapNotNull { uri ->
            try {
                val displayName = contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                    val column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (column >= 0 && cursor.moveToFirst()) cursor.getString(column) else null
                } ?: "comprobante"
                val safeName = displayName.substringAfterLast('/').replace(Regex("[^A-Za-z0-9._-]"), "_")
                val destination = File(cacheDir, "shared_${System.currentTimeMillis()}_$safeName")
                contentResolver.openInputStream(uri)?.use { input ->
                    destination.outputStream().use { output ->
                        val buffer = ByteArray(8192)
                        var total = 0L
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            total += count
                            if (total > 25L * 1024 * 1024) throw IllegalArgumentException("File too large")
                            output.write(buffer, 0, count)
                        }
                    }
                } ?: return@mapNotNull null
                mapOf("path" to destination.absolutePath, "name" to safeName)
            } catch (_: Exception) {
                null
            }
        }
    }

    override fun onDestroy() {
        recognizer.close()
        super.onDestroy()
    }
}
