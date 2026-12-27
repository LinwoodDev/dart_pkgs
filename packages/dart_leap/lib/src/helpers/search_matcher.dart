/// A match in the original text. Offsets can be passed directly to substring.
class SearchHit {
  final int start, end, errors, similarity;

  const SearchHit(this.start, this.end, this.errors, this.similarity);
}

/// Literal substring search with optional spelling variants and edit tolerance.
///
/// Distances are measured in Unicode code points. A transposition of two
/// adjacent characters counts as one error. Queries longer than 128 code
/// points use literal matching to keep work bounded on large documents.
final class SearchMatcher implements Pattern {
  final bool caseSensitive;
  final bool ignoreAccents;

  /// German alternatives, including decomposed umlauts.
  static const germanSpellings = {
    'ss': 'ß',
    'SS': 'ẞ',
    'ae': 'ä',
    'a\u0308': 'ä',
    'AE': 'Ä',
    'Ae': 'Ä',
    'A\u0308': 'Ä',
    'oe': 'ö',
    'o\u0308': 'ö',
    'OE': 'Ö',
    'Oe': 'Ö',
    'O\u0308': 'Ö',
    'ue': 'ü',
    'u\u0308': 'ü',
    'UE': 'Ü',
    'Ue': 'Ü',
    'U\u0308': 'Ü',
  };

  static final _multilingual = _Spellings(_multilingualPairs(), true);
  static final _folded = _Spellings(_multilingualPairs(), false);

  final Map<int, Map<int, Set<int>>> _spellings;
  bool get normalize => _spellings.isNotEmpty;
  final RegExp _literal;
  final List<int> _query, _baseQuery;
  bool get _literalOnly => _limit == 0 && !normalize && !ignoreAccents;
  final int _limit;
  final List<Set<int>?> _pairs;
  final int _minLength;
  final int _units;

  /// [ignoreAccents] matches common Latin accents against the base letter,
  /// including marks encoded separately. It works independently of [normalize].
  /// [normalize] enables German spellings, œ/oe, æ/ae and common decomposed
  /// Latin accents. Passing [spellingPairs] (e.g. [germanSpellings]) overrides
  /// that preset. Each key must have two Unicode code points and each value
  /// one. Both spellings match in either direction at zero edit cost.
  factory SearchMatcher(
    String query, {
    bool caseSensitive = false,
    bool fuzzy = false,
    int? tolerancePercent,
    bool normalize = false,
    bool ignoreAccents = false,
    Map<String, String>? spellingPairs,
  }) {
    if (ignoreAccents && query.runes.length > 128) ignoreAccents = false;
    final input = query.runes.iterator;
    final runes = <int>[];
    while (input.moveNext()) {
      runes.add(_readRune(input, caseSensitive, ignoreAccents));
    }
    final length = runes.length;
    final limit = !fuzzy || length > 128
        ? 0
        : tolerancePercent != null
        ? length * tolerancePercent.clamp(0, 99) ~/ 100
        : switch (length) {
            <= 3 => 0,
            <= 7 => 1,
            <= 12 => 2,
            _ => length ~/ 5,
          };
    final variants = length > 128
        ? null
        : spellingPairs != null
        ? _Spellings(spellingPairs.entries, caseSensitive)
        : !normalize
        ? null
        : caseSensitive
        ? _multilingual
        : _folded;
    final pairs = [
      if (variants != null)
        for (var i = 1; i < length; i++)
          variants.pairs[runes[i - 1]]?[runes[i]],
    ];
    // Each edit or paired spelling can shorten the text by one rune.
    final alternatives = pairs.nonNulls.length;
    final usePairs =
        variants != null &&
        (alternatives > 0 || runes.any(variants.targets.contains));
    // Don't end a literal match between a letter and its combining mark.
    final boundary =
        !ignoreAccents && (variants == null || variants.pairs.isEmpty)
        ? ''
        : r'(?![\u0300-\u036f])';
    return SearchMatcher._(
      caseSensitive,
      ignoreAccents,
      usePairs ? variants.pairs : const {},
      RegExp(
        RegExp.escape(query) + boundary,
        caseSensitive: caseSensitive,
        unicode: true,
      ),
      runes,
      limit,
      pairs,
      length - limit - alternatives,
      query.length,
    );
  }

  SearchMatcher._(
    this.caseSensitive,
    this.ignoreAccents,
    this._spellings,
    this._literal,
    this._query,
    this._limit,
    this._pairs,
    this._minLength,
    this._units,
  ) : _baseQuery = ignoreAccents
          ? _query.map(_base).toList(growable: false)
          : _query;

