import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:receipt/SaveFile.dart';

class _Saver with SaveFile {}

void main() {
  group('receiptFileSuffix', () {
    test('keeps the first 8 letters/digits of the transaction id', () {
      expect(
        receiptFileSuffix('3f2a9c1e-77b0-4d1a-9e2b-0c5d6e7f8a9b'),
        '3f2a9c1e',
      );
    });

    test('drops characters that are unsafe in a file name or R2 key', () {
      expect(receiptFileSuffix('ab/c:d e*f'), 'abcdef');
    });

    test('is null when there is no usable id', () {
      expect(receiptFileSuffix(null), isNull);
      expect(receiptFileSuffix(''), isNull);
      expect(receiptFileSuffix('---'), isNull);
    });
  });

  group('generateFileName', () {
    final saver = _Saver();

    test('two sales in the same second get different names', () {
      final a = saver.generateFileName(transactionId: 'aaaaaaaa-1111');
      final b = saver.generateFileName(transactionId: 'bbbbbbbb-2222');
      expect(a.substring(0, 15), b.substring(0, 15));
      expect(a, isNot(b));
    });

    test('is yyyyMMdd_HHmmss_<tx>', () {
      expect(
        saver.generateFileName(transactionId: '3f2a9c1e-77b0'),
        matches(RegExp(r'^\d{8}_\d{6}_3f2a9c1e$')),
      );
    });

    test('falls back to the time alone without a transaction id', () {
      expect(saver.generateFileName(), matches(RegExp(r'^\d{8}_\d{6}$')));
    });

    test('starts with the customer, so a cashier can find the receipt', () {
      expect(
        saver.generateFileName(
          transactionId: '3f2a9c1e-77b0',
          customerName: '  Marie Uwase / Ltd. ',
        ),
        matches(RegExp(r'^Marie_Uwase_Ltd-\d{8}_\d{6}_3f2a9c1e$')),
      );
    });

    test('keeps the customer without a transaction id', () {
      expect(
        saver.generateFileName(customerName: 'Jean'),
        matches(RegExp(r'^Jean-\d{8}_\d{6}$')),
      );
    });

    test('a walk-in or blank customer keeps the old name', () {
      for (final name in [null, '', '   ', 'Walk-in Customer']) {
        expect(
          saver.generateFileName(
              transactionId: '3f2a9c1e-77b0', customerName: name),
          matches(RegExp(r'^\d{8}_\d{6}_3f2a9c1e$')),
          reason: '$name',
        );
      }
    });

    test('two customers in the same second never share a name', () {
      final a = saver.generateFileName(
          transactionId: 'aaaaaaaa-1111', customerName: 'Jean');
      final b = saver.generateFileName(
          transactionId: 'bbbbbbbb-2222', customerName: 'Jean');
      expect(a, isNot(b));
    });
  });

  group('receiptLogReason', () {
    const name = 'Jean_Bosco-20261216_101500_3f2a9c1e';

    test('a failed save keeps the OS error, not the path', () {
      final reason = receiptLogReason(
        const FileSystemException(
          'Cannot open file',
          'C:/Users/HP/Documents/Flipper/Receipts/$name.pdf',
          OSError('Access is denied.', 5),
        ),
        name,
      );

      expect(reason, contains('Access is denied.'));
      expect(reason, isNot(contains('Jean_Bosco')));
    });

    test('an upload error naming the R2 URL loses the receipt name', () {
      final reason = receiptLogReason(
        Exception('Connection failed, uri=https://r2/invoices-b1/$name.pdf'),
        name,
      );

      expect(reason, contains('Connection failed'));
      expect(reason, isNot(contains('Jean_Bosco')));
    });
  });
}
