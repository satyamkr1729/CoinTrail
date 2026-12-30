import 'package:uuid/uuid.dart';

import 'mail_content.dart';
import 'payment_mode.dart';
import 'transaction_category.dart';
import 'transaction_timestamp.dart';

export 'transaction_category.dart' show TransactionDirection;

typedef RuleMatchTrace = void Function(
  String event,
  Map<String, Object> fields,
);

enum RuleField {
  amount('Amount'),
  merchant('Merchant / counterparty'),
  instrument('Payment instrument', allowsConfiguredValue: true),
  transactionDate('Transaction date'),
  transactionTime('Transaction time'),
  ignore('Ignore text');

  const RuleField(this.label, {this.allowsConfiguredValue = false});
  final String label;
  final bool allowsConfiguredValue;

  bool get _isTimestamp => this == transactionDate || this == transactionTime;
}

const amountSelectionError = 'Select just the amount, for example 1,250.50.';

final _amountPattern = RegExp(
  r'^(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+|[0-9]{1,2}(?:,[0-9]{2})*,[0-9]{3})'
  r'(?:\.[0-9]{1,2})?$',
);
final _digitGroupBoundary = RegExp(r'\B(?=(?:[0-9]{3})+$)');

int? parseAmountMinor(String input) {
  final value = input.trim();
  if (!_amountPattern.hasMatch(value)) return null;
  final parts = value.replaceAll(',', '').split('.');
  final fraction = parts.length == 1 ? '00' : parts.last.padRight(2, '0');
  return int.tryParse('${parts.first}$fraction');
}

String formatAmountMinor(BigInt amount) {
  final digits = amount.toString().padLeft(3, '0');
  final separator = digits.length - 2;
  final whole = digits
      .substring(0, separator)
      .replaceAll(_digitGroupBoundary, ',');
  return '$whole.${digits.substring(separator)}';
}

class TextMark {
  const TextMark(this.start, this.end, this.field);

  factory TextMark.fromJson(Map<String, dynamic> json) => TextMark(
    json['start'] as int,
    json['end'] as int,
    RuleField.values.byName(json['field'] as String),
  );

  final int start;
  final int end;
  final RuleField field;

  Map<String, dynamic> toJson() => {
    'start': start,
    'end': end,
    'field': field.name,
  };
}

class RuleSample {
  RuleSample(this.message, List<TextMark> marks)
    : marks = List.unmodifiable(marks);

  factory RuleSample.fromJson(Map<String, dynamic> json, String sender) {
    final date = json['date'] as String?;
    return RuleSample(
      MailMessage(
        header: MailHeader(
          uid: json['uid'] as int,
          sender: sender,
          subject: json['subject'] as String,
          date: date == null ? null : DateTime.parse(date),
          sentOffsetMinutes: json['sentOffsetMinutes'] as int?,
        ),
        body: json['body'] as String,
        hash: json['hash'] as String,
      ),
      [
        for (final mark in json['marks'] as List)
          TextMark.fromJson(mark as Map<String, dynamic>),
      ],
    );
  }

  final MailMessage message;
  final List<TextMark> marks;

  Map<String, dynamic> toJson() => {
    'uid': message.header.uid,
    'subject': message.header.subject,
    'date': message.header.date?.toIso8601String(),
    'sentOffsetMinutes': ?message.header.sentOffsetMinutes,
    'body': message.body,
    'hash': message.hash,
    'marks': [for (final mark in marks) mark.toJson()],
  };
}

class RuleValues {
  const RuleValues({
    required this.amountMinor,
    required this.merchant,
    this.instrument,
    this.transactionDate,
    this.transactionTime,
  });

  factory RuleValues.fromJson(Map<String, dynamic> json) => RuleValues(
    amountMinor: json['amountMinor'] as int,
    merchant: json['merchant'] as String,
    instrument: json['instrument'] as String?,
    transactionDate: json['transactionDate'] as String?,
    transactionTime: json['transactionTime'] as String?,
  );

  final int amountMinor;
  final String merchant;
  final String? instrument;
  final String? transactionDate;
  final String? transactionTime;

  String get amount => formatAmountMinor(BigInt.from(amountMinor));

