import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart';

import 'app_database.dart';

class ReceiptOcrSuggestion {
  const ReceiptOcrSuggestion({
    this.merchant,
    this.amountCents,
    this.subtotalCents,
    this.taxCents,
    this.currency,
    this.date,
    this.confidence,
    this.items = const [],
  });

  final String? merchant;
  final int? amountCents;
  final int? subtotalCents;
  final int? taxCents;
  final String? currency;
  final DateTime? date;
  final double? confidence;
  final List<ExpenseItemDraft> items;
}

class ReceiptOcrService {
  const ReceiptOcrService();

  static const maxFileBytes = 15 * 1024 * 1024;
  static const maxPdfPages = 10;
  static const _androidChannel = MethodChannel(
    'com.sgcg.control_gastos/receipt_ocr',
  );

  bool get isConfigured => Platform.isAndroid || _findRuntime() != null;

  Future<ReceiptOcrSuggestion> analyze(XFile file) async {
    final runtime = Platform.isAndroid ? null : _findRuntime();
    if (!Platform.isAndroid && runtime == null) {
      throw const ReceiptOcrException(
        'No se encontró el motor de lectura local. Reinstala la aplicación.',
      );
    }
    final size = await file.length();
    if (size == 0 || size > maxFileBytes) {
      throw const ReceiptOcrException(
        'El comprobante debe pesar entre 1 byte y 15 MB.',
      );
    }

    final extension = path.extension(file.name).toLowerCase();
    final text = switch (extension) {
      '.jpg' || '.jpeg' || '.png' => await _recognizeImage(runtime, file.path),
      '.pdf' => await _recognizePdf(runtime, file),
      _ => throw const ReceiptOcrException(
        'La lectura local acepta imágenes JPG, PNG y archivos PDF.',
      ),
    };
    final suggestion = _ReceiptParser.parse(text);
    if (suggestion.merchant == null &&
        suggestion.amountCents == null &&
        suggestion.date == null) {
      throw const ReceiptOcrException(
        'No se encontraron datos legibles. Puedes registrar el gasto manualmente.',
      );
    }
    return suggestion;
  }

  Future<String> _recognizeImage(_TesseractRuntime? runtime, String imagePath) {
    return _recognizePath(runtime, imagePath);
  }

  Future<String> _recognizePdf(_TesseractRuntime? runtime, XFile file) async {
    if (Platform.isAndroid) {
      try {
        final embeddedText = await _androidChannel
            .invokeMethod<String>('extractPdfText', {'path': file.path})
            .timeout(const Duration(seconds: 30));
        if (embeddedText != null && embeddedText.trim().length >= 20) {
          return embeddedText;
        }
      } on Exception {
        // Scanned PDFs have no text layer; continue with local image OCR.
      }
    }
    PdfDocument? document;
    final temporaryImages = <File>[];
    try {
      document = await PdfDocument.openFile(file.path);
      if (document.pagesCount > maxPdfPages) {
        throw const ReceiptOcrException(
          'Para la lectura automática, el PDF puede tener hasta 10 páginas.',
        );
      }
      final temporaryDirectory = await getTemporaryDirectory();
      final pageTexts = <String>[];
      for (
        var pageNumber = 1;
        pageNumber <= document.pagesCount;
        pageNumber++
      ) {
        final page = await document.getPage(pageNumber);
        try {
          final rendered = await page.render(
            width: page.width * 2,
            height: page.height * 2,
            format: PdfPageImageFormat.png,
          );
          if (rendered == null) {
            throw const ReceiptOcrException(
              'No se pudo convertir una página del PDF para su lectura.',
            );
          }
          final image = File(
            path.join(
              temporaryDirectory.path,
              'sgcg_ocr_${DateTime.now().microsecondsSinceEpoch}_$pageNumber.png',
            ),
          );
          await image.writeAsBytes(rendered.bytes, flush: true);
          temporaryImages.add(image);
          pageTexts.add(await _recognizePath(runtime, image.path));
        } finally {
          await page.close();
        }
      }
      return pageTexts.join('\n');
    } on ReceiptOcrException {
      rethrow;
    } catch (_) {
      throw const ReceiptOcrException(
        'No se pudo abrir el PDF. Prueba con una imagen clara del comprobante.',
      );
    } finally {
      await document?.close();
      for (final image in temporaryImages) {
        if (await image.exists()) await image.delete();
      }
    }
  }

