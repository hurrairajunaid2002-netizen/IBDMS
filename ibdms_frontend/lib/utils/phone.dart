import 'package:flutter/services.dart';

/// Pakistani mobile numbers: 11 digits starting 03.
String? pakistaniMobileError(String? value) =>
    RegExp(r'^03\d{9}$').hasMatch(value?.trim() ?? '')
        ? null
        : 'Enter 11 digits starting with 03';

/// Stops anything but digits, and a 12th digit, from being typed.
final List<TextInputFormatter> mobileInputFormatters = [
  FilteringTextInputFormatter.digitsOnly,
  LengthLimitingTextInputFormatter(11),
];