  Map<String, dynamic> toJson() => {
    'amountMinor': amountMinor,
    'merchant': merchant,
    'instrument': instrument,
    if (transactionDate != null) 'transactionDate': transactionDate,
    if (transactionTime != null) 'transactionTime': transactionTime,
  };
}

enum CategoryOperator {
  always('Always'),
  equals('Equals'),
  notEquals('Not equals'),
  contains('Contains'),
  greaterThan('Greater than'),
  lessThan('Less than');

  const CategoryOperator(this.label);
  final String label;

  static List<CategoryOperator> forField(RuleField field) => switch (field) {
    RuleField.amount => const [equals, notEquals, greaterThan, lessThan],
    RuleField.ignore => const [],
    _ => const [equals, notEquals, contains],
  };
}

enum CategoryConnector {
  and('AND'),
  or('OR');

  const CategoryConnector(this.label);
  final String label;
}

class CategoryCondition {
  const CategoryCondition({
    required this.operator,
    this.field,
    this.value,
    this.connector,
  });

  factory CategoryCondition.fromJson(Map<String, dynamic> json) {
    final field = json['field'] as String?;
    final connector = json['connector'] as String?;
    return CategoryCondition(
      operator: CategoryOperator.values.byName(json['operator'] as String),
      field: field == null ? null : RuleField.values.byName(field),
      value: json['value'] as String?,
      connector: connector == null
          ? null
          : CategoryConnector.values.byName(connector),
    );
  }

  final CategoryOperator operator;
  final RuleField? field;
  final String? value;
  final CategoryConnector? connector;

  Map<String, dynamic> toJson() => {
    'operator': operator.name,
    if (field case final field?) 'field': field.name,
    'value': ?value,
    if (connector case final connector?) 'connector': connector.name,
  };

  bool _matches(RuleValues values) {
    if (operator == CategoryOperator.always) return true;
    if (field == RuleField.amount) {
      final amount = parseAmountMinor(value!)!;
      return switch (operator) {
        CategoryOperator.equals => values.amountMinor == amount,
        CategoryOperator.notEquals => values.amountMinor != amount,
        CategoryOperator.greaterThan => values.amountMinor > amount,
        CategoryOperator.lessThan => values.amountMinor < amount,
        _ => throw StateError('Invalid category amount operator.'),
      };
    }

    final captured = switch (field) {
      RuleField.merchant => values.merchant,
      RuleField.instrument => values.instrument,
      RuleField.transactionDate => values.transactionDate,
      RuleField.transactionTime => values.transactionTime,
      _ => null,
    };
    final text = captured?.trim().toLowerCase();
    if (text == null || text.isEmpty) return false;
    final operand = value!.trim().toLowerCase();
    return switch (operator) {
      CategoryOperator.equals => text == operand,
      CategoryOperator.notEquals => text != operand,
      CategoryOperator.contains => text.contains(operand),
      _ => throw StateError('Invalid category text operator.'),
    };
  }
}

class CategoryRule {
  CategoryRule({
    required this.id,
    required String name,
    required this.category,
    required List<CategoryCondition> conditions,
  }) : name = name.trim(),
       conditions = List.unmodifiable(conditions) {
    if (id.trim().isEmpty) {
      throw const FormatException('A category rule needs an ID.');
    }
    if (this.name.isEmpty) {
      throw const FormatException('Enter a category rule name.');
    }
    _validateConditions();
  }

  factory CategoryRule.fromJson(Map<String, dynamic> json) => CategoryRule(
    id: json['id'] as String,
    name: json['name'] as String,
    category: TransactionCategory.fromId(json['category'] as String),
    conditions: [
      for (final condition in json['conditions'] as List)
        CategoryCondition.fromJson(condition as Map<String, dynamic>),
    ],
  );

