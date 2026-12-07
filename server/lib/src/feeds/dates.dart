/// Lenient parsing of the date formats found in feeds: RFC 3339 / ISO 8601
/// (Atom, `dc:date`) and RFC 822 / RFC 1123 (RSS `pubDate`).
DateTime? parseFeedDate(String? input) {
  if (input == null) return null;
  final text = input.trim();
  if (text.isEmpty) return null;

  final iso = DateTime.tryParse(text);
  if (iso != null) return iso.toUtc();

  return _parseRfc822(text);
}

const _months = {
  'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6, //
  'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
};

const _zones = {
  'UT': 0, 'UTC': 0, 'GMT': 0, 'Z': 0, //
  'EST': -5, 'EDT': -4, 'CST': -6, 'CDT': -5,
  'MST': -7, 'MDT': -6, 'PST': -8, 'PDT': -7,
  'CET': 1, 'CEST': 2, 'MET': 1, 'MEST': 2, 'BST': 1,
  'EET': 2, 'EEST': 3, 'WET': 0, 'WEST': 1, 'IST': 5,
  'JST': 9, 'AEST': 10, 'AEDT': 11,
};

final _rfc822 = RegExp(
  r'^(?:[A-Za-z]+\.?,?\s*)?' // optional day name
  r'(\d{1,2})[\s-]+([A-Za-z]+)\.?[\s-]+(\d{2,4})' // day month year
  r'(?:[\sT]+(\d{1,2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?)?' // time
  r'\s*([+-]\d{2}:?\d{2}|[A-Za-z]{1,5})?', // zone
);

DateTime? _parseRfc822(String text) {
  final match = _rfc822.firstMatch(text);
  if (match == null) return null;

  final day = int.parse(match.group(1)!);
  final monthName = match.group(2)!.toLowerCase();
  if (monthName.length < 3) return null;
  final month = _months[monthName.substring(0, 3)];
  if (month == null) return null;

  var year = int.parse(match.group(3)!);
  if (year < 100) year += year < 50 ? 2000 : 1900;

  final hour = int.tryParse(match.group(4) ?? '') ?? 0;
  final minute = int.tryParse(match.group(5) ?? '') ?? 0;
  final second = int.tryParse(match.group(6) ?? '') ?? 0;
  if (day < 1 || day > 31 || hour > 23 || minute > 59 || second > 60) {
    return null;
  }

  var offsetMinutes = 0;
  final zone = match.group(7);
  if (zone != null) {
    if (zone.startsWith('+') || zone.startsWith('-')) {
      final digits = zone.substring(1).replaceAll(':', '');
      final hours = int.parse(digits.substring(0, 2));
      final minutes = int.parse(digits.substring(2, 4));
      offsetMinutes = (hours * 60 + minutes) * (zone.startsWith('-') ? -1 : 1);
    } else {
      offsetMinutes = (_zones[zone.toUpperCase()] ?? 0) * 60;
    }
  }

  return DateTime.utc(year, month, day, hour, minute, second)
      .subtract(Duration(minutes: offsetMinutes));
}
