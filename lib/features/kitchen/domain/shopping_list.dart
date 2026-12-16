import 'dart:convert';

import 'kitchen_models.dart';

class ShoppingListState {
  const ShoppingListState({
    this.recipeIds = const {},
    this.menuStart,
    this.prepared = const {},
    this.servings = const {},
  });

  final String? menuStart;
  final Set<int> recipeIds;
  final Set<String> prepared;
  final Map<int, int> servings;
  int portions(int id) => servings[id] ?? 1;

  String encode() => jsonEncode({
    if (menuStart != null) 'menuStart': menuStart,
    'recipeIds': recipeIds.toList(),
    'prepared': prepared.toList(),
    'servings': servings.map((id, count) => MapEntry('$id', count)),
  });

  factory ShoppingListState.decode(String value) {
    final map = jsonDecode(value) as Map<String, dynamic>;
    return ShoppingListState(
      menuStart: map['menuStart'] as String?,
      recipeIds: (map['recipeIds'] as List).cast<int>().toSet(),
      prepared: (map['prepared'] as List).cast<String>().toSet(),
      servings: {
        for (final entry in ((map['servings'] as Map?) ?? {}).entries)
          if (int.tryParse('${entry.key}') != null &&
              entry.value is int &&
              entry.value >= 1 &&
              entry.value <= 99)
            int.parse('${entry.key}'): entry.value as int,
      },
    );
  }
}

class ShoppingListItem {
  const ShoppingListItem({
    required this.name,
    required this.unit,
    required this.seasoning,
    required this.amount,
    required this.missingAmounts,
  });

  final String name, unit;
  final bool seasoning;
  final double? amount;
  final int missingAmounts;

  // Include the total so an old tick never silently covers a changed quantity.
  String get key => jsonEncode([
    seasoning,
    name.trim().toLowerCase(),
    unit,
    amount,
    missingAmounts,
  ]);

  String get quantity {
    final known = RecipeMaterial(
      name: name,
      amount: amount,
      unit: unit,
    ).quantity;
    if (missingAmounts == 0) return known;
    return known.isEmpty ? '用量待补' : '$known + 用量待补';
  }
}

List<ShoppingListItem> buildShoppingList(
  Iterable<Recipe> recipes, {
  Map<int, int> servings = const {},
}) {
  final groups = <String, ShoppingListItem>{};
  final seenIds = <int>{};
  for (final recipe in recipes) {
    if (recipe.id != null && !seenIds.add(recipe.id!)) continue;
    final portions = servings[recipe.id] ?? 1;
    if (portions < 1 || portions > 99) throw ArgumentError('份数应为1到99');
    for (final seasoning in [false, true]) {
      for (final material in seasoning ? recipe.seasonings : recipe.materials) {
        final name = material.name.trim();
        if (name.isEmpty) continue;
        final unit = material.unit.trim();
        final key = jsonEncode([seasoning, name.toLowerCase(), unit]);
        final previous = groups[key];
        final value = material.amount == null
            ? null
            : material.amount! * portions;
        groups[key] = ShoppingListItem(
          name: previous?.name ?? name,
          unit: unit,
          seasoning: seasoning,
          amount: value == null
              ? previous?.amount
              : double.parse(
                  ((previous?.amount ?? 0) + value).toStringAsPrecision(12),
                ),
          missingAmounts:
              (previous?.missingAmounts ?? 0) + (value == null ? 1 : 0),
        );
      }
    }
  }
  return [
    ...groups.values.where((item) => !item.seasoning),
    ...groups.values.where((item) => item.seasoning),
  ];
}

// Keep the recipe totals intact. A comparison is a read-only snapshot, never
// a reservation or deduction from the user's inventory.
class ShoppingNeed {
  const ShoppingNeed(this.item, this.available, this.otherStock);
  final ShoppingListItem item;
  final double available;
  final List<String> otherStock;
  String get name => item.name;
  bool get seasoning => item.seasoning;
  String get quantity => item.quantity;
  double? get shortage {
    final required = item.amount;
    if (required == null || item.missingAmounts > 0) return null;
    if (available >= required) return 0;
    if (otherStock.isNotEmpty) return null;
    return _clean(required - available);
  }

  bool get enough => shortage == 0;
  String get key => available == 0 && otherStock.isEmpty
      ? item.key
      : jsonEncode([item.key, available, otherStock]);
  String _format(double n) =>
      RecipeMaterial(name: name, amount: n, unit: item.unit).quantity;
  String get stockText => [
    if (available > 0 || otherStock.isEmpty) _format(available),
    ...otherStock,
  ].join(' + ');
  String get purchaseText => shortage == null ? result : _format(shortage!);
  String get result {
    final missing = shortage;
    if (missing == null) {
      if (item.amount == null || item.missingAmounts > 0) {
        final lowerBound = _clean((item.amount ?? 0) - available);
        return lowerBound > 0 && otherStock.isEmpty
            ? '至少还需 ${_format(lowerBound)} · 用量待补'
            : '用量待补';
      }
      return '单位待核对';
    }
    return missing == 0 ? '库存足够' : '还需买 ${_format(missing)}';
  }

  String get description => '需要 $quantity · 库存 $stockText';
  String get summary => '$name  $quantity（库存 $stockText，$result）';
}

double _clean(double n) => double.parse(n.toStringAsPrecision(12));

(String, double) kitchenMeasure(String raw) {
  final unit = raw.trim();
  return switch (unit.toLowerCase()) {
    '千克' || '公斤' || 'kg' => ('g', 1000),
    '克' || 'g' => ('g', 1),
    '升' || 'l' => ('ml', 1000),
    '毫升' || 'ml' => ('ml', 1),
    _ => (unit, 1),
  };
}

List<ShoppingNeed> compareShoppingList(
  List<ShoppingListItem> items,
  Iterable<InventoryItem> inventory, {
  DateTime? now,
}) {
  final today = now ?? DateTime.now();
  final pool = <String, Map<String, double>>{};
  for (final batch in inventory) {
    if (batch.amount <= 0 ||
        !batch.amount.isFinite ||
        (batch.remainingDays(today) ?? 0) < 0) {
      continue;
    }
    final (unit, scale) = kitchenMeasure(batch.unit);
    final stock = pool.putIfAbsent(batch.name.trim().toLowerCase(), () => {});
    stock[unit] = _clean((stock[unit] ?? 0) + batch.amount * scale);
  }
  // Different recipe units and food/seasoning rows may share the same stock.
  // Allocate matching units once, then report only unallocated other units.
  final allocations = <double>[];
  for (final item in items) {
    final (unit, scale) = kitchenMeasure(item.unit);
    final stock = pool[item.name.trim().toLowerCase()];
    final amount = stock?[unit] ?? 0.0;
    allocations.add(_clean(amount / scale));
    if (stock != null && amount > 0) {
      final left = _clean(amount - (item.amount ?? 0) * scale);
      stock[unit] = left > 0 ? left : 0;
    }
  }
  return List.generate(items.length, (index) {
    final item = items[index];
    final (unit, _) = kitchenMeasure(item.unit);
    final stocks = pool[item.name.trim().toLowerCase()];
    final other = [
      if (stocks != null)
        for (final e in stocks.entries)
          if (e.key != unit && e.value > 0)
            RecipeMaterial(
              name: item.name,
              amount: e.value,
              unit: e.key,
            ).quantity,
    ]..sort();
    return ShoppingNeed(item, allocations[index], other);
  });
}