  final String id;
  final String name;
  final TransactionCategory category;
  final List<CategoryCondition> conditions;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'category': category.id,
    'conditions': [for (final condition in conditions) condition.toJson()],
  };

  void _validateConditions() {
    if (conditions.isEmpty) {
      throw const FormatException('Add a condition or choose Always.');
    }
    for (final (index, condition) in conditions.indexed) {
      final CategoryCondition(:operator, :field, :value, :connector) =
          condition;
      if (operator == CategoryOperator.always) {
        if (conditions.length != 1 ||
            field != null ||
            value != null ||
            connector != null) {
          throw const FormatException('Use Always on its own.');
        }
        continue;
      }
      if ((index == 0) != (connector == null)) {
        throw const FormatException('Use AND or OR between conditions.');
      }
      if (field == null || field == RuleField.ignore) {
        throw const FormatException('Choose a field for each condition.');
      }
      if (!CategoryOperator.forField(field).contains(operator)) {
        throw FormatException('Choose a valid operator for ${field.label}.');
      }
      if (value == null || value.trim().isEmpty) {
        throw FormatException('Enter a comparison value for ${field.label}.');
      }
      if (field == RuleField.amount && parseAmountMinor(value) == null) {
        throw const FormatException(
          'Enter a valid amount, for example 1,250.50.',
        );
      }
    }
  }

  bool _matches(RuleValues values) {
    var matched = conditions.first._matches(values);
    for (final condition in conditions.skip(1)) {
      matched = switch (condition.connector!) {
        CategoryConnector.and => matched && condition._matches(values),
        CategoryConnector.or => matched || condition._matches(values),
      };
    }
    return matched;
  }
}

class CategoryMatch {
  const CategoryMatch({required this.category, this.ruleId, this.rulePosition});

  final TransactionCategory category;
  final String? ruleId;
  final int? rulePosition;
}

class CategoryRuleSettings {
  CategoryRuleSettings({
    List<CategoryRule> rules = const [],
    this.debitDefault = TransactionCategory.others,
    this.creditDefault = TransactionCategory.others,
  }) : rules = List.unmodifiable(rules) {
    if (!debitDefault.supportsDirection(TransactionDirection.debit) ||
        !creditDefault.supportsDirection(TransactionDirection.credit)) {
      throw const FormatException(
        'Choose a compatible category for each default.',
      );
    }
    if (this.rules.map((rule) => rule.id).toSet().length != this.rules.length) {
      throw const FormatException('Category rule IDs must be unique.');
    }
  }

  factory CategoryRuleSettings.fromJson(Map<String, dynamic> json) {
    final defaults = json['defaults'] as Map<String, dynamic>;
    return CategoryRuleSettings(
      debitDefault: TransactionCategory.fromId(defaults['debit'] as String),
      creditDefault: TransactionCategory.fromId(defaults['credit'] as String),
      rules: [
        for (final rule in json['rules'] as List)
          CategoryRule.fromJson(rule as Map<String, dynamic>),
      ],
    );
  }

  final TransactionCategory debitDefault;
  final TransactionCategory creditDefault;
  final List<CategoryRule> rules;

  CategoryRuleSettings copyWith({
    List<CategoryRule>? rules,
    TransactionCategory? debitDefault,
    TransactionCategory? creditDefault,
  }) => CategoryRuleSettings(
    rules: rules ?? this.rules,
    debitDefault: debitDefault ?? this.debitDefault,
    creditDefault: creditDefault ?? this.creditDefault,
  );

  Map<String, dynamic> toJson() => {
    'defaults': {'debit': debitDefault.id, 'credit': creditDefault.id},
    'rules': [for (final rule in rules) rule.toJson()],
  };

  TransactionCategory defaultForDirection(TransactionDirection direction) =>
      switch (direction) {
        TransactionDirection.debit => debitDefault,
        TransactionDirection.credit => creditDefault,
      };

  CategoryMatch resolve(RuleValues values, TransactionDirection direction) {
    for (final (index, rule) in rules.indexed) {
      if (rule.category.supportsDirection(direction) && rule._matches(values)) {
        return CategoryMatch(
          category: rule.category,
          ruleId: rule.id,
          rulePosition: index + 1,
        );
      }
    }
    return CategoryMatch(category: defaultForDirection(direction));
  }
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
    : pattern = RegExp(_pattern(parts), multiLine: true, unicode: true);

  final List<_RulePart> parts;
  final RegExp pattern;
  static final _horizontalSpace = RegExp(r'[^\S\r\n]+');

