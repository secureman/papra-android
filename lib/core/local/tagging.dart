import '../network/models.dart';
import 'search_text.dart';

/// Whether [rule] matches a document. A rule without conditions matches all.
bool ruleMatches(PapraTaggingRule rule, {required String name, required String content}) {
  if (rule.conditions.isEmpty) return true;
  bool test(PapraTaggingCondition condition) {
    var actual = condition.field == 'content' ? content : name;
    var expected = condition.value;
    if (!condition.isCaseSensitive) {
      actual = normalizeForSearch(actual);
      expected = normalizeForSearch(expected);
    }
    return switch (condition.operator) {
      'equal' => actual == expected,
      'not_equal' => actual != expected,
      'contains' => actual.contains(expected),
      'not_contains' => !actual.contains(expected),
      'starts_with' => actual.startsWith(expected),
      'ends_with' => actual.endsWith(expected),
      _ => false,
    };
  }

  return rule.conditionMatchMode == 'any'
      ? rule.conditions.any(test)
      : rule.conditions.every(test);
}