  Future<String> _recognizePath(
    _TesseractRuntime? runtime,
    String imagePath,
  ) async {
    if (Platform.isAndroid) {
      try {
        final text = await _androidChannel
            .invokeMethod<String>('recognizeImage', {'path': imagePath})
            .timeout(const Duration(seconds: 60));
        if (text == null || text.trim().isEmpty) {
          throw const ReceiptOcrException(
            'No se encontró texto legible en esta imagen.',
          );
        }
        return text;
      } on ReceiptOcrException {
        rethrow;
      } on PlatformException {
        throw const ReceiptOcrException(
          'No se pudo reconocer el texto. Prueba con una imagen más nítida.',
        );
      } on Exception {
        throw const ReceiptOcrException(
          'La lectura tardó demasiado. Intenta con una imagen más pequeña.',
        );
      }
    }
    if (runtime == null) {
      throw const ReceiptOcrException(
        'El motor local no está disponible en este dispositivo.',
      );
    }
    try {
      final result = await Process.run(
        runtime.executable.path,
        [
          imagePath,
          'stdout',
          '-l',
          'spa',
          '--tessdata-dir',
          runtime.tessdata.path,
          '--oem',
          '1',
          '--psm',
          '6',
        ],
        workingDirectory: runtime.directory.path,
      ).timeout(const Duration(seconds: 60));
      if (result.exitCode != 0) {
        throw const ReceiptOcrException(
          'El motor no pudo leer esta imagen. Prueba con una foto más nítida.',
        );
      }
      return result.stdout.toString();
    } on ReceiptOcrException {
      rethrow;
    } on ProcessException {
      throw const ReceiptOcrException(
        'No se pudo iniciar el motor de lectura local.',
      );
    } on Exception {
      throw const ReceiptOcrException(
        'La lectura tardó demasiado. Intenta con una imagen más pequeña.',
      );
    }
  }

  _TesseractRuntime? _findRuntime() {
    final executableDirectory = path.dirname(Platform.resolvedExecutable);
    final currentDirectory = Directory.current.path;
    final candidates = [
      path.join(executableDirectory, 'ocr'),
      path.join(currentDirectory, 'ocr'),
      path.join(currentDirectory, '.tools', 'tesseract'),
      path.normalize(path.join(currentDirectory, '..', '.tools', 'tesseract')),
    ];
    for (final candidate in candidates) {
      final executable = File(path.join(candidate, 'tesseract.exe'));
      final tessdata = Directory(path.join(candidate, 'tessdata'));
      if (executable.existsSync() &&
          File(path.join(tessdata.path, 'spa.traineddata')).existsSync()) {
        return _TesseractRuntime(
          directory: Directory(candidate),
          executable: executable,
          tessdata: tessdata,
        );
      }
    }
    return null;
  }
}

class _TesseractRuntime {
  const _TesseractRuntime({
    required this.directory,
    required this.executable,
    required this.tessdata,
  });

  final Directory directory;
  final File executable;
  final Directory tessdata;
}