  List<String> captures(RegExpMatch match, MailHeader header) {
    final values = [
      for (var index = 0; index < parts.length; index++)
        match.group(index + 2)!,
    ];
    for (var index = 1; index + 1 < parts.length; index++) {
      final first = parts[index - 1].field;
      final separator = parts[index].text;
      if (first?._isTimestamp != true ||
          _horizontalSpace.stringMatch(separator) != separator ||
          parts[index + 1].field?._isTimestamp != true) {
        continue;
      }
      // The template allows either timestamp to be absent. When they share a
      // line, use the timestamp formats to find where the two captures split.
      final combined = values.getRange(index - 1, index + 2).join();
      final split = _splitTimestamps(
        combined,
        header,
        dateFirst: first == RuleField.transactionDate,
      );
      if (split != null) values.setAll(index - 1, split);
    }
    return values;
  }

  static List<String>? _splitTimestamps(
    String text,
    MailHeader header, {
    required bool dateFirst,
  }) {
    final sentAt = header.date ?? DateTime.now();
    bool valid(String value, {required bool date}) => date
        ? isValidTransactionDate(
            value,
            sentAt: sentAt,
            sentOffsetMinutes: header.sentOffsetMinutes,
          )
        : isValidTransactionTime(value.trim());

    List<String>? firstSplit;
    List<String>? partlyValid;
    for (final space in _horizontalSpace.allMatches(text)) {
      final left = text.substring(0, space.start);
      final right = text.substring(space.end);
      if (left.trim().isEmpty || right.trim().isEmpty) continue;
      final split = [left, space[0]!, right];
      final leftValid = valid(left, date: dateFirst);
      final rightValid = valid(right, date: !dateFirst);
      if (leftValid && rightValid) return split;
      if (leftValid || rightValid) partlyValid ??= split;
      firstSplit ??= split;
    }
    if (valid(text, date: dateFirst)) return [text, '', ''];
    if (valid(text, date: !dateFirst)) return ['', '', text];
    return partlyValid ?? firstSplit;
  }

  static String _pattern(List<_RulePart> parts, {int? partCount}) {
    // Keep a leading group for indentation and one group per template part.
    final pattern = StringBuffer(
      parts.first.field != null ? r'^([ \t]*)' : '()',
    );
    for (var index = 0; index < (partCount ?? parts.length); index++) {
      final part = parts[index];
      if (part.field case final field?) {
        final count = field._isTimestamp ? '*' : '+';
        final end = index == parts.length - 1 ? r')$' : '?)';
        pattern.write('([^\\r\\n]$count$end');
        continue;
      }
      pattern.write('(');
      const whitespace = r'[\s\u00a0]+';
      for (final match in RegExp(
        '$whitespace|[^\\s\\u00a0]+',
      ).allMatches(part.text)) {
        final text = match[0]!;
        if (text.contains('\n')) {
          pattern.write(r'[ \t]*\n(?:[ \t]*\n)*[ \t]*');
        } else if (text.trim().isEmpty) {
          final bordersTimestamp =
              (match.start == 0 &&
                  index > 0 &&
                  parts[index - 1].field?._isTimestamp == true) ||
              (match.end == part.text.length &&
                  index + 1 < parts.length &&
                  parts[index + 1].field?._isTimestamp == true);
          pattern.write(bordersTimestamp ? r'[^\S\r\n]*' : r'[^\S\r\n]+');
        } else {
          pattern.write(RegExp.escape(text));
        }
      }
      pattern.write(')');
    }
    return pattern.toString();
  }

