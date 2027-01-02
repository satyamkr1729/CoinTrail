import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

/// Zero-width and blank characters that senders use as padding, for use inside
/// a RegExp character class. Some also shape emoji and scripts such as Hindi,
/// so remove them only from lines without visible text.
const invisibleCharacters =
    r'\u00ad\u034f\u061c\u180e\u200b-\u200f\u2060-\u2064\u2800\u3164\ufeff';

/// Everything that can fill a line without visible text, except newlines.
const blankCharacters =
    r' \t\v\f\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000'
    '$invisibleCharacters';

class MailHeader {
  const MailHeader({
    this.id,
    required this.sender,
    required this.subject,
    this.date,
    this.sentOffsetMinutes,
    this.receivedAt,
  });

  factory MailHeader.parse(String? id, List<int> bytes) {
    final headers = _headers(_rawText(bytes));
    final from = _decodeUtf8Header(headers['from'] ?? '');
    final angleAddress = RegExp(r'<([^<>]+)>').firstMatch(from)?.group(1);
    final address = RegExp(
      r"[\w\p{L}\p{M}\p{N}.!#$%&'*+/=?^_{}|~\x60-]+"
      r"@[\w\p{L}\p{M}\p{N}.-]+",
      unicode: true,
    ).firstMatch(angleAddress ?? from);
    final sent = _parseDate(headers['date'] ?? '');
    return MailHeader(
      id: id,
      sender: address?.group(0)?.toLowerCase() ?? '',
      subject: _decodeHeader(
        _decodeUtf8Header(headers['subject'] ?? '(No subject)'),
      ),
      date: sent?.date,
      sentOffsetMinutes: sent?.offsetMinutes,
    );
  }

  final String? id;
  final String sender;
  final String subject;
  final DateTime? date;
  final int? sentOffsetMinutes;
  final DateTime? receivedAt;
}

class MailMessage {
  const MailMessage({
    required this.header,
    required this.body,
    required this.hash,
  });

  factory MailMessage.parse(String? id, Uint8List bytes) {
    final parts = _bodyParts(_rawText(bytes));
    // Text generated from HTML often keeps the indentation of its source.
    final plain = _tidyLines(parts.plain ?? '')
        .replaceAll(RegExp(r'\n[^\S\n]+'), '\n ');
    return MailMessage(
      header: MailHeader.parse(id, bytes),
      body: plain.isNotEmpty ? plain : htmlToPlainText(parts.html ?? ''),
      hash: sha256.convert(bytes).toString(),
    );
  }

  final MailHeader header;
  final String body;
  final String hash;
}

String _rawText(List<int> bytes) =>
    latin1.decode(bytes).replaceAll('\r\n', '\n').replaceAll('\r', '\n');

String _decodeUtf8Header(String value) {
  try {
    return utf8.decode(latin1.encode(value));
  } on FormatException {
    return value;
  }
}

Map<String, String> _headers(String raw) {
  final end = raw.indexOf('\n\n');
  final lines = (end == -1 ? raw : raw.substring(0, end))
      .replaceAll(RegExp(r'\n[ \t]+'), ' ')
      .split('\n');
  final result = <String, String>{};
  for (final line in lines) {
    final separator = line.indexOf(':');
    if (separator > 0) {
      result.putIfAbsent(
        line.substring(0, separator).toLowerCase(),
        () => line.substring(separator + 1).trim(),
      );
    }
  }
  return result;
}

({DateTime date, int? offsetMinutes})? _parseDate(String date) {
  final match = RegExp(
    r'(\d{1,2})\s+([a-z]{3})\s+(\d{2,4})\s+(\d\d):(\d\d)(?::(\d\d))?\s+([+-]\d{4}|[a-z]{2,3})(?![a-z0-9])',
    caseSensitive: false,
  ).firstMatch(date);
  if (match == null) return null;
  const months = [
    'jan',
    'feb',
    'mar',
    'apr',
    'may',
    'jun',
    'jul',
    'aug',
    'sep',
    'oct',
    'nov',
    'dec',
  ];
  final month = months.indexOf(match[2]!.toLowerCase()) + 1;
  if (month == 0) return null;

  final zone = match[7]!.toUpperCase();
  final int offset;
  if (zone.length == 5) {
    final offsetHours = int.parse(zone.substring(1, 3));
    final offsetMinutes = int.parse(zone.substring(3));
    if (offsetHours > 23 || offsetMinutes > 59) return null;
    offset = (offsetHours * 60 + offsetMinutes) * (zone[0] == '-' ? -1 : 1);
  } else {
    const zoneOffsets = {
      'UT': 0,
      'UTC': 0,
      'GMT': 0,
      'EDT': -240,
      'EST': -300,
      'CDT': -300,
      'CST': -360,
      'MDT': -360,
      'MST': -420,
      'PDT': -420,
      'PST': -480,
    };
    final namedOffset = zoneOffsets[zone];
    if (namedOffset == null) return null;
    offset = namedOffset;
  }

  final yearDigits = match[3]!;
  final number = int.parse(yearDigits);
  final year = switch (yearDigits.length) {
    2 when number < 50 => number + 2000,
    2 || 3 => number + 1900,
    _ => number,
  };
  final day = int.parse(match[1]!);
  final hour = int.parse(match[4]!);
  final minute = int.parse(match[5]!);
  final second = int.parse(match[6] ?? '0');
  if (day == 0 || day > 31 || hour > 23 || minute > 59 || second > 60) {
    return null;
  }
  final wallClock = DateTime.utc(year, month, day, hour, minute);
  if (wallClock.day != day) return null;
  return (
    date: wallClock.add(Duration(seconds: second, minutes: -offset)),
    // The Date header represents a UTC instant but says nothing about the
    // sender's local time zone when its offset is explicitly unknown.
    offsetMinutes: zone == '-0000' ? null : offset,
  );
}