  /// Returns the best occurrence, preferring literal text over variants.
  SearchHit? best(String text) {
    if (_query.isEmpty) return null;
    final literal = _literal.firstMatch(text);
    if (literal != null) return SearchHit(literal.start, literal.end, 0, 100);
    if (_literalOnly) return null;
    SearchHit? result;
    for (final hit in _scan(text, 0)) {
      if (hit.errors == 0) return hit;
      if (result == null || hit.errors < result.errors) result = hit;
    }
    return result;
  }

  @override
  Iterable<Match> allMatches(String string, [int start = 0]) sync* {
    if (_query.isEmpty) return;
    if (_literalOnly) {
      yield* _literal.allMatches(string, start);
      return;
    }
    for (final hit in _scan(string, start)) {
      yield _SearchMatch(this, string, hit);
    }
  }

  @override
  Match? matchAsPrefix(String string, [int start = 0]) {
    if (_query.isEmpty) return null;
    final literal = _literal.matchAsPrefix(string, start);
    if (literal != null || _literalOnly) return literal;
    final hit = _scan(string, start, anchored: true).firstOrNull;
    return hit == null ? null : _SearchMatch(this, string, hit);
  }

  // Optimal string alignment with a free prefix. Keep only the rows needed
  // for edits and adjacent transpositions, plus the corresponding offsets.
  Iterable<SearchHit> _scan(
    String text,
    int start, {
    bool anchored = false,
  }) sync* {
    final n = _query.length;
    final it = RuneIterator.at(text, start);
    if (text.length - start < _minLength) return;
    var previous = _Row(n, start), older = _Row(n, start), row = _Row(n, start);
    var last = -1, lastBase = -1;
    SearchHit? pending;
    var nextStart = start;
    while (it.moveNext()) {
      final c = _readRune(it, caseSensitive, ignoreAccents);
      final end = it.rawIndex + it.currentSize;
      final base = ignoreAccents ? _base(c) : c;
      final pair = _spellings[last]?[c];
      row.cost[0] = anchored ? previous.cost[0] + 1 : 0;
      row.offset[0] = anchored ? start : end;
      for (var j = 1; j <= n; j++) {
        final q = _query[j - 1];
        var cost = previous.cost[j - 1] + (_baseQuery[j - 1] == base ? 0 : 1);
        var offset = previous.offset[j - 1];
        if (previous.cost[j] + 1 < cost) {
          cost = previous.cost[j] + 1;
          offset = previous.offset[j];
        }
        if (row.cost[j - 1] + 1 < cost) {
          cost = row.cost[j - 1] + 1;
          offset = row.offset[j - 1];
        }
        if (j > 1 &&
            lastBase == _baseQuery[j - 1] &&
            base == _baseQuery[j - 2] &&
            older.cost[j - 2] + 1 < cost) {
          cost = older.cost[j - 2] + 1;
          offset = older.offset[j - 2];
        }
        // Keep the original rune count for scoring. For example, ß -> .
        // costs one error even when ß and ss are considered equivalent.
        if (pair != null && pair.contains(q) && older.cost[j - 1] < cost) {
          cost = older.cost[j - 1];
          offset = older.offset[j - 1];
        }
        if (normalize && j > 1) {
          final queryPair = _pairs[j - 2];
          if (queryPair != null &&
              queryPair.contains(c) &&
              previous.cost[j - 2] < cost) {
            cost = previous.cost[j - 2];
            offset = previous.offset[j - 2];
          }
          // Both forms can span two runes, e.g. ue and u + diaeresis.
          if (pair != null &&
              queryPair != null &&
              older.cost[j - 2] < cost &&
              pair.any(queryPair.contains)) {
            cost = older.cost[j - 2];
            offset = older.offset[j - 2];
          }
        }
        row.cost[j] = cost;
        row.offset[j] = offset;
      }

      final errors = row.cost[n];
      final from = row.offset[n];
      if (pending != null &&
          (pending.errors == 0 ||
              it.rawIndex - pending.end > 4 * n ||
              (errors <= _limit && from >= pending.end))) {
        yield pending;
        nextStart = pending.end;
        if (anchored) return;
        pending = null;
      }
      if (errors <= _limit &&
          from >= nextStart &&
          !(_pairs.isNotEmpty &&
              end < text.length &&
              _combiningMark(text.codeUnitAt(end))) &&
          (pending == null ||
              errors < pending.errors ||
              (errors == pending.errors &&
                  from == pending.start &&
                  end - from <= _units &&
                  c > 32))) {
        pending = SearchHit(
          from,
          end,
          errors,
          (100 * (n - errors) / n).round(),
        );
      }
      if (anchored && row.cost[0] > n * 2 + _limit) break;
      last = c;
      lastBase = base;
      final next = older;
      older = previous;
      previous = row;
      row = next;
    }
    if (pending != null) yield pending;
  }
}

