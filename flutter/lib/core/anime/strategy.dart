/// 迷你 XPath 求值器（Kazumi 规则子集）。
///
/// 动漫规则实际用到的表达式形态：
///   //div[@class="search-list"]/ul/li
///   //a/@href
///   ./span/text()
///   (//ul[@class="list"])[1]/li
/// 支持：相对/绝对路径、//、@属性选择、[键='值']/[数字]/[last()] 谓词、
/// text()、@attr 取值。不在子集内的表达式返回空集，不抛异常。
library;
import 'package:xml/xml.dart';

extension XmlMiniXpath on XmlNode {
  /// 求值：返回字符串（text/@attr 结果拼接）或节点序列。
  List<Object> miniXPath(String expr) {
    final normalized = expr.trim();
    if (normalized.isEmpty) return [];
    final tokens = _splitPath(normalized);
    if (tokens == null) return [];

    var current = <XmlNode>[this];
    for (final step in tokens) {
      final next = <XmlNode>[];
      for (final node in current) {
        next.addAll(_step(node, step));
      }
      current = next;
    }
    return current;
  }

  String miniXPathText(String expr) {
    final results = miniXPath(expr);
    return results
        .map((r) => r is XmlText ? r.value.trim() : r.toString())
        .where((s) => s.isNotEmpty)
        .join(' ');
  }
}

/// 把路径切成 step 列表。支持 //。
List<String>? _splitPath(String expr) {
  // 处理 (…) 索引包装：(//a)[2]
  final wrapped = RegExp(r'^\((.+)\)\[(\d+)\]$').firstMatch(expr);
  var body = expr;
  List<String> tail = [];
  if (wrapped != null) {
    body = wrapped.group(1)!;
    tail = ['[${wrapped.group(2)!}]'];
  }
  if (!body.startsWith('/') && !body.startsWith('./') && !body.startsWith('@')) {
    // 相对路径补 ./， Kazumi 规则常省略。
    body = './$body';
  }
  final parts = <String>[];
  var buf = StringBuffer();
  var i = 0;
  var depth = 0;
  while (i < body.length) {
    final ch = body[i];
    if (ch == '[') depth++;
    if (ch == ']') depth--;
    if (ch == '/' && depth == 0) {
      final s = buf.toString();
      if (s.isNotEmpty) parts.add(s);
      buf = StringBuffer();
    } else {
      buf.write(ch);
    }
    i++;
  }
  final last = buf.toString();
  if (last.isNotEmpty) parts.add(last);
  if (tail.isNotEmpty) parts.addAll(tail);
  return parts;
}

/// 单步求值。
List<XmlNode> _step(XmlNode node, String rawStep) {
  // @attr：直接取属性值。
  if (rawStep.startsWith('@')) {
    final attr = (node is XmlElement)
        ? node.getAttributeNode(rawStep.substring(1))
        : null;
    return attr == null ? [] : [attr];
  }
  if (rawStep == '.') return [node];
  if (rawStep.startsWith('text()')) return [node];

  // 分离谓词。
  String step = rawStep;
  final predicates = <String>[];
  while (true) {
    final open = step.indexOf('[');
    if (open < 0) break;
    final close = step.lastIndexOf(']');
    if (close <= open) break;
    predicates.add(step.substring(open + 1, close));
    step = step.substring(0, open) + step.substring(close + 1);
  }

  final descendants = step.startsWith('//');
  if (descendants) step = step.substring(2);
  step = step.replaceAll('//', '');

  var candidates = <XmlNode>[];
  if (descendants) {
    candidates = node.descendantElements.toList();
  } else if (node is XmlElement) {
    candidates = node.childElements.toList();
  } else if (node is XmlDocument) {
    candidates = node.childElements.toList();
  }

  if (step.isNotEmpty && step != '*') {
    candidates = candidates
        .where((e) => e is XmlElement && e.name.local == step)
        .toList();
  }

  for (final pred in predicates) {
    final p = pred.trim();
    final numeric = int.tryParse(p);
    if (numeric != null) {
      if (candidates.length >= numeric && numeric >= 1) {
        candidates = [candidates[numeric - 1]];
      } else {
        candidates = [];
      }
      continue;
    }
    if (p == 'last()') {
      if (candidates.isNotEmpty) candidates = [candidates.last];
      continue;
    }
    // [@attr='value'] / [text()='value'] / [@attr]
    final eq = RegExp(r'''^(.+?)\s*=\s*['"](.+?)['"]$''').firstMatch(p);
    if (eq != null) {
      final key = eq.group(1)!.trim();
      final value = eq.group(2)!;
      candidates = candidates.where((e) {
        if (key.startsWith('@')) {
          return (e.getAttribute(key.substring(1)) ?? '') == value;
        }
        if (key == 'text()') {
          return e.innerText.trim() == value;
        }
        return false;
      }).toList();
      continue;
    }
    if (p.startsWith('@')) {
      candidates = candidates
          .where((e) => e.getAttribute(p.substring(1)) != null)
          .toList();
      continue;
    }
    // [子元素] 存在性谓词。
    candidates =
        candidates.where((e) => e.childElements.any((c) => c.name.local == p)).toList();
  }

  // text() 终结：返回文本节点。
  if (rawStep.endsWith('text()') && candidates.isNotEmpty) {
    return candidates
        .expand((e) => e.children.whereType<XmlText>())
        .cast<XmlNode>()
        .toList();
  }
  return candidates;
}

/// JSONPath 子集（Kazumi API 规则常用）：
///   $.list[*].name  $.data.videos[0].title  $..url  $.a.b
List<Object?> miniJsonPath(Object? root, String expr) {
  var path = expr.trim();
  if (path.startsWith('\$')) path = path.substring(1);
  final segments = <String>[];
  var buf = StringBuffer();
  var i = 0;
  while (i < path.length) {
    final ch = path[i];
    if (ch == '.') {
      final s = buf.toString();
      if (s.isNotEmpty) segments.add(s);
      buf = StringBuffer();
    } else if (ch == '[') {
      final close = path.indexOf(']', i);
      if (close > i) {
        final inner = path.substring(i + 1, close);
        if (buf.isNotEmpty) {
          segments.add(buf.toString());
          buf = StringBuffer();
        }
        segments.add('[$inner]');
        i = close;
      }
    } else {
      buf.write(ch);
    }
    i++;
  }
  if (buf.isNotEmpty) segments.add(buf.toString());

  var current = <Object?>[root];
  for (final seg in segments) {
    final next = <Object?>[];
    for (final node in current) {
      if (seg == '[*]' || seg.startsWith('[')) {
        if (node is List) {
          final idx = seg.length > 2 ? int.tryParse(seg.substring(1, seg.length - 1)) : null;
          if (idx == null) {
            next.addAll(node);
          } else if (idx >= 0 && idx < node.length) {
            next.add(node[idx]);
          }
        } else if (node is Map && seg == '[*]') {
          next.addAll(node.values);
        }
        continue;
      }
      if (node is Map && node.containsKey(seg)) {
        next.add(node[seg]);
      }
    }
    current = next;
  }
  return current;
}

String miniJsonPathText(Object? root, String expr) {
  final results = miniJsonPath(root, expr);
  return results
      .map((r) => r?.toString() ?? '')
      .where((s) => s.isNotEmpty)
      .join(' ');
}
