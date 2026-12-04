/// Formats a number for display, omitting trailing fractional zeros by default.
String formatNumber(
  double value, {
  int? fractionDigits,
  bool round = false,
  bool trimTrailingZeros = true,
}) {
  var text = value.toString();
  if (fractionDigits != null) {
    final fixed = value.toStringAsFixed(fractionDigits);
    if (round || (double.parse(fixed) - value).abs() < 1e-9) text = fixed;
  }
  if (!trimTrailingZeros) return text;
  return text.replaceFirstMapped(
    RegExp(r'(\.\d*?[1-9])0+$|\.0+$'),
    (match) => match[1] ?? '',
  );
}
