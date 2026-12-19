# Settings Leap

> Flutter settings framework for building searchable, expandable settings views

## Features

* 🚀 Model settings as a tree of pages, sections, and entries
* 🔎 Search pages, sections, descriptions, and custom keywords
* 🎨 Keep full control over localization, icons, actions, and custom page bodies
* 🧩 Use built-in boolean, enum, list, multi-select, action, and custom settings
* 📱 Responsive Material layout for compact and wide screens

## Getting started

Add the package to your project using a git dependency.

```yaml
dependencies:
  settings_leap:
    git:
      url: https://github.com/LinwoodDev/dart_pkgs.git
      path: packages/settings_leap
```

## Usage

Create a settings tree, pass your app state to it, and render it with `SettingsLeapView`.

```dart
import 'package:flutter/material.dart';
import 'package:settings_leap/settings_leap.dart';

enum SyncMode { off, manual, automatic }

class AppSettings {
  const AppSettings({required this.darkMode, required this.syncMode});

  final bool darkMode;
  final SyncMode syncMode;
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.settings});

  final AppSettings settings;

  @override
  Widget build(BuildContext context) {
    final tree = SettingsLeapTree<AppSettings>({
      'general': SettingsLeapPage(
        displayName: (context) => 'General',
        icon: Icons.settings,
        sections: {
          'appearance': SettingsLeapSection(
            displayName: (context) => 'Appearance',
            settings: [
              SettingsLeapBoolSetting(
                id: 'darkMode',
                displayName: (context) => 'Dark mode',
            description: 'Use a darker color scheme.',
                read: (state) => state.darkMode,
                write: (context, value) {
                  // Update your app state here.
                },
              ),
            ],
          ),
          'sync': SettingsLeapSection(
            displayName: (context) => 'Sync',
            settings: [
              SettingsLeapEnumSetting<AppSettings, SyncMode>(
                id: 'syncMode',
                displayName: (context) => 'Sync mode',
                keywords: const ['cloud', 'backup'],
                values: SyncMode.values,
                read: (state) => state.syncMode,
                write: (context, value) {
                  // Update your app state here.
                },
                valueLabel: (context, value) => switch (value) {
                  SyncMode.off => 'Off',
                  SyncMode.manual => 'Manual',
                  SyncMode.automatic => 'Automatic',
                },
                valueDescription: (context, value) => switch (value) {
                  SyncMode.off => 'Never sync automatically.',
                  SyncMode.manual => 'Sync only when requested.',
                  SyncMode.automatic => 'Keep data synced in the background.',
                },
              ),
            ],
          ),
        },
      ),
    }, appBarBuilder: _buildSettingsAppBar);
    });

    return SettingsLeapView(
      tree: tree,
      state: settings,
      title: (context) => 'Settings',
      searchHint: (context) => 'Search settings',
    );
  }
}

PreferredSizeWidget _buildSettingsAppBar(
  BuildContext context,
  AppSettings settings,
  bool inView,
  Widget title,
  List<Widget>? actions,
) {
  return AppBar(
    title: title,
    actions: actions,
    automaticallyImplyLeading: !inView,
  );
}
```

## Custom entries

Use `SettingsLeapActionSetting` for tap actions and `SettingsLeapCustomSetting` when a setting needs its own widget.

```dart
SettingsLeapActionSetting<AppSettings>(
  displayName: (context) => 'Reset settings',
  icon: Icons.restore,
  onTap: (context) {
    // Reset your settings here.
  },
);
```

## Dynamic options

Use `SettingsLeapListSetting` when options come from dynamic data with stable ids and display names.

```dart
SettingsLeapListSetting<AppSettings, String>(
  id: 'workspace',
  displayName: (context) => 'Workspace',
  options: [
    SettingsLeapOption(
      id: 'personal',
      value: 'personal',
      displayName: (context) => 'Personal',
        description: 'Only visible to you.',
    ),
    SettingsLeapOption(
      id: 'team',
      value: 'team',
      displayName: (context) => 'Team',
        description: 'Shared with collaborators.',
    ),
  ],
  read: (state) => 'personal',
  write: (context, value) {
    // Update your app state here.
  },
);
```

## Multiple selections

Use `SettingsLeapMultiSelectSetting` for independent options. Its checkbox sheet
stays open while selecting options, and supports an empty selection. Each option
is searchable and points back to its owning setting.

```dart
SettingsLeapMultiSelectSetting<AppSettings, String>(
  id: 'controls',
  displayName: (context) => 'Camera controls',
  options: [
    SettingsLeapOption(id: 'slider', value: 'slider', displayName: (context) => 'Slider'),
    SettingsLeapOption(id: 'input', value: 'input', displayName: (context) => 'Text field'),
    SettingsLeapOption(id: 'buttons', value: 'buttons', displayName: (context) => 'Buttons'),
  ],
  read: (state) => state.controls,
  write: (context, values) { /* Update your app state. */ },
  emptySelectionLabel: (context) => 'Reset only',
);
```

## Dialogs and existing pages

Use the dialog navigator to keep the current screen open behind settings.
The view switches to a single column below 800 logical pixels in dialogs and
600 on standalone screens. Set `compactWidth` to override the breakpoint.

```dart
await showSettingsLeapDialog<void>(
  context: context,
  child: SettingsLeapView(tree: tree, state: settings, isDialog: true),
);
```

You can reuse existing page widgets alongside generated pages. For example,
an app with a `SettingsView` enum can build its tree from the enum values.

```dart
final tree = SettingsLeapTree<AppSettings>({
  for (final view in SettingsView.values)
    view.name: SettingsLeapPage(
      displayName: view.getLocalizedName,
      icon: view.icon.light,
      builder: (context, state, inView) => view.buildContent(inView: inView),
    ),
});
```

Custom pages provide their own app bar. Allow a back button when the nested
navigator can pop. For custom links, `SettingsLeapDialogNavigator.maybePush(context, page)`
returns false outside the dialog so the app can use its own router.

## Routing

Register each page from `tree.pageIds`, including nested pages. The router
stays in the app. For example, with go_router use the following child routes
under `/settings`.

```dart
for (final id in tree.pageIds)
  GoRoute(
    path: settingsLeapPagePath(id),
    builder: (context, state) => SettingsDetailsPage(
      id: id,
      focusedId: state.extra is String ? state.extra as String : null,
    ),
  ),
```

Use the same path conversion in the standalone view's `onOpenPage` callback.

```dart
onOpenPage: (context, id, page, focusedId) {
  context.go('/settings/${settingsLeapPagePath(id)}', extra: focusedId);
},
```

Resolve the full ID with `tree.pageById(id)` and pass the page, ID, focus target,
state and `tree.appBarBuilder` to `SettingsLeapGeneratedPage`. Apps using
Material Leap window controls can set `appBarBuilder: settingsLeapWindowAppBar<SettingsCubit, AppSettings>`
once on the tree. A page's own builder takes precedence.

## Search

`SettingsLeapTree` can also be searched manually. Results include the matched node, its id, score, breadcrumb, and optional `focusId`.

```dart
final results = tree.search(context, settings, 'sync');

for (final result in results) {
  debugPrint(result.breadcrumb(context));
}
```