class _ReceiptParser {
  static ReceiptOcrSuggestion parse(String rawText) {
    final lines = rawText
        .split(RegExp(r'[\r\n]+'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    final normalizedLines = lines.map(_normalize).toList();
    final merchant = _findMerchant(lines, normalizedLines);
    final amountResult = _findTotal(lines, normalizedLines);
    final breakdown = _findTaxBreakdown(
      lines,
      normalizedLines,
      amountResult?.$1,
    );
    final date = _findDate(rawText);
    final items = _findItems(lines, normalizedLines);
    final confidences = <double>[
      if (merchant != null) 0.55,
      if (amountResult != null) amountResult.$2,
      if (date != null) 0.65,
    ];
    return ReceiptOcrSuggestion(
      merchant: merchant,
      amountCents: amountResult?.$1,
      subtotalCents: breakdown?.$1,
      taxCents: breakdown?.$2,
      currency: amountResult == null ? null : 'COP',
      date: date,
      items: items,
      confidence: confidences.isEmpty
          ? null
          : confidences.reduce((a, b) => a + b) / confidences.length,
    );
  }

  static List<ExpenseItemDraft> _findItems(
    List<String> lines,
    List<String> normalized,
  ) {
    final results = <ExpenseItemDraft>[];
    final skip = RegExp(
      r'\b(TOTAL|SUBTOTAL|IVA|IMPOCONSUMO|PROPINA|CAMBIO|DEVOLUCION|DESCUENTO|BASE|PAGADO|AHORRO|PUNTOS|NIT|FECHA|FACTURA|RESOLUCION|CAJERO|TARJETA|EFECTIVO)\b',
    );
    final amountPattern = RegExp(
      r'(?<!\d)(?:\$\s*)?\d[\d.,]{1,14}\d|(?<!\d)\d{1,12}(?!\d)',
    );
    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      final plain = normalized[index];
      if (skip.hasMatch(plain)) continue;
      final matches = amountPattern.allMatches(line).toList();
      if (matches.isEmpty) continue;
      final last = matches.last;
      final amount = _parseAmount(last.group(0)!);
      if (amount == null || amount <= 0) continue;
      final quantityMatch = RegExp(r'^\s*(\d{1,3})\s*[xX×]\s*')
          .firstMatch(line);
      final quantityMilli = quantityMatch == null
          ? 1000
          : int.parse(quantityMatch.group(1)!) * 1000;
      var descriptionLine = line.replaceRange(0, quantityMatch?.end ?? 0, ' ');
      for (final match
          in amountPattern.allMatches(descriptionLine).toList().reversed) {
        descriptionLine = descriptionLine.replaceRange(
          match.start,
          match.end,
          ' ',
        );
      }
      final description = descriptionLine
          .replaceAll(RegExp(r'\s+'), ' ')
          .replaceAll(RegExp(r'^[^A-Za-zÁÉÍÓÚÜÑáéíóúüñ]+'), '')
          .trim();
      if (description.length < 2 || description.length > 100) continue;
      final letterCount = RegExp(r'[A-Za-zÁÉÍÓÚÜÑáéíóúüñ]')
          .allMatches(description)
          .length;
      if (letterCount < 2) continue;
      final unitAmount = quantityMatch != null && matches.length >= 3
          ? _parseAmount(matches[matches.length - 2].group(0)!)
          : quantityMatch != null
          ? (amount * 1000 ~/ quantityMilli)
          : matches.length >= 2
          ? _parseAmount(matches[matches.length - 2].group(0)!)
          : amount;
      results.add(
        ExpenseItemDraft(
          description: description,
          totalCents: amount,
          quantityMilli: quantityMilli,
          unitAmountCents: unitAmount,
        ),
      );
      if (results.length == 50) break;
    }
    return results;
  }

  static String? _findMerchant(List<String> lines, List<String> normalized) {
    final ignoredLabels = [
      'FACTURA',
      'RECIBO',
      'NIT',
      'FECHA',
      'HORA',
      'TELEFONO',
      'TEL',
      'DIRECCION',
      'REGIMEN',
      'CLIENTE',
      'CAJERO',
      'CAJA',
      'RESOLUCION',
      'DOCUMENTO',
      'PUNTO DE VENTA',
      'COPIA',
    ];
    for (var i = 0; i < lines.length && i < 8; i++) {
      final value = lines[i]
          .replaceAll(RegExp(r'^[^A-Za-zÁÉÍÓÚÜÑáéíóúüñ]+'), '')
          .trim();
      final plain = normalized[i];
      if (value.length < 3 || value.length > 60) continue;
      if (ignoredLabels.any(
        (label) => plain == label || plain.startsWith('$label '),
      )) {
        continue;
      }
      final letters = RegExp(
        r'[A-ZÁÉÍÓÚÜÑ]',
        caseSensitive: false,
      ).allMatches(value).length;
      final digits = RegExp(r'\d').allMatches(value).length;
      if (letters >= 3 && digits <= letters ~/ 2) return value;
    }
    return null;
  }

  static (int, double)? _findTotal(
    List<String> lines,
    List<String> normalized,
  ) {
    final amountInWords = _findAmountInWords(lines, normalized);
    if (amountInWords != null) return (amountInWords, 0.97);
    final priorityLabels = [
      'VALOR TOTAL A PAGAR',
      'VALOR A PAGAR',
      'TOTAL A PAGAR',
      'TOTAL PAGADO',
      'GRAN TOTAL',
      'VALOR TOTAL',
      'PAGADO',
      'A PAGAR',
      'TOTAL',
    ];
    for (final label in priorityLabels) {
      for (var i = 0; i < lines.length; i++) {
        final current = normalized[i];
        if (!current.contains(label) || current.contains('SUBTOTAL')) continue;
        final nearby = <int>[];
        for (
          var offset = 0;
          offset <= 10 && i + offset < lines.length;
          offset++
        ) {
          nearby.addAll(_amountCandidates(lines[i + offset]));
          if (offset > 0 &&
              (normalized[i + offset].contains('SON:') ||
                  normalized[i + offset].startsWith('OBS'))) {
            break;
          }
        }
        if (nearby.isNotEmpty) {
          final highest = nearby.reduce((a, b) => a > b ? a : b);
          if (highest >= 10000) {
            return (highest, label == 'TOTAL' ? 0.72 : 0.84);
          }
        }
      }
    }
    return null;
  }

  static List<int> _amountCandidates(String line) {
    // Look-ahead lets us recover adjacent table columns such as
    // "70,00011,176" as 70,000 and 11,176 instead of one corrupt value.
    final matches = RegExp(
      r'(?=(\d{1,3}(?:[.,]\d{3})+(?:[.,]\d{1,2})?|\d{1,12}))',
    ).allMatches(line);
    final values = <int>[];
    for (final match in matches) {
      final cents = _parseAmount(match.group(1)!);
      if (cents != null && cents > 0 && cents <= 100000000000) {
        values.add(cents);
      }
    }
    return values;
  }

  static int? _findAmountInWords(List<String> lines, List<String> normalized) {
    const values = <String, int>{
      'CERO': 0,
      'UN': 1,
      'UNO': 1,
      'UNA': 1,
      'DOS': 2,
      'TRES': 3,
      'CUATRO': 4,
      'CINCO': 5,
      'SEIS': 6,
      'SIETE': 7,
      'OCHO': 8,
      'NUEVE': 9,
      'DIEZ': 10,
      'ONCE': 11,
      'DOCE': 12,
      'TRECE': 13,
      'CATORCE': 14,
      'QUINCE': 15,
      'DIECISEIS': 16,
      'DIECISIETE': 17,
      'DIECIOCHO': 18,
      'DIECINUEVE': 19,
      'VEINTE': 20,
      'VEINTIUNO': 21,
      'VEINTIDOS': 22,
      'VEINTITRES': 23,
      'VEINTICUATRO': 24,
      'VEINTICINCO': 25,
      'VEINTISEIS': 26,
      'VEINTISIETE': 27,
      'VEINTIOCHO': 28,
      'VEINTINUEVE': 29,
      'TREINTA': 30,
      'CUARENTA': 40,
      'CINCUENTA': 50,
      'SESENTA': 60,
      'SETENTA': 70,
      'OCHENTA': 80,
      'NOVENTA': 90,
      'CIEN': 100,
      'CIENTO': 100,
      'DOSCIENTOS': 200,
      'TRESCIENTOS': 300,
      'CUATROCIENTOS': 400,
      'QUINIENTOS': 500,
      'SEISCIENTOS': 600,
      'SETECIENTOS': 700,
      'OCHOCIENTOS': 800,
      'NOVECIENTOS': 900,
    };
    for (var i = 0; i < lines.length; i++) {
      if (!normalized[i].contains('SON')) continue;
      final words = normalized[i].split(RegExp(r'\bPESOS\b')).first;
      var total = 0;
      var group = 0;
      for (final token in words.split(RegExp(r'[^A-Z]+'))) {
        if (token == 'SON' || token.isEmpty) continue;
        if (token == 'MIL') {
          total += (group == 0 ? 1 : group) * 1000;
          group = 0;
        } else if (values.containsKey(token)) {
          group += values[token]!;
        }
      }
      total += group;
      if (total > 0 && total <= 100000000000) return total * 100;
    }
    return null;
  }

  static (int, int)? _findTaxBreakdown(
    List<String> lines,
    List<String> normalized,
    int? totalCents,
  ) {
    if (totalCents == null) return null;
    for (var i = 0; i < normalized.length; i++) {
      final header = normalized[i];
      if (!header.contains('SUBTOTAL') || !header.contains('IVA')) continue;
      final candidates = <int>[];
      if (i > 0) candidates.addAll(_amountCandidates(lines[i - 1]));
      if (i + 1 < lines.length)
        candidates.addAll(_amountCandidates(lines[i + 1]));
      int? bestSubtotal;
      int? bestTax;
      for (final subtotal in candidates.toSet()) {
        final tax = totalCents - subtotal;
        if (subtotal <= 0 || tax <= 0 || tax > totalCents ~/ 3) continue;
        if (bestSubtotal == null || subtotal > bestSubtotal) {
          bestSubtotal = subtotal;
          bestTax = tax;
        }
      }
      if (bestSubtotal != null && bestTax != null) {
        return (bestSubtotal, bestTax);
      }
    }
    return null;
  }

  static int? _parseAmount(String raw) {
    var value = raw.replaceAll(RegExp(r'[^\d.,]'), '').replaceAll(' ', '');
    if (value.isEmpty) return null;
    final lastDot = value.lastIndexOf('.');
    final lastComma = value.lastIndexOf(',');
    final separator = lastDot > lastComma ? '.' : ',';
    final separatorIndex = separator == '.' ? lastDot : lastComma;
    if (separatorIndex >= 0) {
      final trailingDigits = value.length - separatorIndex - 1;
      final otherSeparator = separator == '.' ? ',' : '.';
      if (trailingDigits == 1 || trailingDigits == 2) {
        value = value
            .replaceAll(otherSeparator, '')
            .replaceFirst(separator, '.');
      } else {
        value = value.replaceAll(RegExp(r'[.,]'), '');
      }
    }
    final amount = double.tryParse(value);
    if (amount == null || !amount.isFinite || amount <= 0) return null;
    return (amount * 100).round();
  }

  static DateTime? _findDate(String text) {
    final lines = text
        .split(RegExp(r'[\r\n]+'))
        .map((line) => line.trim())
        .toList();
    final normalizedLines = lines.map(_normalize).toList();
    for (var index = 0; index < normalizedLines.length; index++) {
      if (!normalizedLines[index].contains('FECHA FACTURA') &&
          !normalizedLines[index].contains('FECHA DE FACTURA')) {
        continue;
      }
      for (
        var offset = 0;
        offset <= 12 && index + offset < lines.length;
        offset++
      ) {
        if (offset > 0 &&
            normalizedLines[index + offset].contains('VENCIMIENTO')) {
          break;
        }
        final date = _dateInText(lines[index + offset]);
        if (date != null) return date;
      }
    }
    for (var index = 0; index < normalizedLines.length; index++) {
      if (normalizedLines[index].contains('VENCIMIENTO') ||
          normalizedLines[index].contains('RESOLUCION')) {
        continue;
      }
      final date = _dateInText(lines[index]);
      if (date != null) return date;
    }
    return null;
  }

  static DateTime? _dateInText(String text) {
    final normalized = _normalize(text);
    final patterns = [
      RegExp(r'\b(\d{1,2})[/-](\d{1,2})[/-](\d{4})\b'),
      RegExp(r'\b(\d{4})-(\d{1,2})-(\d{1,2})\b'),
    ];
    final colombian = patterns[0].firstMatch(normalized);
    if (colombian != null) {
      return _validDate(
        int.parse(colombian.group(3)!),
        int.parse(colombian.group(2)!),
        int.parse(colombian.group(1)!),
      );
    }
    final iso = patterns[1].firstMatch(normalized);
    if (iso != null) {
      return _validDate(
        int.parse(iso.group(1)!),
        int.parse(iso.group(2)!),
        int.parse(iso.group(3)!),
      );
    }
    return null;
  }

  static DateTime? _validDate(int year, int month, int day) {
    if (year < 2000 ||
        year > DateTime.now().year + 1 ||
        month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31) {
      return null;
    }
    final date = DateTime(year, month, day);
    return date.year == year && date.month == month && date.day == day
        ? date
        : null;
  }

  static String _normalize(String value) => value
      .toUpperCase()
      .replaceAll('Á', 'A')
      .replaceAll('É', 'E')
      .replaceAll('Í', 'I')
      .replaceAll('Ó', 'O')
      .replaceAll('Ú', 'U')
      .replaceAll('Ü', 'U')
      .replaceAll('Ñ', 'N');
}

class ReceiptOcrException implements Exception {
  const ReceiptOcrException(this.message);
  final String message;
}
