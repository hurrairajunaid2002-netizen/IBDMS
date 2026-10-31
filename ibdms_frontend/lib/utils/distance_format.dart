/// Google-Maps style distance: metres under 1 km, then km.
///   0.35 -> "350 m"   1.234 -> "1.2 km"   12.6 -> "13 km"
String formatDistance(num? km, {bool away = false}) {
  if (km == null) return '—';
  final String text;
  final metres = (km * 100).round() * 10;
  if (metres < 1000) {
    text = '${metres < 10 ? 10 : metres} m';
  } else if (double.parse(km.toStringAsFixed(1)) < 10) {
    text = '${km.toStringAsFixed(1)} km';
  } else {
    text = '${km.round()} km';
  }
  return away ? '$text away' : text;
}