  Map<String, Object> locateMismatch(String body, int offset, int line) {
    // Find the longest prefix the actual template can match from this offset.
    // Prefixes retain the full template's whitespace and field-boundary rules.
    var matchedParts = 0;
    var failedParts = parts.length;
    RegExpMatch? prefix;
    while (matchedParts + 1 < failedParts) {
      final count = (matchedParts + failedParts) ~/ 2;
      final candidate = RegExp(
        _pattern(parts, partCount: count),
        multiLine: true,
        unicode: true,
      ).allMatches(body, offset).firstOrNull;
      if (candidate == null) {
        failedParts = count;
      } else {
        matchedParts = count;
        prefix = candidate;
      }
    }
    final before = parts
        .take(matchedParts)
        .map((part) => part.field)
        .nonNulls
        .lastOrNull;
    final after = parts
        .skip(matchedParts + 1)
        .map((part) => part.field)
        .nonNulls
        .firstOrNull;
    final expected = parts[matchedParts];
    return {
      'part': matchedParts + 1,
      'expected': expected.field?.name ?? expected.text,
      'searchFromLine': line,
      if (prefix != null)
        'prefixEndLine': _lineAt(body, offset, prefix.end, line),
      if (before != null) 'afterField': before.name,
      if (after != null) 'beforeField': after.name,
    };
  }

  List<_RulePart>? omitTimestampRows(Set<RuleField> omitted) {
    if (!parts.any((part) => omitted.contains(part.field))) return null;
    final rows = <List<_RulePart>>[[]];
    for (final part in parts) {
      if (part.field != null) {
        rows.last.add(part);
      } else {
        final lines = part.text.split('\n');
        for (var index = 0; index < lines.length; index++) {
          if (index > 0) rows.add([]);
          if (lines[index].isNotEmpty) {
            rows.last.add(_RulePart.literal(lines[index]));
          }
        }
      }
    }
    final retained = rows.where((row) {
      final fields = row.map((part) => part.field).whereType<RuleField>();
      return fields.isEmpty || !fields.every(omitted.contains);
    }).toList();
    if (retained.length == rows.length) return null;

    final result = <_RulePart>[];
    var literal = StringBuffer();
    for (var index = 0; index < retained.length; index++) {
      if (index > 0) literal.writeln();
      for (final part in retained[index]) {
        if (part.field == null) {
          literal.write(part.text);
        } else {
          if (literal.isNotEmpty) {
            result.add(_RulePart.literal(literal.toString()));
          }
          result.add(part);
          literal = StringBuffer();
        }
      }
    }
    if (literal.isNotEmpty) result.add(_RulePart.literal(literal.toString()));
    _trimBlockEdges(result);
    return result;
  }
}

int _lineAt(String body, int offset, int end, int line) {
  for (final newline in '\n'.allMatches(body, offset)) {
    if (newline.start >= end) break;
    line++;
  }
  return line;
}

void _trimBlockEdges(List<_RulePart> parts) {
  if (parts.isNotEmpty && parts.first.field == null) {
    final text = parts.removeAt(0).text.trimLeft();
    if (text.isNotEmpty) parts.insert(0, _RulePart.literal(text));
  }
  if (parts.isNotEmpty && parts.last.field == null) {
    final text = parts.removeLast().text.trimRight();
    if (text.isNotEmpty) parts.add(_RulePart.literal(text));
  }
}

class MailRule {
  MailRule._({
    required this.id,
    required this.name,
    required this.sender,
    required this.direction,
    required this.paymentMode,
    required this.sample,
    required List<List<_RulePart>> parts,
    required Map<RuleField, String> configuredValues,
  }) : configuredValues = _normalizeConfiguredValues(
         configuredValues,
         sample.marks,
       ),
       _blocks = parts.map(_RuleBlock.new).toList();

  factory MailRule.fromJson(Map<String, dynamic> json) {
    final sender = json['sender'] as String;
    final sample = json['sample'] as Map<String, dynamic>;
    final configuredValues =
        json['configuredValues'] as Map<String, dynamic>? ?? const {};
    return MailRule._(
      id: json['id'] as String,
      name: json['name'] as String,
      sender: sender,
      direction: TransactionDirection.fromJson(json['direction'] as String?),
      paymentMode: PaymentMode.fromId(json['paymentMode'] as String?),
      sample: RuleSample.fromJson(sample, sender),
      configuredValues: {
        for (final entry in configuredValues.entries)
          RuleField.values.byName(entry.key): entry.value as String,
      },
      parts: (json['blocks'] as List).map((block) {
        return (block as List).map((part) {
          return _RulePart.fromJson(Map<String, dynamic>.from(part as Map));
        }).toList();
      }).toList(),
    );
  }