String _decodeHeader(String value) {
  final encoded = RegExp(
    r'=\?([^? ]+)\?([bq])\?([^?]*)\?=',
    caseSensitive: false,
  );
  final joined = value.replaceAllMapped(
    RegExp(r'(\?=)\s+(?==\?)'),
    (match) => match[1]!,
  );
  return joined.replaceAllMapped(encoded, (match) {
    try {
      final bytes = match[2]!.toLowerCase() == 'b'
          ? base64.decode(base64.normalize(match[3]!))
          : _quotedPrintable(match[3]!.replaceAll('_', ' '));
      return _decodeCharset(bytes, match[1]);
    } on FormatException {
      return match[0]!;
    }
  });
}

({String? plain, String? html}) _bodyParts(String raw, [int depth = 0]) {
  if (depth >= 20) return (plain: null, html: null);
  final split = raw.indexOf('\n\n');
  if (split == -1) return (plain: null, html: null);
  final headers = _headers(raw);
  final contentType = headers['content-type'] ?? 'text/plain';
  final type = contentType.split(';').first.trim().toLowerCase();
  final disposition = headers['content-disposition'] ?? '';
  if (disposition.toLowerCase().startsWith('attachment') ||
      _parameter(disposition, 'filename') != null ||
      _parameter(contentType, 'name') != null) {
    return (plain: null, html: null);
  }

  final body = raw.substring(split + 2);
  if (type.startsWith('multipart/')) {
    final boundary = _parameter(contentType, 'boundary');
    if (boundary == null) return (plain: null, html: null);
    final marker = RegExp(
      '^--${RegExp.escape(boundary)}(--)?[ \\t]*\$',
      multiLine: true,
    );
    String? plain;
    String? formatted;
    int? start;
    for (final delimiter in marker.allMatches(body)) {
      if (start != null) {
        final part = _bodyParts(
          body.substring(start, delimiter.start),
          depth + 1,
        );
        if (part.plain?.trim().isNotEmpty ?? false) plain ??= part.plain;
        if (part.html?.trim().isNotEmpty ?? false) formatted ??= part.html;
      }
      if (delimiter[1] != null) break;
      start = delimiter.end + 1;
    }
    return (plain: plain, html: formatted);
  }
  if (type != 'text/plain' && type != 'text/html') {
    return (plain: null, html: null);
  }
  final List<int> bytes;
  try {
    bytes = switch (headers['content-transfer-encoding']
        ?.trim()
        .toLowerCase()) {
      'base64' => base64.decode(
        base64.normalize(body.replaceAll(RegExp(r'\s'), '')),
      ),
      'quoted-printable' => _quotedPrintable(body),
      _ => latin1.encode(body),
    };
  } on FormatException {
    return (plain: null, html: null);
  }
  final value = _decodeCharset(
    bytes,
    _parameter(contentType, 'charset'),
  ).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  return type == 'text/plain'
      ? (plain: value, html: null)
      : (plain: null, html: value);
}

String? _parameter(String header, String key) {
  final match = RegExp(
    '(?:^|;)\\s*$key\\s*=\\s*(?:"([^"]*)"|([^;\\s]+))',
    caseSensitive: false,
  ).firstMatch(header);
  return match == null ? null : match[1] ?? match[2];
}

List<int> _quotedPrintable(String value) {
  final bytes = <int>[];
  // Mail servers can add spaces after the "=" that continues a line.
  final text = value.replaceAll(RegExp(r'=[ \t]*\n'), '');
  for (var index = 0; index < text.length; index++) {
    if (text[index] == '=' && index + 2 < text.length) {
      final byte = int.tryParse(
        text.substring(index + 1, index + 3),
        radix: 16,
      );
      if (byte != null) {
        bytes.add(byte);
        index += 2;
        continue;
      }
    }
    bytes.add(text.codeUnitAt(index));
  }
  return bytes;
}

