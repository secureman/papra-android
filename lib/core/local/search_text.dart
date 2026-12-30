/// Normalizes text so search ignores case, French accents and the usual
/// Arabic spelling variations (harakat, tatweel, alef/yaa/taa marbuta forms).
String normalizeForSearch(String input) {
  final out = StringBuffer();
  for (final rune in input.toLowerCase().runes) {
    // Harakat, superscript alef, tatweel and combining accents.
    if ((rune >= 0x064B && rune <= 0x065F) ||
        rune == 0x0670 ||
        rune == 0x0640 ||
        (rune >= 0x0300 && rune <= 0x036F)) {
      continue;
    }
    final char = String.fromCharCode(rune);
    out.write(_folds[char] ?? char);
  }
  return out.toString();
}

const _folds = {
  'أ': 'ا', 'إ': 'ا', 'آ': 'ا', 'ٱ': 'ا', 'ى': 'ي', 'ة': 'ه',
  'à': 'a', 'â': 'a', 'ä': 'a', 'ç': 'c', 'é': 'e', 'è': 'e', 'ê': 'e',
  'ë': 'e', 'î': 'i', 'ï': 'i', 'ô': 'o', 'ö': 'o', 'ù': 'u', 'û': 'u',
  'ü': 'u', 'ÿ': 'y', 'œ': 'oe', 'æ': 'ae',
};