final _accentBases = {
  for (final entry in _multilingualPairs())
    if (_combiningMark(entry.key.codeUnitAt(1)))
      entry.value.codeUnitAt(0): entry.key.codeUnitAt(0),
};

int _base(int rune) => _accentBases[rune] ?? rune;

// Consume a decomposed accent with its base so a hit spans the original
// characters. Preserve the composed letter for spelling pairs such as ü/ue.
int _readRune(RuneIterator it, bool caseSensitive, bool ignoreAccents) {
  final c = caseSensitive ? it.current : _lower(it.current);
  if (!ignoreAccents) return c;
  final next = it.rawIndex + it.currentSize;
  if (next == it.string.length) return c;
  final mark = it.string.codeUnitAt(next);
  if (!_combiningMark(mark)) return c;
  final letter = SearchMatcher._multilingual.pairs[c]?[mark]?.first;
  if (letter == null) return c;
  it.moveNext();
  return letter;
}

bool _combiningMark(int codeUnit) => codeUnit >= 0x300 && codeUnit <= 0x36f;

Iterable<MapEntry<String, String>> _multilingualPairs() sync* {
  yield* SearchMatcher.germanSpellings.entries;
  yield* const {
    'oe': 'œ',
    'Oe': 'Œ',
    'OE': 'Œ',
    'ae': 'æ',
    'Ae': 'Æ',
    'AE': 'Æ',
  }.entries;

  // Each pair lists the base letter followed by the composed character.
  const accents = {
    '\u0300': 'aàeèiìoòuù',
    '\u0301': 'aácćeéiílĺnńoórŕsśuúyýzź',
    '\u0302': 'aâcĉeêgĝhĥiîjĵoôsŝuûwŵyŷ',
    '\u0303': 'aãiĩnñoõuũ',
    '\u0304': 'aāeēiīoōuū',
    '\u0306': 'aăgğuŭ',
    '\u0307': 'eėzż',
    '\u0308': 'eëiïyÿ',
    '\u030a': 'aåuů',
    '\u030b': 'oőuű',
    '\u030c': 'cčdďeělľnňrřsštťzž',
    '\u0326': 'sștț',
    '\u0327': 'cçgģkķlļnņsştţ',
    '\u0328': 'aąeęiįuų',
  };
  for (final entry in accents.entries) {
    final letters = entry.value;
    for (var i = 0; i < letters.length; i += 2) {
      final key = letters[i] + entry.key;
      final value = letters[i + 1];
      yield MapEntry(key, value);
      yield MapEntry(key.toUpperCase(), value.toUpperCase());
    }
  }
}

class _Spellings {
  // For example, oe can match either ö or œ. Those two stay distinct.
  final pairs = <int, Map<int, Set<int>>>{};
  final targets = <int>{};

  _Spellings(Iterable<MapEntry<String, String>> entries, bool caseSensitive) {
    int fold(int rune) => caseSensitive ? rune : _lower(rune);
    for (final entry in entries) {
      final pair = entry.key.runes;
      final value = entry.value.runes;
      if (pair.length != 2 || value.length != 1) {
        throw ArgumentError.value(
          entry,
          'spellingPairs',
          'Expected two code points mapped to one',
        );
      }
      final target = fold(value.single);
      final next = pairs[fold(pair.first)] ??= {};
      (next[fold(pair.last)] ??= {}).add(target);
      targets.add(target);
    }
  }
}

class _Row {
  final List<int> cost, offset;

  _Row(int n, int start)
    : cost = List.generate(n + 1, (i) => i, growable: false),
      offset = List.filled(n + 1, start);
}

int _lower(int rune) => rune < 128
    ? (rune >= 65 && rune <= 90 ? rune + 32 : rune)
    : String.fromCharCode(rune).toLowerCase().runes.first;

final class _SearchMatch implements Match {
  _SearchMatch(this.pattern, this.input, this.hit);

  @override
  final SearchMatcher pattern;
  @override
  final String input;
  final SearchHit hit;
  @override
  int get start => hit.start;
  @override
  int get end => hit.end;
  @override
  int get groupCount => 0;
  @override
  String group(int group) {
    if (group != 0) throw RangeError.index(group, this, 'group', null, 1);
    return input.substring(start, end);
  }

  @override
  String operator [](int group) => this.group(group);
  @override
  List<String> groups(List<int> groupIndices) =>
      groupIndices.map(group).toList();
}