  static MailRule fromSample({
    required String name,
    required MailMessage sample,
    required List<TextMark> marks,
    Map<RuleField, String> configuredValues = const {},
    TransactionDirection? direction,
    PaymentMode? paymentMode,
    MailRule? previous,
  }) {
    final sender = sample.header.sender;
    if (sender.isEmpty) {
      throw const FormatException('This message has no usable sender address.');
    }
    if (previous != null &&
        (previous.sender != sender ||
            previous.sample.message.hash != sample.hash)) {
      throw const FormatException('Use the original email to edit this rule.');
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
      _trimBlockEdges(block);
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
    if (parseAmountMinor(selections[RuleField.amount]!) == null) {
      throw const FormatException(amountSelectionError);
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

    final rule = MailRule._(
      id: previous?.id ?? const Uuid().v4(),
      name: name,
      sender: sender,
      direction: direction ?? previous?.direction ?? TransactionDirection.debit,
      paymentMode: paymentMode ?? previous?.paymentMode ?? PaymentMode.others,
      sample: RuleSample(sample, ordered),
      parts: blocks,
      configuredValues: configuredValues,
    );
    final example = rule._captureValues(sample, rule._blocks);
    if (example == null ||
        selections.entries.any((entry) => example[entry.key] != entry.value)) {
      throw const FormatException(
        'Keep the words or punctuation around each value so the rule can find its exact boundaries.',
      );
    }
    return rule;
  }

  final String id;
  final String name;
  final String sender;
  final TransactionDirection direction;
  final PaymentMode paymentMode;
  final RuleSample sample;
  final Map<RuleField, String> configuredValues;
  final List<_RuleBlock> _blocks;
  late final _timestampFallbacks = _buildTimestampFallbacks();

  static Map<RuleField, String> _normalizeConfiguredValues(
    Map<RuleField, String> values,
    List<TextMark> marks,
  ) {
    final normalized = <RuleField, String>{};
    for (final MapEntry(key: field, value: rawValue) in values.entries) {
      final value = rawValue.trim();
      if (value.isEmpty) continue;
      if (!field.allowsConfiguredValue) {
        throw FormatException('You can’t enter a value for ${field.label}.');
      }
      if (marks.any((mark) => mark.field == field)) {
        throw FormatException('Choose one source for ${field.label}.');
      }
      normalized[field] = value;
    }
    return Map.unmodifiable(normalized);
  }

  List<({List<_RuleBlock> blocks, Set<RuleField> omitted})>
  _buildTimestampFallbacks() {
    final fields = {
      for (final block in _blocks)
        for (final part in block.parts)
          if (part.field case final field? when field._isTimestamp) field,
    };
    final alternatives =
        <({List<_RuleBlock> blocks, Set<RuleField> omitted})>[];
    for (final omitted in [
      for (final field in fields) {field},
      if (fields.length > 1) fields,
    ]) {
      var changed = false;
      final blocks = <_RuleBlock>[];
      for (final block in _blocks) {
        final reduced = block.omitTimestampRows(omitted);
        if (reduced == null) {
          blocks.add(block);
        } else {
          changed = true;
          if (reduced.isNotEmpty) blocks.add(_RuleBlock(reduced));
        }
      }
      if (changed) alternatives.add((blocks: blocks, omitted: omitted));
    }
    return alternatives;
  }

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
    'direction': direction.name,
    'paymentMode': paymentMode.id,
    'sample': sample.toJson(),
    if (configuredValues.isNotEmpty)
      'configuredValues': {
        for (final entry in configuredValues.entries)
          entry.key.name: entry.value,
      },
    'blocks': [
      for (final block in _blocks)
        [for (final part in block.parts) part.toJson()],
    ],
  };

  RuleValues? match(MailMessage message, {RuleMatchTrace? trace}) {
    final sameSender = message.header.sender == sender;
    trace?.call('sender_checked', {'matched': sameSender});
    if (!sameSender) return null;
    trace?.call('template_started', {'blocks': _blocks.length});
    final primary = _matchValues(message, _blocks, trace: trace);
    if (primary != null) return primary;
    // Timestamp-only rows can be absent. Keep the other rows and their
    // required captures in the same order and try the complete template first.
    for (final (:blocks, :omitted) in _timestampFallbacks) {
      trace?.call('timestamp_fallback_started', {
        'omitTimestampRowsFor': [for (final field in omitted) field.name],
        'blocks': blocks.length,
      });
      final values = _matchValues(message, blocks, trace: trace);
      if (values != null) return values;
    }
    return null;
  }

  RuleValues? _matchValues(
    MailMessage message,
    List<_RuleBlock> blocks, {
    RuleMatchTrace? trace,
  }) {
    final values = _captureValues(message, blocks, trace: trace);
    if (values == null) return null;
    final amount = values[RuleField.amount];
    final merchant = values[RuleField.merchant];
    if (amount == null || merchant == null) {
      trace?.call('field_rejected', {
        'field': amount == null
            ? RuleField.amount.name
            : RuleField.merchant.name,
        'reason': 'required_field_missing',
      });
      return null;
    }
    final amountMinor = parseAmountMinor(amount);
    if (amountMinor == null) {
      trace?.call('field_rejected', {
        'field': RuleField.amount.name,
        'reason': 'invalid_amount',
      });
      return null;
    }
    for (final entry in configuredValues.entries) {
      values.putIfAbsent(entry.key, () => entry.value);
    }
    return RuleValues(
      amountMinor: amountMinor,
      merchant: merchant,
      instrument: values[RuleField.instrument],
      transactionDate: values[RuleField.transactionDate],
      transactionTime: values[RuleField.transactionTime],
    );
  }

  Map<RuleField, String>? _captureValues(
    MailMessage message,
    List<_RuleBlock> blocks, {
    RuleMatchTrace? trace,
  }) {
    final matches = _matchBlocks(message.body, blocks, trace: trace);
    if (matches == null) return null;

    final values = <RuleField, String>{};
    for (var block = 0; block < blocks.length; block++) {
      final ruleBlock = blocks[block];
      final captures = ruleBlock.captures(matches[block], message.header);
      final parts = ruleBlock.parts;
      for (var index = 0; index < parts.length; index++) {
        final field = parts[index].field;
        if (field == null) continue;
        final value = captures[index].trim();
        if (value.isEmpty && !field._isTimestamp) {
          trace?.call('field_rejected', {
            'block': block + 1,
            'field': field.name,
            'reason': 'empty_capture',
          });
          return null;
        }
        if (value.isNotEmpty) values[field] = value;
        if (trace != null && field._isTimestamp) {
          final result = switch (field) {
            _ when value.isEmpty => 'missing',
            RuleField.transactionDate
                when !isValidTransactionDate(
                  value,
                  sentAt: message.header.date ?? DateTime.now(),
                  sentOffsetMinutes: message.header.sentOffsetMinutes,
                ) =>
              'invalid_format',
            RuleField.transactionTime when !isValidTransactionTime(value) =>
              'invalid_format',
            _ => 'valid',
          };
          trace('timestamp_checked', {
            'block': block + 1,
            'field': field.name,
            'result': result,
          });
        } else {
          trace?.call('field_captured', {
            'block': block + 1,
            'field': field.name,
          });
        }
      }
    }
    return values;
  }

  List<RegExpMatch>? _matchBlocks(
    String body,
    List<_RuleBlock> blocks, {
    RuleMatchTrace? trace,
  }) {
    final matches = <RegExpMatch>[];
    var offset = 0;
    var line = 1;
    for (final (index, block) in blocks.indexed) {
      final candidates = block.pattern.allMatches(body, offset).iterator;
      if (!candidates.moveNext()) {
        trace?.call('block_failed', {
          'block': index + 1,
          ...block.locateMismatch(body, offset, line),
        });
        return null;
      }
      final match = candidates.current;
      if (trace != null) {
        final fromLine = _lineAt(body, offset, match.start, line);
        line = _lineAt(body, match.start, match.end, fromLine);
        trace('block_matched', {
          'block': index + 1,
          'fromLine': fromLine,
          'toLine': line,
        });
      }
      matches.add(match);
      offset = match.end;
    }
    return matches;
  }
}
