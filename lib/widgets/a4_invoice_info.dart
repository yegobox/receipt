import 'package:pdf/pdf.dart';
import 'package:flipper_services/pdf_emoji.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:receipt/print_extensions.dart';

class A4InvoiceInfo extends pw.StatelessWidget {
  final String? customerTin;
  final String customerName;
  final String? customerPhone;
  final int invoiceNum;
  final String? originalInvcNumber;
  final DateTime whenCreated;
  final String receiptType;
  final pw.Font? font;

  A4InvoiceInfo({
    required this.customerTin,
    required this.customerName,
    required this.customerPhone,
    required this.invoiceNum,
    this.originalInvcNumber,
    required this.whenCreated,
    required this.receiptType,
    required this.font,
  });

  @override
  pw.Widget build(pw.Context context) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          'INVOICE TO:',
          style: pw.TextStyle(
            fontSize: 12,
            fontWeight: pw.FontWeight.bold,
            font: font,
          ),
        ),
        pw.SizedBox(height: 5),
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            _buildInfoBox(
              children: [
                _buildInfoRow('TIN:', customerTin ?? " ")
                    .hideIf(customerTin == null)
                    .hideIf(customerTin == "" || customerTin == null),
                pw.SizedBox(height: 5),
                _buildInfoRow('Name:', customerName),
                pw.SizedBox(height: 5),

                /// since we save phone number without the 0 then add it here
                _buildInfoRow(
                        'TEL:', customerPhone?.normalizePhoneNumber() ?? " ")
                    .hideIf(customerPhone == null)
                    .hideIf(customerPhone == "" || customerPhone == null),
              ],
            ),
            pw.SizedBox(width: 10),
            _buildInfoBox(
              children: [
                _buildInfoRow('INVOICE NO:', invoiceNum.toString()),
                if (receiptType == "NR" ||
                    receiptType == "TR" ||
                    receiptType == "CR")
                  // pw.Text(
                  //   'REF.NORMAL RECEIPT:# $originalInvcNumber',
                  //   style: pw.TextStyle(fontSize: 10, font: font),
                  // ),
                pw.SizedBox(height: 5),
                _buildInfoRow(
                    'Date:',
                    whenCreated
                        .toIso8601String()
                        .split('.')[0]
                        .replaceAll("T", " ")),
              ],
            ),
          ],
        ),
        pw.SizedBox(height: 15),
      ],
    );
  }

  pw.Widget _buildInfoBox({required List<pw.Widget> children}) {
    return pw.Container(
      decoration: pw.BoxDecoration(
        border: pw.Border.all(
          color: PdfColors.black,
          width: 0.5,
        ),
      ),
      child: pw.Padding(
        padding: const pw.EdgeInsets.all(8),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }

  pw.Widget _buildInfoRow(String label, String value) {
    return pdfText(
      '$label $value',
      style: pw.TextStyle(fontSize: 10, font: font),
    );
  }
}
