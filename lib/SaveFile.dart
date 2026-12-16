import 'dart:async';
import 'dart:io';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/receipt_pdf_filename.dart';
import 'package:flipper_models/helpers/receipts_directory.dart';
import 'package:flipper_services/digital_receipt_service.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/receipt_sync_service.dart';
import 'package:flutter/foundation.dart' hide Category;
import 'package:open_filex/open_filex.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart';
import 'package:printing/printing.dart';
import 'package:universal_platform/universal_platform.dart';
import 'platform_printer.dart';

final isDesktopOrWeb = UniversalPlatform.isDesktopOrWeb;

/// How long the R2 upload of a saved receipt waits before it starts.
///
/// The upload is never awaited, but it used to start on the same tap as the
/// print. On success it updates the transaction in Ditto (main isolate), which
/// wakes every transaction observer while the printer picker or the print job
/// is running. Starting it a few seconds later leaves that tap to printing.
@visibleForTesting
Duration receiptUploadDelay = const Duration(seconds: 3);

/// [error] for a receipt warning, without the receipt's path or [fileName]:
/// the name carries the customer. A failed write names the path, and an
/// upload error can name the R2 URL.
@visibleForTesting
String receiptLogReason(Object error, String fileName) =>
    receiptErrorForLog(error, names: [fileName]);

/// Up to 8 letters/digits of [transactionId], or null when it has none.
@visibleForTesting
String? receiptFileSuffix(String? transactionId) {
  final cleaned = (transactionId ?? '').replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
  if (cleaned.isEmpty) return null;
  return cleaned.length > 8 ? cleaned.substring(0, 8) : cleaned;
}

