/// Strict reading of the answers typed into the donor eligibility check.
///
/// A reply is either understood completely or rejected with a message that
/// says what to type. Nothing is guessed, because a wrong guess would change
/// the eligibility result.
library;

class Answer<T> {
  const Answer.valid(T this.value) : error = null;
  const Answer.invalid(String this.error) : value = null;

  final T? value;
  final String? error;

  bool get isValid => error == null;
}

// Real adults and children fall well inside these. Anything outside is treated
// as a typing mistake and asked again; eligibility limits are applied later.
const minPlausibleAge = 10;
const maxPlausibleAge = 120;
const minPlausibleWeightKg = 25.0;
const maxPlausibleWeightKg = 250.0;

const _yes = {
  'yes', 'y', 'yeah', 'yep', 'yup',
  'yes i have', 'yes i did', 'yes i had', 'i have', 'i did', 'i had',
};

const _no = {
  'no', 'n', 'nope', 'nah', 'never',
  'no i have not', "no i haven't", 'no i did not', "no i didn't",
  'i have not', "i haven't", 'i did not', "i didn't",
};

const _unsure = {
  'maybe', 'not sure', 'i am not sure', "i'm not sure", 'unsure',
  "don't know", "i don't know", 'i do not know', 'idk', 'perhaps',
};

String _clean(String raw) => raw
    .toLowerCase()
    .replaceAll('’', "'")
    .replaceAll(RegExp(r',(?!\d)'), ' ')
    .trim()
    .replaceAll(RegExp(r'[.!]+$'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// True when the person wants to leave the check.
bool isCancelRequest(String raw) =>
    const {'cancel', 'stop', 'exit', 'quit'}.contains(_clean(raw));

Answer<bool> parseYesNo(String raw) {
  final text = _clean(raw);
  if (_yes.contains(text)) return const Answer.valid(true);
  if (_no.contains(text)) return const Answer.valid(false);
  if (_unsure.contains(text)) {
    return const Answer.invalid(
        'I need a definite answer to continue. Please check your records, then '
        'reply **yes** or **no**. If you cannot confirm it, speak to a doctor '
        'or blood bank before donating.');
  }
  return const Answer.invalid(
      'Sorry, I could not understand that. Please reply with **yes** or **no**.');
}

final _weight = RegExp(r'^(?:(?:i weigh|i am|my weight is) )?'
    r'(\d{1,3}(?:[.,]\d{1,2})?) ?(?:kg|kgs|kilo|kilos|kilogram|kilograms)?$');

Answer<double> parseWeightKg(String raw) {
  final text = _clean(raw);
  if (RegExp(r'\d ?(lb|lbs|pound|pounds)\b').hasMatch(text)) {
    return const Answer.invalid(
        'Please give your weight in **kilograms (kg)**, not pounds.');
  }
  final match = _weight.firstMatch(text);
  if (match == null) {
    return const Answer.invalid(
        'Please enter your weight as a number in kilograms, for example **68** '
        'or **68.5 kg**.');
  }
  final kg = double.parse(match.group(1)!.replaceAll(',', '.'));
  if (kg < minPlausibleWeightKg || kg > maxPlausibleWeightKg) {
    return const Answer.invalid(
        'That weight does not look right. Please enter your actual weight '
        'between **25 and 250 kg**.');
  }
  return Answer.valid(kg);
}

final _age = RegExp(r'^(?:(?:i am|my age is) )?'
    r'(\d{1,3}) ?(?:(?:years|year|yrs|yr)(?: old)?)?$');

Answer<int> parseAgeYears(String raw) {
  final match = _age.firstMatch(_clean(raw).replaceFirst("i'm ", 'i am '));
  if (match == null) {
    return const Answer.invalid(
        'Please enter your age as a whole number of years, for example **25**.');
  }
  final age = int.parse(match.group(1)!);
  if (age < minPlausibleAge || age > maxPlausibleAge) {
    return const Answer.invalid(
        'That age does not look right. Please enter your actual age in years, '
        'between **10 and 120**.');
  }
  return Answer.valid(age);
}

/// Form-field check for a required weight, with the same limits as above.
String? weightFieldError(String? value) {
  if (value == null || value.trim().isEmpty) return 'Weight is required.';
  return parseWeightKg(value).error?.replaceAll('**', '');
}
