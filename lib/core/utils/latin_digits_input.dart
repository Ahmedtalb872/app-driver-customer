import 'package:flutter/services.dart';

/// Keeps only digits and turns Arabic-Indic (٠-٩) and Persian (۰-۹) digits
/// into 0-9 first. Arabic keyboards type Arabic-Indic digits; a plain
/// FilteringTextInputFormatter.digitsOnly drops those, so the field looked
/// unable to accept numbers at all.
class LatinDigitsInputFormatter extends TextInputFormatter {
  const LatinDigitsInputFormatter();

  static const _arabicIndic = '٠١٢٣٤٥٦٧٨٩';
  static const _persian = '۰۱۲۳۴۵۶۷۸۹';

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final buffer = StringBuffer();
    for (final ch in newValue.text.split('')) {
      final a = _arabicIndic.indexOf(ch);
      final p = _persian.indexOf(ch);
      if (a >= 0) {
        buffer.write(a);
      } else if (p >= 0) {
        buffer.write(p);
      } else if (ch.codeUnitAt(0) >= 0x30 && ch.codeUnitAt(0) <= 0x39) {
        buffer.write(ch);
      }
    }
    final text = buffer.toString();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}
