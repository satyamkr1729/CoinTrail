import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'mail_content.dart';

enum RuleField {
  amount('Amount'),
  merchant('Merchant / counterparty'),
  instrument('Payment instrument'),
  ignore('Ignore text');

  const RuleField(this.label);
  final String label;
}

class TextMark {
  const TextMark(this.start, this.end, this.field);

  final int start;
  final int end;
  final RuleField field;
}

class RuleValues {
  const RuleValues({
    required this.amount,
    required this.merchant,
    this.instrument,
  });

  factory RuleValues.fromJson(Map<String, dynamic> json) => RuleValues(
    amount: json['amount'] as String,
    merchant: json['merchant'] as String,
    instrument: json['instrument'] as String?,
  );

  final String amount;
  final String merchant;
  final String? instrument;

  Map<String, dynamic> toJson() => {
    'amount': amount,
    'merchant': merchant,
    'instrument': instrument,
  };
}

class _RulePart {
  const _RulePart.literal(this.text) : field = null;
  const _RulePart.field(this.field) : text = '';

  factory _RulePart.fromJson(Map<String, dynamic> json) {
    final field = json['field'] as String?;
    return field == null
        ? _RulePart.literal(json['text'] as String)
        : _RulePart.field(RuleField.values.byName(field));
  }

  final String text;
  final RuleField? field;

  Map<String, dynamic> toJson() =>
      field == null ? {'text': text} : {'field': field!.name};
}

class _RuleBlock {
  _RuleBlock(this.parts)
    : fields = [
        for (final part in parts)
          if (part.field != null) part.field!,
      ],
      pattern = RegExp(_pattern(parts), multiLine: true, unicode: true);

  final List<_RulePart> parts;
  final List<RuleField> fields;
  final RegExp pattern;

  static String _pattern(List<_RulePart> parts) {
    final pattern = StringBuffer();
    for (var index = 0; index < parts.length; index++) {
      final part = parts[index];
      if (part.field != null) {
        if (index == 0) pattern.write(r'^[ \t]*');
        pattern.write(
          index == parts.length - 1 ? r'([^\r\n]+)$' : r'([^\r\n]+?)',
        );
        continue;
      }
      const whitespace = r'[\s\u00a0]+';
      for (final match in RegExp(
        '$whitespace|[^\\s\\u00a0]+',
      ).allMatches(part.text)) {
        final text = match[0]!;
        if (text.contains('\n')) {
          pattern.write(r'[ \t]*\n(?:[ \t]*\n)*[ \t]*');
        } else if (text.trim().isEmpty) {
          pattern.write(r'[^\S\r\n]+');
        } else {
          pattern.write(RegExp.escape(text));
        }
      }
    }
    return pattern.toString();
  }
}

class MailRule {
  MailRule._({
    required this.id,
    required this.name,
    required this.sender,
    required List<List<_RulePart>> parts,
  }) : _blocks = parts.map(_RuleBlock.new).toList();

  factory MailRule.fromJson(Map<String, dynamic> json) => MailRule._(
    id: json['id'] as String,
    name: json['name'] as String,
    sender: json['sender'] as String,
    parts: (json['blocks'] as List).map((block) {
      return (block as List).map((part) {
        return _RulePart.fromJson(Map<String, dynamic>.from(part as Map));
      }).toList();
    }).toList(),
  );