String _decodeCharset(List<int> bytes, String? charset) {
  final name = charset?.toLowerCase().trim();
  if (name == 'windows-1252' || name == 'cp1252') {
    const patches = [
      0x20ac,
      0x81,
      0x201a,
      0x192,
      0x201e,
      0x2026,
      0x2020,
      0x2021,
      0x2c6,
      0x2030,
      0x160,
      0x2039,
      0x152,
      0x8d,
      0x17d,
      0x8f,
      0x90,
      0x2018,
      0x2019,
      0x201c,
      0x201d,
      0x2022,
      0x2013,
      0x2014,
      0x2dc,
      0x2122,
      0x161,
      0x203a,
      0x153,
      0x9d,
      0x17e,
      0x178,
    ];
    return String.fromCharCodes(
      bytes.map(
        (byte) => byte >= 0x80 && byte <= 0x9f ? patches[byte - 0x80] : byte,
      ),
    );
  }
  if (name == 'iso-8859-1' || name == 'latin1' || name == 'latin-1') {
    return latin1.decode(bytes);
  }
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return latin1.decode(bytes);
  }
}

class _PlainText {
  final _buffer = StringBuffer();
  var _atLineStart = true;
  var _afterSpace = true;

  void write(String value) {
    if (value.isEmpty) return;
    _buffer.write(value);
    _atLineStart = value.endsWith('\n');
    _afterSpace = _atLineStart || value.endsWith(' ');
  }

  void writeCollapsed(String value) {
    final text = value.replaceAll(RegExp(r'\s+'), ' ');
    write(_afterSpace && text.startsWith(' ') ? text.substring(1) : text);
  }

  void newline() => write('\n');

  void startLine() {
    if (!_atLineStart) newline();
  }

  @override
  String toString() => _buffer.toString();
}

String htmlToPlainText(String source) {
  final body = html.parse(source).body;
  if (body == null) return '';
  for (final element in body.querySelectorAll(
    'script, style, noscript, template, svg, [hidden], [aria-hidden="true"]',
  )) {
    element.remove();
  }
  for (final element in body.querySelectorAll('[style]')) {
    if (RegExp(
      r'(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden)\b',
      caseSensitive: false,
    ).hasMatch(element.attributes['style']!)) {
      element.remove();
    }
  }

  void visit(dom.Node node, _PlainText output, int listDepth) {
    if (node is dom.Text) {
      output.writeCollapsed(node.data);
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName;
    if (tag == 'br' || tag == 'hr') {
      output.newline();
      return;
    }
    if (tag == 'table') {
      output.startLine();
      for (final row in node.querySelectorAll('tr').where((row) {
        dom.Element? parent = row.parent;
        while (parent != null && parent.localName != 'table') {
          parent = parent.parent;
        }
        return identical(parent, node);
      })) {
        final cells = row.children.where((child) {
          return child.localName == 'td' || child.localName == 'th';
        }).toList();
        if (cells.length < 2) {
          for (final cell in cells) {
            visit(cell, output, listDepth);
          }
          output.startLine();
          continue;
        }
        final columns = <List<String>>[];
        var height = 0;
        for (final cell in cells) {
          final content = _PlainText();
          visit(cell, content, listDepth);
          final lines = content
              .toString()
              .trim()
              .split('\n')
              .map((line) => line.trimRight())
              .where((line) => line.trim().isNotEmpty)
              .toList();
          columns.add(lines);
          if (lines.length > height) height = lines.length;
        }
        for (var line = 0; line < height; line++) {
          output
            ..write(
              columns
                  .map((column) {
                    return line < column.length ? column[line] : '';
                  })
                  .join(' | '),
            )
            ..newline();
        }
      }
      return;
    }
    if (tag == 'ol' || tag == 'ul') {
      output.startLine();
      var index = int.tryParse(node.attributes['start'] ?? '') ?? 1;
      for (final child in node.children.where(
        (child) => child.localName == 'li',
      )) {
        final bullet = tag == 'ol' ? '${index++}.' : '•';
        output.write('${'  ' * listDepth}$bullet ');
        for (final item in child.nodes) {
          visit(item, output, listDepth + 1);
        }
        output.startLine();
      }
      return;
    }
    if (tag == 'pre') {
      output
        ..startLine()
        ..write(node.text)
        ..startLine();
      return;
    }
    const blocks = {
      'article',
      'blockquote',
      'div',
      'footer',
      'header',
      'main',
      'section',
    };
    const paragraphs = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'p'};
    final isParagraph = paragraphs.contains(tag);
    final isBlock = isParagraph || blocks.contains(tag);
    final addBlankLine = isParagraph && listDepth == 0;
    if (isBlock) output.startLine();
    if (addBlankLine) output.newline();
    for (final child in node.nodes) {
      visit(child, output, listDepth);
    }
    if (isBlock) output.startLine();
    if (addBlankLine) output.newline();
  }

  final output = _PlainText();
  visit(body, output, 0);
  return _tidyLines(output.toString());
}

String _tidyLines(String text) => text
    .replaceAll(RegExp(r'[^\S\n]+\n'), '\n')
    .replaceAll(RegExp('(?<=^|\\n)[$blankCharacters]+(?:\\n|\$)'), '')
    .replaceAll(RegExp(r'\n{3,}'), '\n\n')
    .trim();