mixin SaveFile {
  CustomPaint dashWidget() {
    return CustomPaint(
      size: const PdfPoint(double.infinity, 10),
      painter: (PdfGraphics canvas, PdfPoint size) {
        const double dashWidth = 2.0, dashSpace = 2.0;
        double startX = 0.0;
        while (startX < size.x) {
          canvas
            ..moveTo(startX, 0)
            ..lineTo(startX + dashWidth, 0)
            ..setColor(PdfColors.black)
            ..setLineWidth(0.5)
            ..strokePath();
          startX += dashWidth + dashSpace;
        }
      },
    );
  }

  /// Prints the provided PDF data by sending it to the system printing dialog.
  ///
  /// The `pdfData` parameter contains the raw bytes of the PDF file to print.
  ///
  /// The `name` parameter provides a suggested filename to use in the printing
  /// dialog.
  Future<void> printPdf(Uint8List pdfData,
      {required String transactionId, String? customerName}) async {
    await Printing.layoutPdf(
      name: generateFileName(
          transactionId: transactionId, customerName: customerName),
      onLayout: (PdfPageFormat format) async => pdfData,
    );
  }

  /// Auto-print on a phone (Print ticket, Print bar tab): save the PDF like
  /// every other path, then send it straight to the device's built-in POS
  /// printer. Nothing is opened when no printer takes it.
  ///
  /// This used to rasterise every page at 1120 dpi and write PNG files that
  /// nothing read: seconds of work per tap that printed nothing.
  Future<void> autoPrintOnDevice(Uint8List pdfData,
      {required String transactionId,
      required Uint8List image,
      String? customerName}) async {
    await savePdfToDocumentDirectory(pdfData,
        transactionId: transactionId, customerName: customerName);
    await _tryDirectPrint(pdfData, image);
  }

  /// Shares the provided PDF data by opening the system share sheet.
  ///
  /// The `pdfData` parameter contains the raw bytes of the PDF to share.
  ///
  /// The `filename` parameter provides a suggested filename for the PDF.
  ///
  /// The `subject` and `body` parameters populate the share sheet with
  /// prefilled content.
  ///
  /// The `emails` parameter optionally specifies email addresses to prefill
  /// in the share sheet.

  Future<void> sharePdf(Uint8List pdfData, List<String>? emails,
      {required String transactionId,
      required Uint8List image,
      String? customerName}) async {
    // Saving never throws: a receipt that can't be written to disk still
    // prints. It also schedules the R2 upload for after this print.
    final filePath = await savePdfToDocumentDirectory(pdfData,
        transactionId: transactionId, customerName: customerName);

    // Try to print on a connected printer first; only open the PDF
    // when no printer accepted the job.
    final printed = await _tryDirectPrint(pdfData, image);
    if (printed) return;
    if (filePath != null) {
      await OpenFilex.open(filePath);
    } else {
      await printPdf(pdfData,
          transactionId: transactionId, customerName: customerName);
    }
  }

  /// Attempts to print the receipt on a connected printer without showing
  /// any dialog. On Android this targets the device's built-in POS printer;
  /// on desktop it picks the first available system printer.
  ///
  /// Returns true when a printer accepted the job, false otherwise so the
  /// caller can fall back to presenting the PDF.
  Future<bool> _tryDirectPrint(Uint8List pdfData, Uint8List image) async {
    try {
      if (!kIsWeb && Platform.isAndroid) {
        return await PlatformPrinter().printFile(image);
      }

      final printingInfo = await Printing.info();
      talker.info(printingInfo);
      if (!printingInfo.canListPrinters) return false;

      final printers = await Printing.listPrinters();
      final firstAvailablePrinter = printers.firstWhere(
        (printer) => printer.isAvailable,
        orElse: () => const Printer(url: "", isAvailable: false),
      );
      if (!firstAvailablePrinter.isAvailable) return false;

      talker.info('PRINTER_AVAILABLE: ${firstAvailablePrinter.name}');
      return await Printing.directPrintPdf(
        printer: firstAvailablePrinter,
        format: PdfPageFormat.roll80,
        onLayout: (PdfPageFormat format) async => pdfData,
      );
    } catch (e) {
      talker.warning('Direct print failed, falling back to PDF: $e');
      return false;
    }
  }

  /// Receipt file name without `.pdf`: `<customer>-yyyyMMdd_HHmmss_<tx>`,
  /// where `<customer>` is [customerName] made filename-safe and `<tx>` is the
  /// first 8 letters/digits of [transactionId]. Without a customer (blank or
  /// the walk-in default) it is `yyyyMMdd_HHmmss_<tx>`, as before.
  ///
  /// The customer comes first so a cashier can find a customer's receipt in
  /// `Documents/Flipper/Receipts`. It uses flipper_models'
  /// [receiptCustomerSlug], the same rule as the name Flipper gives a receipt
  /// it opens from Temp. The name is also the R2 key and the transaction's
  /// `receiptFileName`; readers treat it as opaque.
  ///
  /// The time alone is not unique: two receipts made in the same second (two
  /// tills of a branch, or a quick reprint of another sale) got the same name,
  /// so the second one replaced the first in Documents and in R2, where the
  /// key is `invoices/<branchId>/<name>.pdf`.
  String generateFileName({String? transactionId, String? customerName}) {
    final now = DateTime.now();
    final stamp =
        '${now.year}${_pad(now.month)}${_pad(now.day)}_${_pad(now.hour)}${_pad(now.minute)}${_pad(now.second)}';
    final suffix = receiptFileSuffix(transactionId);
    final name = suffix == null ? stamp : '${stamp}_$suffix';
    final customer = receiptCustomerSlug(customerName);
    return customer == null ? name : '$customer-$name';
  }

  String _pad(int number) {
    return number.toString().padLeft(2, '0');
  }

  /// Writes the receipt to `Documents/Flipper/Receipts` (on Windows
  /// `C:\Users\<you>\Documents\Flipper\Receipts`) and returns its path, or
  /// null when the write fails, e.g. a OneDrive or Controlled Folder Access
  /// lock. A failed save is logged and
  /// never stops the print.
  ///
  /// The R2 upload is only scheduled here, see [receiptUploadDelay].
  ///
  /// Before its first await it records the save with flipper_models'
  /// [rememberSavedReceipt], so Flipper's "Save as PDF" opens this file
  /// instead of writing a second copy to Temp.
  ///
  /// Logs name the transaction, never the file: the name carries the
  /// customer.
  Future<String?> savePdfToDocumentDirectory(Uint8List pdfData,
      {required String transactionId, String? customerName}) async {
    final fileName = generateFileName(
        transactionId: transactionId, customerName: customerName);
    final saved = Completer<String?>();
    rememberSavedReceipt(pdfData, saved.future);
    String? filePath;
    try {
      final directory = await receiptsDirectory();
      filePath = '${directory.path}${Platform.pathSeparator}$fileName.pdf';
      await File(filePath).writeAsBytes(pdfData, flush: true);
    } catch (e) {
      talker.warning('Receipt for $transactionId not saved on this device: '
          '${receiptLogReason(e, fileName)}');
      filePath = null;
    }
    saved.complete(filePath);

    // WhatsApp needs PDF bytes only, so it does not wait for the upload.
    final branchId = ProxyService.box.getBranchId();
    if (branchId != null &&
        DigitalReceiptService.isQueuedForSms(transactionId)) {
      unawaited(DigitalReceiptService.sendWhatsAppWhenPdfReady(
        transactionId: transactionId,
        branchId: branchId,
        receiptFileName: '$fileName.pdf',
        pdfData: pdfData,
      ));
    }

    _uploadToR2InBackground(
      pdfData,
      fileName,
      transactionId,
      localPath: filePath,
    );

    return filePath;
  }

  /// Uploads the receipt to R2 [receiptUploadDelay] after it was saved.
  /// Nothing waits for it and every failure is caught. Offline, the saved file
  /// goes to [ReceiptSyncService], which retries when the network is back.
  void _uploadToR2InBackground(
    Uint8List pdfData,
    String fileName,
    String transactionId, {
    required String? localPath,
  }) {
    unawaited(Future<void>.delayed(receiptUploadDelay, () async {
      try {
        await ProxyService.strategy.uploadReceiptPdf(
          pdfData,
          fileName,
          transactionId: transactionId,
        );
      } catch (e) {
        if (localPath != null && ReceiptSyncService.isUploadNetworkError(e)) {
          await ReceiptSyncService().queuePendingUpload(
            transactionId: transactionId,
            fileName: fileName,
            localPath: localPath,
            sendSmsAfterUpload: DigitalReceiptService.isQueuedForSms(
              transactionId,
            ),
          );
        } else {
          talker.warning('Receipt for $transactionId not uploaded to R2: '
              '${receiptLogReason(e, fileName)}');
        }
      }
    }).catchError((Object e) {
      talker.warning('Receipt for $transactionId upload could not be queued: '
          '${receiptLogReason(e, fileName)}');
    }));
  }

  Future<void> sharePdfViaEmail(Uint8List pdfData, List<String>? emails) async {
    final fileName = generateFileName();
    await Printing.sharePdf(
      bytes: pdfData,
      filename: "$fileName.pdf",
      subject: "$fileName-receipt",
      body: "Thank you for visiting our shop",
      emails: emails,
    );
  }

  /// Handles saving and printing/sharing the generated PDF data.
  ///
  /// If autoPrint is true, it will attempt to directly print the PDF
  /// on desktop/web, or save individual PNG pages on mobile.
  ///
  /// If autoPrint is false, it will instead share the PDF data as an
  /// attachment via the provided email addresses.
  ///
  /// The pdfData is the Uint8List containing the actual PDF data.
  /// emails is an optional list of email addresses to share to.
  /// autoPrint defaults to false if not provided.
  ///
  /// When [deferPresentation] is true on desktop/web, the PDF is only saved
  /// (and uploaded) here: the caller owns presenting it — e.g. the POS printer
  /// picker dialog, which must not be raced by this method opening the PDF in
  /// the OS viewer or silently printing it. Mobile still presents here because
  /// the POS printer path is the only one available there.
  Future<void> handlePdfData({
    required Uint8List pdfData,
    required List<String>? emails,
    bool? autoPrint = false,
    bool skipPresentation = false,
    bool deferPresentation = false,
    required String transactionId,
    required Uint8List image,

    /// Who the receipt is for; it starts the saved file's name (see
    /// [generateFileName]).
    String? customerName,
  }) async {
    if (skipPresentation) {
      await DigitalReceiptService.queueSmsAfterReceiptUpload(transactionId);
      await savePdfToDocumentDirectory(
        pdfData,
        transactionId: transactionId,
        customerName: customerName,
      );
      return;
    }
    if (deferPresentation && isDesktopOrWeb) {
      await savePdfToDocumentDirectory(
        pdfData,
        transactionId: transactionId,
        customerName: customerName,
      );
      return;
    }
    if (autoPrint!) {
      if (isDesktopOrWeb) {
        await printPdf(pdfData,
            transactionId: transactionId, customerName: customerName);
      } else {
        await autoPrintOnDevice(pdfData,
            transactionId: transactionId,
            image: image,
            customerName: customerName);
      }
    } else {
      await sharePdf(pdfData, emails,
          transactionId: transactionId,
          image: image,
          customerName: customerName);
    }
  }
}
