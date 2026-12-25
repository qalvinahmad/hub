final _rules = <(RegExp, String Function(Match))>[
  // JSON web tokens.
  (RegExp(r'\beyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]*'), (_) => '[hidden]'),
  // "Authorization: Bearer ..." and similar.
  (
    RegExp(r'\b(Bearer|Basic)\s+[\w.~+/=-]{8,}', caseSensitive: false),
    (m) => '${m[1]} [hidden]',
  ),
  // key=value and "key": "value" with a telling name.
  (
    RegExp(
      r'''(["']?[\w-]*(?:password|passwd|secret|api[_-]?key|access[_-]?key|token|cookie|otp)["']?\s*[:=]\s*)("[^"]*"|'[^']*'|[^\s,;&})\]]+)''',
      caseSensitive: false,
    ),
    (m) => '${m[1]}[hidden]',
  ),
  // Well-known key formats.
  (
    RegExp(
      r'\b(?:AIza[\w-]{30,}|gh[pousr]_\w{30,}|github_pat_\w{30,}|'
      r'sk-[\w-]{20,}|sk_(?:live|test)_\w{16,}|xox[abprs]-[\w-]{10,}|'
      r'AKIA[A-Z0-9]{16})\b',
    ),
    (_) => '[hidden]',
  ),
  // user:password@host
  (RegExp(r'(://[^/\s:@]+:)[^/\s@]+@'), (m) => '${m[1]}[hidden]@'),
];

/// Hides credentials in log text before it reaches an agent. It knows common
/// formats only; an app that logs secrets in its own format still leaks them.
String redact(String text) {
  var result = text;
  for (final (pattern, replace) in _rules) {
    result = result.replaceAllMapped(pattern, replace);
  }
  return result;
}
