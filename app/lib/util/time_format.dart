const _months = [
  'janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin', //
  'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.',
];
const _monthsLong = [
  'janvier', 'février', 'mars', 'avril', 'mai', 'juin', //
  'juillet', 'août', 'septembre', 'octobre', 'novembre', 'décembre',
];
const _days = ['lundi', 'mardi', 'mercredi', 'jeudi', 'vendredi', 'samedi', 'dimanche'];

String _two(int n) => n.toString().padLeft(2, '0');

/// Short relative date for lists: "à l'instant", "il y a 5 min", "hier",
/// "3 déc.", "3 déc. 2023".
String formatRelative(DateTime date, {DateTime? now}) {
  final local = date.toLocal();
  final current = now ?? DateTime.now();
  final diff = current.difference(local);
  if (diff.inMinutes < 1) return "à l'instant";
  if (diff.inMinutes < 60) return 'il y a ${diff.inMinutes} min';
  final today = DateTime(current.year, current.month, current.day);
  final day = DateTime(local.year, local.month, local.day);
  final days = today.difference(day).inDays;
  if (days == 0) return 'il y a ${diff.inHours} h';
  if (days == 1) return 'hier';
  if (days < 7 && days > 1) return _days[local.weekday - 1];
  final short = '${local.day} ${_months[local.month - 1]}';
  return local.year == current.year ? short : '$short ${local.year}';
}

/// Full date: "lundi 2 décembre 2024 à 10:30".
String formatFull(DateTime date) {
  final d = date.toLocal();
  return '${_days[d.weekday - 1]} ${d.day} ${_monthsLong[d.month - 1]} ${d.year} '
      'à ${_two(d.hour)}:${_two(d.minute)}';
}
