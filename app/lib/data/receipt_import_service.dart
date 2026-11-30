import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

class ReceiptImportService {
  static const maxArchiveBytes = 25 * 1024 * 1024;
  static const maxExpandedBytes = 50 * 1024 * 1024;
  static const maxDocuments = 10;

  Future<List<XFile>> expand(XFile input) async {
    if (!input.name.toLowerCase().endsWith('.zip')) return [input];
    final archiveBytes = await File(input.path).readAsBytes();
    if (archiveBytes.length > maxArchiveBytes) {
      throw const ReceiptImportException('El ZIP supera el límite de 25 MB.');
    }
    try {
      final archive = ZipDecoder().decodeBytes(archiveBytes, verify: true);
      final allFiles = archive.files.where((file) => file.isFile).toList();
      if (allFiles.length > maxDocuments ||
          allFiles.any(
            (file) => path.extension(file.name).toLowerCase() == '.zip',
          ) ||
          allFiles.fold<int>(0, (sum, file) => sum + file.size) >
              maxExpandedBytes) {
        throw const ReceiptImportException(
          'El ZIP debe tener máximo 10 archivos, 50 MB descomprimidos y no contener otros ZIP.',
        );
      }
      final candidates = archive.files.where((file) {
        final extension = path.extension(file.name).toLowerCase();
        return file.isFile &&
            ['.pdf', '.jpg', '.jpeg', '.png'].contains(extension);
      }).toList();
      if (candidates.isEmpty || candidates.length > maxDocuments) {
        throw const ReceiptImportException(
          'El ZIP debe contener entre 1 y 10 fotos o PDF.',
        );
      }
      var expandedBytes = 0;
      for (final entry in candidates) {
        if (entry.name.split('/').contains('..') ||
            entry.size <= 0 ||
            entry.size > 15 * 1024 * 1024) {
          throw const ReceiptImportException(
            'El ZIP contiene un archivo no permitido o demasiado grande.',
          );
        }
        expandedBytes += entry.size;
        if (expandedBytes > maxExpandedBytes) {
          throw const ReceiptImportException(
            'El contenido del ZIP supera el límite de 50 MB.',
          );
        }
      }
      final directory = await getTemporaryDirectory();
      final extracted = <XFile>[];
      for (var index = 0; index < candidates.length; index++) {
        final entry = candidates[index];
        final safeName = path
            .basename(entry.name)
            .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        final file = File(
          path.join(
            directory.path,
            'sgcg_import_${DateTime.now().microsecondsSinceEpoch}_${index}_$safeName',
          ),
        );
        await file.writeAsBytes(entry.content as List<int>, flush: true);
        extracted.add(XFile(file.path, name: safeName));
      }
      return extracted;
    } on ReceiptImportException {
      rethrow;
    } catch (_) {
      throw const ReceiptImportException(
        'No se pudo abrir el ZIP. Puede estar dañado o protegido con contraseña.',
      );
    }
  }
}

class ReceiptImportException implements Exception {
  const ReceiptImportException(this.message);
  final String message;
}
