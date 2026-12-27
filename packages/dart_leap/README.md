# Dart Leap

> Helper functions for Dart.

## Search

`SearchMatcher` implements `Pattern` and returns offsets in the original string.
Call `best` to get the closest substring and its edit count.

```dart
final matcher = SearchMatcher('Straße', fuzzy: true, normalize: true);
print(matcher.best('Stra.e')?.similarity); // 83
print('Strasse'.contains(matcher)); // true
```

Use `tolerancePercent` to override the automatic error allowance.
With `normalize: true`, German spelling variants, the ligatures œ/oe and
æ/ae, and common Latin accents written with combining marks match without
an edit penalty. For example, `oe` matches both `ö` and `œ`. Searching for
`ö` still distinguishes it from `œ`. Accents remain significant in words
such as `año` and `ano`. Queries over 128 code points use literal matching.

Pass `spellingPairs: SearchMatcher.germanSpellings` to enable only the German
variants, or supply your own mappings, such as `spellingPairs: {'oe': 'œ'}`.
Each two-code-point spelling matches its single character in either direction.

Enable `ignoreAccents: true` to match common Latin accents against their
base letters. For example, `ano` then matches `año`, including a separately
encoded tilde. This option works independently of `normalize` and `fuzzy`
and respects `caseSensitive`.
