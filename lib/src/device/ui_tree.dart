import 'package:xml/xml.dart';

/// A visible element from `uiautomator dump`.
class UiElement {
  UiElement({
    required this.type,
    required this.package,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    this.text = '',
    this.label = '',
    this.id = '',
    this.clickable = false,
    this.scrollable = false,
    this.focused = false,
    this.enabled = true,
    this.checked,
    this.password = false,
  });

  final String type;
  final String package;
  final String text;
  final String label;
  final String id;
  final int left, top, right, bottom;
  final bool clickable, scrollable, focused, enabled, password;

  /// Null when the element cannot be checked.
  final bool? checked;

  int get x => (left + right) ~/ 2;
  int get y => (top + bottom) ~/ 2;

  Map<String, Object?> toJson() => {
    'type': type.split('.').last,
    if (text.isNotEmpty) 'text': password ? '[hidden]' : text,
    if (label.isNotEmpty) 'label': label,
    if (id.isNotEmpty) 'id': id,
    'x': x,
    'y': y,
    'bounds': [left, top, right, bottom],
    if (clickable) 'clickable': true,
    if (scrollable) 'scrollable': true,
    if (focused) 'focused': true,
    if (!enabled) 'enabled': false,
    'checked': ?checked,
  };
}

/// Flattens the dump to elements that carry text or can be used.
List<UiElement> parseUiTree(String source) {
  final elements = <UiElement>[];
  for (final node in XmlDocument.parse(source).findAllElements('node')) {
    String attr(String name) => node.getAttribute(name) ?? '';
    bool flag(String name) => attr(name) == 'true';

    final bounds = RegExp(
      r'^\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]$',
    ).firstMatch(attr('bounds'));
    if (bounds == null) continue;
    final [left, top, right, bottom] = [
      for (var i = 1; i <= 4; i++) int.parse(bounds[i]!),
    ];
    if (right <= left || bottom <= top) continue;

    final text = attr('text');
    final label = attr('content-desc').isEmpty
        ? attr('hint')
        : attr('content-desc');
    final id = attr('resource-id');
    final useful =
        text.isNotEmpty ||
        label.isNotEmpty ||
        id.isNotEmpty ||
        flag('clickable') ||
        flag('scrollable') ||
        flag('checkable');
    if (!useful) continue;

    elements.add(
      UiElement(
        type: attr('class'),
        package: attr('package'),
        text: text,
        label: label,
        id: id,
        left: left,
        top: top,
        right: right,
        bottom: bottom,
        clickable: flag('clickable'),
        scrollable: flag('scrollable'),
        focused: flag('focused'),
        enabled: attr('enabled') != 'false',
        checked: flag('checkable') ? flag('checked') : null,
        password: flag('password'),
      ),
    );
  }
  return elements;
}

/// Finds elements by visible text or label, and by resource id. An exact
/// match wins over a partial one, and a clickable element over a plain one.
List<UiElement> findElements(
  List<UiElement> elements, {
  String? text,
  String? id,
}) {
  final needle = text?.trim().toLowerCase();
  int? score(UiElement e) {
    if (id != null && e.id != id && !e.id.endsWith('/$id')) return null;
    var result = e.clickable ? 0 : 1;
    if (needle != null) {
      final values = [e.text.toLowerCase(), e.label.toLowerCase()];
      if (values.any((v) => v.trim() == needle)) {
        // Exact.
      } else if (values.any((v) => v.contains(needle))) {
        result += 2;
      } else {
        return null;
      }
    }
    return result;
  }

  final scored = [
    for (final (i, e) in elements.indexed)
      if (score(e) case final s?) (score: s, order: i, element: e),
  ];
  scored.sort(
    (a, b) => a.score != b.score
        ? a.score.compareTo(b.score)
        : a.order.compareTo(b.order),
  );
  return [for (final s in scored) s.element];
}
