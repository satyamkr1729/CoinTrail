import 'app_log.dart';
import 'payment_mode.dart';
import 'transaction_category.dart';
import 'transaction_filter_options.dart';

const noFilterLabel = 'No filter';
const customFilterLabel = 'Custom';

class SavedFilter {
  SavedFilter({required this.id, required String name, required this.options})
    : name = name.trim() {
    if (id.trim().isEmpty) {
      throw const FormatException('A saved filter needs an ID.');
    }
    if (this.name.isEmpty) {
      throw const FormatException('Enter a filter name.');
    }
    if (!options.isActive) {
      throw const FormatException('Choose at least one filter.');
    }
  }

  // Unknown values throw, because dropping them would change what is matched.
  factory SavedFilter.fromJson(Map<String, dynamic> json) {
    final direction = json['direction'] as String?;
    final categories = json['categories'] as List?;
    final paymentModes = json['paymentModes'] as List?;
    return SavedFilter(
      id: json['id'] as String,
      name: json['name'] as String,
      options: TransactionFilterOptions.selected(
        direction: direction == null
            ? null
            : TransactionDirection.values.byName(direction),
        categories: categories == null || categories.isEmpty
            ? null
            : {
                for (final id in categories)
                  TransactionCategory.fromId(id as String),
              },
        paymentModes: paymentModes == null
            ? null
            : {
                for (final id in paymentModes)
                  PaymentMode.values.firstWhere((mode) => mode.id == id),
              },
      ),
    );
  }

  final String id;
  final String name;
  final TransactionFilterOptions options;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    if (options.direction case final direction?) 'direction': direction.name,
    if (options.categories case final categories?)
      'categories': [for (final category in categories) category.id],
    if (options.paymentModes case final paymentModes?)
      'paymentModes': [for (final mode in paymentModes) mode.id],
  };
}

class SavedFilterSettings {
  SavedFilterSettings({List<SavedFilter> filters = const [], String? defaultId})
    : filters = List.unmodifiable(filters),
      defaultId = filters.any((filter) => filter.id == defaultId)
          ? defaultId
          : null;

  /// Skips unreadable entries so they cannot stop the app from opening.
  factory SavedFilterSettings.fromJson(Map<String, dynamic> json) {
    final filters = <SavedFilter>[];
    final stored = json['filters'];
    for (final (index, entry) in (stored is List ? stored : const []).indexed) {
      try {
        filters.add(SavedFilter.fromJson(entry as Map<String, dynamic>));
      } catch (error, stack) {
        AppLog.error('saved_filters.entry_skipped', error, stack, {
          'position': index,
        });
      }
    }
    final defaultId = json['defaultId'];
    return SavedFilterSettings(
      filters: filters,
      defaultId: defaultId is String ? defaultId : null,
    );
  }

  final List<SavedFilter> filters;
  final String? defaultId;

  SavedFilter? get defaultFilter => byId(defaultId);

  SavedFilter? byId(String? id) =>
      filters.where((filter) => filter.id == id).firstOrNull;

  /// Replaces the filter with the same ID, or adds it at the end.
  SavedFilterSettings withFilter(SavedFilter filter) => SavedFilterSettings(
    filters: byId(filter.id) == null
        ? [...filters, filter]
        : [
            for (final current in filters)
              current.id == filter.id ? filter : current,
          ],
    defaultId: defaultId,
  );

  SavedFilterSettings without(Set<String> ids) => SavedFilterSettings(
    filters: [
      for (final filter in filters)
        if (!ids.contains(filter.id)) filter,
    ],
    defaultId: defaultId,
  );

  SavedFilterSettings withDefault(String? id) =>
      SavedFilterSettings(filters: filters, defaultId: id);

  /// Returns why [name] cannot be used by the filter with [id], if it cannot.
  String? nameError(String name, {required String id}) {
    final key = name.trim().toLowerCase();
    if (key.isEmpty) return 'Enter a filter name.';
    if (key == noFilterLabel.toLowerCase() ||
        key == customFilterLabel.toLowerCase()) {
      return 'This name is reserved. Choose another.';
    }
    if (filters.any(
      (filter) => filter.id != id && filter.name.toLowerCase() == key,
    )) {
      return 'A saved filter already has this name.';
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
    'defaultId': ?defaultId,
    'filters': [for (final filter in filters) filter.toJson()],
  };
}
