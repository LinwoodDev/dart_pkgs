import 'dart:math';

/// Maps positive logarithmic values to a linear slider, or uses raw values.
enum SliderScale {
  linear,
  logarithmic;

  double toSlider(double value) => this == linear ? value : log(value);

  double fromSlider(double position, double min, double max) {
    if (this == linear) return position;
    if (position <= log(min)) return min;
    if (position >= log(max)) return max;
    return exp(position);
  }

  /// A logarithmic step of 0.1 multiplies by 1.1 going up and divides by
  /// 1.1 going down. Linear steps are additive.
  double stepBy(double value, double step, int count) =>
      this == linear ? value + step * count : value * pow(1 + step, count);
}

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
