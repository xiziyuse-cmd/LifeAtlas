import 'dart:convert';
import 'kitchen_models.dart';
import 'shopping_list.dart';

class Meal {
  Meal(this.day, this.recipeId, this.portions);
  final String day;
  final int recipeId, portions;
  String get key => '$day/$recipeId';
  factory Meal.fromMap(Map<String, Object?> row) => Meal(
    row['day'] as String,
    row['recipe_id'] as int,
    row['portions'] as int,
  );
}

class MealReceipt {
  MealReceipt(
    this.id,
    this.name,
    this.ingredients,
    this.changes,
    this.unmatched,
  );
  final String id, name;
  final List<RecipeMaterial> ingredients;
  final List<Map<String, dynamic>> changes;
  final List<String> unmatched;
  String encode() => jsonEncode({
    'ingredients': ingredients.map((e) => e.toMap()).toList(),
    'changes': changes,
    'unmatched': unmatched,
  });
  factory MealReceipt.read(Map<String, Object?> row) {
    final map = jsonDecode(row['detail'] as String) as Map;
    return MealReceipt(
      row['entry_id'] as String,
      row['name'] as String,
      (map['ingredients'] as List)
          .map((e) => RecipeMaterial.fromMap(e as Map<String, dynamic>))
          .toList(),
      (map['changes'] as List).cast<Map<String, dynamic>>(),
      (map['unmatched'] as List).cast<String>(),
    );
  }
}

List<RecipeMaterial> ingredientsFor(Recipe recipe, int count) => [
  for (final item in buildShoppingList([recipe], servings: {recipe.id!: count}))
    RecipeMaterial(
      name: item.name,
      amount: item.amount,
      unit: item.unit,
      remark: item.missingAmounts > 0 ? '用量待补' : '',
    ),
];

MealReceipt calculateMeal(
  String id,
  String name,
  List<RecipeMaterial> ingredients,
  List<InventoryItem> batches,
  DateTime today,
) {
  final before = <int, InventoryItem>{for (final b in batches) b.id!: b};
  final amounts = {for (final b in batches) b.id!: b.amount};
  final unmatched = <String>{};
  double clean(double n) => double.parse(n.toStringAsPrecision(12));
  for (final m in ingredients) {
    if (m.amount == null || m.remark.isNotEmpty) unmatched.add(m.name);
    if (m.amount == null) continue;
    if (m.amount! < 0 || !m.amount!.isFinite) {
      throw const FormatException('用量无效');
    }
    final (unit, scale) = kitchenMeasure(m.unit);
    var left = clean(m.amount! * scale);
    for (final b in batches) {
      if (left <= 0) break;
      if ((b.remainingDays(today) ?? 0) < 0 ||
          b.name.trim().toLowerCase() != m.name.trim().toLowerCase()) {
        continue;
      }
      final (batchUnit, factor) = kitchenMeasure(b.unit);
      if (batchUnit != unit) continue;
      final available = clean(amounts[b.id]! * factor);
      if (available <= 0) continue;
      amounts[b.id!] = left >= available
          ? 0.0
          : clean((available - left) / factor);
      left = clean(left - available);
    }
    if (left > 0) unmatched.add(m.name);
  }
  return MealReceipt(id, name, ingredients, [
    for (final b in before.values)
      if (amounts[b.id] != b.amount)
        {
          'id': b.id,
          'name': b.name,
          'unit': b.unit,
          'before': b.amount,
          'after': amounts[b.id],
        },
  ], unmatched.toList());
}
