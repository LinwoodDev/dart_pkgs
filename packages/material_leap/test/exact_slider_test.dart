import 'package:flutter_test/flutter_test.dart';
import 'package:material_leap/material_leap.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'logarithmic sliders keep the input and callbacks in real units',
    (tester) async {
      double? value;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ExactSlider(
              min: .000001,
              max: 1e6,
              value: 1,
              scale: SliderScale.logarithmic,
              sliderStep: 1,
              showButtons: true,
              onChangeEnd: (v) => value = v,
            ),
          ),
        ),
      );
      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChangeEnd!(slider.min);
      expect(value, .000001);
      slider.onChangeEnd!(slider.max);
      expect(value, 1e6);
      slider.onChangeEnd!((slider.min + slider.max) / 2);
      expect(value, closeTo(1, 1e-10));
      await tester.tap(find.byType(IconButton).last);
      await tester.pump();
      expect(value, 2);
      await tester.tap(find.byType(IconButton).first);
      await tester.pump();
      expect(value, 1);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '1',
      );
    },
  );

  testWidgets('number field supports custom width and fixed decimals', (
    tester,
  ) async {
    Future<void> showSlider(double? width) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            child: width == null
                ? const ExactSlider()
                : ExactSlider(inputWidth: width, trimTrailingZeros: false),
          ),
        ),
      ),
    );

    await showSlider(null);
    expect(tester.getSize(find.byType(NumberInput)).width, 80);

    await showSlider(110);
    expect(tester.getSize(find.byType(NumberInput)).width, 110);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '1.00');
  });

  testWidgets('sliderStep snaps only slider interactions', (tester) async {
    double? changedValue;
    double? endedValue;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ExactSlider(
            value: 2.5,
            min: 0.1,
            max: 70,
            sliderStep: 1,
            onChanged: (value) => changedValue = value,
            onChangeEnd: (value) => endedValue = value,
          ),
        ),
      ),
    );

    final field = find.byType(TextField);
    final controller = tester.widget<TextField>(field).controller!;
    expect(controller.text, '2.5');

    var slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChanged!(3.6);
    await tester.pump();
    expect(changedValue, 4);
    expect(controller.text, '4');

    slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChangeEnd!(4.4);
    expect(endedValue, 4);

    await tester.enterText(field, '3.');
    await tester.pump();
    expect(controller.text, '3.');

    await tester.enterText(field, '3.750');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(changedValue, 3.75);
    expect(endedValue, 3.75);
    expect(controller.text, '3.75');
  });

  testWidgets('optional step buttons use custom icons and remain bounded', (
    tester,
  ) async {
    double? changed, ended;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
          body: ExactSlider(
            value: 2.25,
            min: 0,
            max: 4,
            sliderStep: 1,
            showButtons: true,
            decrementIcon: const Icon(Icons.remove, key: ValueKey('decrement')),
            incrementIcon: const Icon(Icons.add, key: ValueKey('increment')),
            onChanged: (v) => changed = v,
            onChangeEnd: (v) => ended = v,
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('decrement')), findsOneWidget);
    expect(find.byKey(const ValueKey('increment')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('increment')));
    await tester.pump();
    expect(changed, 3.25);
    expect(ended, 3.25);
    await tester.tap(find.byKey(const ValueKey('increment')));
    await tester.pump();
    expect(changed, 4);
    final button = tester.widget<IconButton>(
      find.ancestor(
        of: find.byKey(const ValueKey('increment')),
        matching: find.byType(IconButton),
      ),
    );
    expect(button.onPressed, isNull);
    await tester.enterText(find.byType(TextField), '2.75');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(changed, 2.75);
    expect(ended, 2.75);
  });

  testWidgets('inline layout keeps controls in one compact row', (
    tester,
  ) async {
    double? value;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: ExactSlider(
              inline: true,
              header: const Text('Quality'),
              headerWidth: 72,
              inputWidth: 64,
              value: 2,
              min: .1,
              max: 10,
              defaultValue: 1,
              onChanged: (next) => value = next,
            ),
          ),
        ),
      ),
    );
    final center = tester.getCenter(find.text('Quality')).dy;
    for (final finder in [
      find.byType(Slider),
      find.byType(NumberInput),
      find.byType(IconButton),
    ]) {
      expect(tester.getCenter(finder).dy, closeTo(center, 1));
    }
    await tester.tap(find.byTooltip('Reset'));
    await tester.pump();
    expect(value, 1);
    expect(tester.takeException(), isNull);
  });

  for (final inline in [true, false]) {
    testWidgets('compact layout fits a narrow panel with inline=$inline', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 250,
              child: ExactSlider(
                inline: inline,
                header: const Text('Quality'),
                headerWidth: 72,
                inputWidth: 64,
                defaultValue: 1,
              ),
            ),
          ),
        ),
      );
      expect(
        tester.getCenter(find.byType(Slider)).dy,
        greaterThan(tester.getCenter(find.byType(NumberInput)).dy),
      );
      expect(
        tester.getCenter(find.text('Quality')).dy,
        closeTo(tester.getCenter(find.byType(NumberInput)).dy, 1),
      );
      expect(tester.takeException(), isNull);
    });
  }
}
