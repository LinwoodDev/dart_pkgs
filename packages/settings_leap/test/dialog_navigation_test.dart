import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:settings_leap/settings_leap.dart';

void main() {
  test('route registration preserves nested IDs and declaration order', () {
    final tree = SettingsLeapTree<int>({
      'inputs': SettingsLeapPage(
        displayName: (_) => 'Inputs',
        children: {
          'mouse': SettingsLeapPage(
            displayName: (_) => 'Mouse',
            enabled: (_, _) => false,
          ),
        },
      ),
      'general': SettingsLeapPage(displayName: (_) => 'General'),
    });
    expect(tree.pageIds, ['inputs', 'inputs.mouse', 'general']);
    expect(tree.pageIds.map(settingsLeapPagePath), [
      'inputs',
      'inputs/mouse',
      'general',
    ]);
    for (final id in tree.pageIds) {
      expect(tree.pageById(id), isNotNull);
    }
  });

  testWidgets('custom dialog pages return to the list and close the dialog', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(700, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tree = SettingsLeapTree<int>({
      'general': SettingsLeapPage(
        displayName: (_) => 'General',
        builder: (context, state, inView) => Scaffold(
          appBar: AppBar(),
          body: Text('Custom page: $state, embedded: $inView'),
        ),
      ),
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSettingsLeapDialog<void>(
                context: context,
                child: SettingsLeapView(tree: tree, state: 42, isDialog: true),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SettingsLeapPageTile<int>));
    await tester.pumpAndSettle();
    expect(find.text('Custom page: 42, embedded: true'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsLeapPageTile<int>), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('Open'), findsOneWidget);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'dialog page covers previous content mid-transition on $platform',
      (tester) async {
        const surface = Color(0xFF123456);
        const boundary = Key('dialog');
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              platform: platform,
              dialogTheme: const DialogThemeData(backgroundColor: surface),
            ),
            home: Center(
              child: SizedBox(
                width: 320,
                height: 480,
                child: RepaintBoundary(
                  key: boundary,
                  child: SettingsLeapDialogNavigator(
                    child: Builder(
                      builder: (context) => GestureDetector(
                        onTap: () => SettingsLeapDialogNavigator.maybePush(
                          context,
                          const SizedBox.expand(key: Key('detail')),
                        ),
                        child: const ColoredBox(color: Colors.red),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        Future<void> checkTransition() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
          final detail = tester.getRect(find.byKey(const Key('detail')));
          final bounds = tester.getRect(find.byKey(boundary));
          expect(detail.left, inExclusiveRange(bounds.left, bounds.right));
          final sample = detail.intersect(bounds).center - bounds.topLeft;
          final layer = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(boundary),
          );
          await tester.runAsync(() async {
            final image = await layer.toImage();
            final bytes = await image.toByteData();
            final pixel = sample.dy.floor() * image.width + sample.dx.floor();
            image.dispose();
            expect(bytes!.getUint32(pixel * 4), 0x123456FF);
          });
          await tester.pumpAndSettle();
        }

        await tester.tap(find.byKey(boundary));
        await checkTransition();
        Navigator.of(tester.element(find.byKey(const Key('detail')))).pop();
        await checkTransition();
      },
    );
  }

  testWidgets('settings pages stay within the dialog', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tree = SettingsLeapTree<int>({
      'inputs': SettingsLeapPage(
        displayName: (context) => 'Inputs',
        sections: {
          'links': SettingsLeapSection(
            settings: [
              SettingsLeapActionSetting<int>(
                displayName: (context) => 'More',
                onTap: (context) {
                  expect(
                    SettingsLeapDialogNavigator.maybePush(
                      context,
                      const Scaffold(body: Text('More settings')),
                    ),
                    isTrue,
                  );
                },
              ),
            ],
          ),
        },
      ),
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSettingsLeapDialog<void>(
                context: context,
                child: SettingsLeapView<int>(
                  tree: tree,
                  state: 0,
                  isDialog: true,
                ),
              ),
              child: const Text('Open settings'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SettingsLeapPageTile<int>));
    await tester.pumpAndSettle();

    final dialogRect = tester.getRect(find.byType(Dialog));
    final pageRect = tester.getRect(
      find.byType(SettingsLeapGeneratedPage<int>),
    );
    expect(dialogRect.contains(pageRect.topLeft), isTrue);
    expect(dialogRect.contains(pageRect.bottomRight), isTrue);
    expect(find.byType(BackButton), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SettingsLeapView<int>), findsOneWidget);

    await tester.tap(find.byType(SettingsLeapPageTile<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.text('More settings'), findsOneWidget);
    expect(find.byType(Dialog), findsOneWidget);
  });
}
