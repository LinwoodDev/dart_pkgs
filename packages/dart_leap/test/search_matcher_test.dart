import 'package:dart_leap/dart_leap.dart';
import 'package:test/test.dart';

void main() {
  test('scores edits on the matching part of the original line', () {
    final matcher = SearchMatcher('Straße', fuzzy: true, normalize: true);
    for (final word in ['Stra.e', 'Strae', 'Starße', 'Straxße', 'Stra8e']) {
      final text = '📍 Meine $word liegt hier';
      final hit = matcher.best(text)!;
      expect(text.substring(hit.start, hit.end), word);
      expect(hit.errors, 1);
      expect(hit.similarity, 83);
    }
    expect(matcher.best('Str..e'), isNull);
    expect(matcher.best('Stra.e Straße')!.start, 7);
  });

  test('normalizes spelling without losing offsets or case preferences', () {
    final matcher = SearchMatcher('Grüße', normalize: true);
    for (final word in ['GRUESSE', 'Grüße', 'Gru\u0308ße', 'Grüsse']) {
      final hit = matcher.best('🌍 $word!')!;
      expect(hit.errors, 0);
      expect((hit.start, hit.end), (3, 3 + word.length));
    }
    final ascii = SearchMatcher('Gruesse', normalize: true);
    expect(ascii.best('Grüße')!.errors, 0);
    expect(ascii.best('Gru\u0308ße')!.errors, 0);
    expect(SearchMatcher('Grüße').best('Gruesse'), isNull);
    expect(
      SearchMatcher(
        'Grüße',
        normalize: true,
        caseSensitive: true,
      ).best('gruesse'),
      isNull,
    );
  });

  test('multilingual pairs work in both directions with original offsets', () {
    for (final (composed, expanded) in [
      ('cœur', 'coeur'),
      ('œil', 'oeil'),
      ('LÆRE', 'LAERE'),
      ('mañana', 'man\u0303ana'),
      ('café', 'cafe\u0301'),
      ('ação', 'ac\u0327a\u0303o'),
      ('Česko', 'C\u030cesko'),
    ]) {
      for (final (query, text) in [
        (composed, expanded),
        (expanded, composed),
      ]) {
        final matcher = SearchMatcher(
          query,
          normalize: true,
          caseSensitive: true,
        );
        final hit = matcher.best('📍 $text!')!;
        expect((hit.start, hit.end, hit.errors), (3, 3 + text.length, 0));
        expect(matcher.allMatches(text).single[0], text);
        expect(
          matcher.best(
            text == text.toLowerCase()
                ? text.toUpperCase()
                : text.toLowerCase(),
          ),
          isNull,
        );
      }
    }
    expect(SearchMatcher('ŒIL', normalize: true).best('oeil')!.errors, 0);
  });

  test('variants keep distinct accents, letters and the length limit', () {
    for (final (query, text) in [
      ('ano', 'año'),
      ('cafe', 'café'),
      ('cafe', 'cafe\u0301'),
      ('ö', 'œ'),
      ('æ', 'ä'),
      ('o\u0308', 'œ'),
      ('é' * 129, 'é' * 128 + 'e\u0301'),
    ]) {
      expect(
        SearchMatcher(query, normalize: true).best(text),
        isNull,
        reason: query,
      );
    }
    final cafe = SearchMatcher('cafe', normalize: true, fuzzy: true);
    expect(cafe.best('cafe\u0301')!.errors, 1);
    final german = SearchMatcher(
      'oe',
      spellingPairs: SearchMatcher.germanSpellings,
    );
    expect(german.best('œ'), isNull);
    expect(german.best('ö')!.errors, 0);
  });

  test('accent folding is opt-in and keeps original bounds', () {
    final matcher = SearchMatcher('ano', ignoreAccents: true);
    for (final word in ['año', 'AN\u0303O', 'ano']) {
      final hit = matcher.best('🌎 $word')!;
      expect((hit.start, hit.end, hit.errors), (3, 3 + word.length, 0));
    }
    final cafe = SearchMatcher('cafe', ignoreAccents: true);
    const line = 'cafe\u0301 café';
    expect(cafe.matchAsPrefix(line)![0], 'cafe\u0301');
    expect(cafe.allMatches(line).map((m) => m[0]), ['cafe\u0301', 'café']);
    final exactCase = SearchMatcher(
      'Año',
      caseSensitive: true,
      ignoreAccents: true,
    );
    expect(exactCase.best('Ano')!.errors, 0);
    expect(exactCase.best('ano'), isNull);
    expect(
      SearchMatcher('an\u0303o', ignoreAccents: true).best('ano')!.errors,
      0,
    );
    expect(SearchMatcher('ano').best('año'), isNull);
    expect(SearchMatcher('oe', ignoreAccents: true).best('œ'), isNull);
  });

  test('accent folding composes with spelling pairs and fuzzy search', () {
    final matcher = SearchMatcher(
      'Grüße',
      ignoreAccents: true,
      normalize: true,
      fuzzy: true,
    );
    expect(matcher.best('Gruesse')!.errors, 0);
    expect(matcher.best('Grusse')!.errors, 0);
    expect(matcher.best('Gru.e')!.errors, 1);
    expect(
      SearchMatcher('a' * 129, ignoreAccents: true).best('á' * 129),
      isNull,
    );
  });

  test('custom spelling pairs preserve offsets and override the preset', () {
    const pairs = {'oe': 'œ'};
    final matcher = SearchMatcher('cœur', spellingPairs: pairs);
    expect(matcher.matchAsPrefix('COEUR')![0], 'COEUR');
    final reverse = SearchMatcher(
      'coeur',
      spellingPairs: pairs,
      normalize: true,
    );
    expect(reverse.best('cœur')!.end, 4);
    expect(reverse.best('cöur'), isNull);
    expect(
      () => SearchMatcher('a', spellingPairs: {'abc': 'd'}),
      throwsArgumentError,
    );
  });

  test(
    'automatic tolerance counts code points, manual tolerance rounds down',
    () {
      expect(SearchMatcher('a🦋b', fuzzy: true).best('a.b'), isNull);
      expect(SearchMatcher('a🦋bc', fuzzy: true).best('a.bc')!.similarity, 75);
      expect(
        SearchMatcher('abcdefgh', fuzzy: true).best('ab..efgh')!.errors,
        2,
      );
      expect(
        SearchMatcher(
          'Straße',
          fuzzy: true,
          tolerancePercent: 16,
        ).best('Stra.e'),
        isNull,
      );
      expect(
        SearchMatcher(
          'Straße',
          fuzzy: true,
          tolerancePercent: 17,
        ).best('Stra.e')!.errors,
        1,
      );
    },
  );

  test(
    'supports document substring matching and non-overlapping highlights',
    () {
      final matcher = SearchMatcher('test', fuzzy: true);
      const text = '✨ Testtest tes. text';
      expect(text.contains(matcher), isTrue);
      expect(matcher.allMatches(text).map((m) => m[0]), [
        'Test',
        'test',
        'tes.',
        'text',
      ]);
      expect(matcher.matchAsPrefix('xxte.t'), isNull);
      expect(matcher.matchAsPrefix('xxte.t', 2)![0], 'te.t');
      expect(SearchMatcher('a.b').best('a+b'), isNull);
      expect(SearchMatcher('', fuzzy: true).best(text), isNull);
    },
  );
}