  static MailRule fromSample({
    required String name,
    required MailMessage sample,
    required List<TextMark> marks,
  }) {
    final sender = sample.header.sender;
    if (sender.isEmpty) {
      throw const FormatException('This message has no usable sender address.');
    }
    name = name.trim();
    if (name.isEmpty) throw const FormatException('Enter a rule name.');
    final body = sample.body;
    final ordered = [...marks]..sort((a, b) => a.start.compareTo(b.start));
    final selections = <RuleField, String>{};
    final blocks = <List<_RulePart>>[];
    var block = <_RulePart>[];
    var offset = 0;

    void addBlock() {
      if (block.isEmpty) return;
      if (block.first.field == null) {
        final text = block.first.text.trimLeft();
        block.removeAt(0);
        if (text.isNotEmpty) block.insert(0, _RulePart.literal(text));
      }
      if (block.isNotEmpty && block.last.field == null) {
        final text = block.removeLast().text.trimRight();
        if (text.isNotEmpty) block.add(_RulePart.literal(text));
      }
      if (block.isNotEmpty) blocks.add(block);
      block = [];
    }

    for (final mark in ordered) {
      if (mark.start < offset ||
          mark.end <= mark.start ||
          mark.end > body.length) {
        throw const FormatException(
          'Select separate, non-overlapping text ranges.',
        );
      }
      if (offset < mark.start) {
        block.add(_RulePart.literal(body.substring(offset, mark.start)));
      }
      final selection = body.substring(mark.start, mark.end).trim();
      if (mark.field == RuleField.ignore) {
        addBlock();
      } else {
        if (selection.isEmpty || selection.contains(RegExp(r'[\r\n]'))) {
          throw const FormatException(
            'Select each field value on a single line.',
          );
        }
        if (selections.containsKey(mark.field)) {
          throw FormatException('Select one value for ${mark.field.label}.');
        }
        if (block.isNotEmpty && block.last.field != null) {
          throw const FormatException(
            'Keep a separator between adjacent fields.',
          );
        }
        selections[mark.field] = selection;
        block.add(_RulePart.field(mark.field));
      }
      offset = mark.end;
    }
    if (offset < body.length) {
      block.add(_RulePart.literal(body.substring(offset)));
    }
    addBlock();

    if (!selections.containsKey(RuleField.amount) ||
        !selections.containsKey(RuleField.merchant)) {
      throw const FormatException('Label the amount and the merchant.');
    }
    // Keep a fixed anchor alongside each captured block so a same-sender
    // message with a different layout cannot match on arbitrary text alone.
    for (final block in blocks) {
      final anchor = block.any(
        (part) => RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(part.text),
      );
      if (block.any((part) => part.field != null) && !anchor) {
        throw const FormatException(
          'Keep fixed text next to each field, such as “Amount:” or “Merchant:”.',
        );
      }
    }

    final serialized = jsonEncode([
      sender,
      name,
      for (final block in blocks) [for (final part in block) part.toJson()],
    ]);
    final rule = MailRule._(
      id: sha256.convert(utf8.encode(serialized)).toString(),
      name: name,
      sender: sender,
      parts: blocks,
    );
    final example = rule.match(sample);
    if (example == null ||
        example.amount != selections[RuleField.amount] ||
        example.merchant != selections[RuleField.merchant] ||
        example.instrument != selections[RuleField.instrument]) {
      throw const FormatException(
        'Keep the words or punctuation around each value so the rule can find its exact boundaries.',
      );
    }
    return rule;
  }

  final String id;
  final String name;
  final String sender;
  final List<_RuleBlock> _blocks;

  int get fixedTextLength => _blocks.fold(
    0,
    (length, block) =>
        length +
        block.parts.fold(0, (sum, part) => sum + part.text.trim().length),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'sender': sender,
    'blocks': [
      for (final block in _blocks)
        [for (final part in block.parts) part.toJson()],
    ],
  };

  RuleValues? match(MailMessage message) {
    if (message.header.sender != sender) return null;

    final values = <RuleField, String>{};
    var offset = 0;
    for (final block in _blocks) {
      final matches = block.pattern.allMatches(message.body, offset).iterator;
      if (!matches.moveNext()) return null;
      final match = matches.current;
      for (var index = 0; index < block.fields.length; index++) {
        final value = match.group(index + 1)!.trim();
        if (value.isEmpty) return null;
        values[block.fields[index]] = value;
      }
      offset = match.end;
    }
    final amount = values[RuleField.amount];
    final merchant = values[RuleField.merchant];
    if (amount == null || merchant == null) return null;
    return RuleValues(
      amount: amount,
      merchant: merchant,
      instrument: values[RuleField.instrument],
    );
  }
}
