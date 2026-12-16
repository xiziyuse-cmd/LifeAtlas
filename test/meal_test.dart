import 'package:flutter_test/flutter_test.dart';
import 'package:lifeatlas/features/kitchen/data/kitchen_repository.dart';
import 'package:lifeatlas/features/kitchen/domain/kitchen_models.dart';
import 'package:lifeatlas/features/kitchen/domain/meal.dart';
import 'support/test_database.dart';
import 'package:lifeatlas/features/kitchen/domain/shopping_list.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final today = DateTime.now();
  final date = kitchenDate(today);
  const recipe = Recipe(
    id: 9,
    name: '牛肉汤',
    materials: [
      RecipeMaterial(name: '牛肉', amount: 150, unit: 'g'),
      RecipeMaterial(name: '水', amount: 1, unit: '升'),
      RecipeMaterial(name: '葱'),
    ],
  );
  InventoryItem stock(String name, double n, String unit, int days) =>
      InventoryItem(
        name: name,
        amount: n,
        unit: unit,
        updatedAt: today,
        expireDate: DateTime(today.year, today.month, today.day + days),
      );
  test(
    'linked menu recalculates remaining portions on reopen, adjustment and undo',
    () async {
      final db = await openTestAppDatabase();
      addTearDown(db.close);
      final repo = KitchenRepository(database: db);
      final todayMeal = Meal(date, 9, 2);
      await repo.setMeal(todayMeal);
      final tomorrow = kitchenDate(
        DateTime(today.year, today.month, today.day + 1),
      );
      await repo.setMeal(Meal(tomorrow, 9, 1));
      await repo.saveShoppingList(
        ShoppingListState(menuStart: date, recipeIds: {9}, servings: {9: 3}),
      );
      expect((await repo.loadShoppingList()).portions(9), 3);
      final receipt = await repo.finishMeal(todayMeal, recipe);
      expect((await repo.loadShoppingList()).portions(9), 1);
      await repo.setMeal(Meal(tomorrow, 9, 0));
      expect((await repo.loadShoppingList()).recipeIds, isEmpty);
      await repo.undoMeal(receipt);
      expect((await repo.loadShoppingList()).portions(9), 2);
    },
  );
  test(
    'menu totals consume once in expiry order, edit from original, restore all lots',
    () async {
      final db = await openTestAppDatabase();
      addTearDown(db.close);
      final repo = KitchenRepository(database: db);
      final m = Meal(date, 9, 2);
      await repo.setMeal(m);
      expect((await repo.meals(date, date)).single.portions, 2);
      for (final batch in [
        stock('牛肉', 0.5, '公斤', 4),
        stock('牛肉', 100, '克', 0),
        stock('牛肉', 10, 'g', -1),
        stock('水', 500, 'ml', 8),
      ]) {
        await repo.saveInventory(batch);
      }
      Future<List<double>> levels() async =>
          (await repo.listInventory()).map((i) => i.amount).toList();
      final receipts = await Future.wait([
        repo.finishMeal(m, recipe),
        repo.finishMeal(m, recipe),
      ]);
      expect(receipts.first.encode(), receipts.last.encode());
      expect(await levels(), [10, 0, 0.3, 0]);
      expect(receipts.first.unmatched, containsAll(['葱', '水']));
      final saved = (await repo.receipts(date, date))[m.key]!;
      final changed = await repo.finishMeal(
        m,
        recipe,
        replace: saved,
        actual: const [RecipeMaterial(name: '牛肉', amount: 120, unit: 'g')],
      );
      expect(await levels(), [10, 0, 0.48, 500]);
      await expectLater(repo.undoMeal(saved), throwsStateError);
      await repo.undoMeal(changed);
      await repo.undoMeal(changed);
      expect(await levels(), [10, 100, 0.5, 500]);
      expect(await repo.receipts(date, date), isEmpty);
      expect((await repo.meals(date, date)).single.portions, 2);
    },
  );
  test(
    'undo rolls back atomically if a later inventory edit conflicts',
    () async {
      final db = await openTestAppDatabase();
      addTearDown(db.close);
      final repo = KitchenRepository(database: db);
      await repo.saveInventory(stock('牛肉', 100, 'g', 1));
      await repo.saveInventory(stock('牛肉', 100, 'g', 2));
      final receipt = await repo.finishMeal(Meal(date, 9, 1), recipe);
      final last = (await repo.listInventory()).last;
      final stamp = await repo.useUp(last);
      await expectLater(repo.undoMeal(receipt), throwsStateError);
      expect((await repo.listInventory()).map((e) => e.amount), [0, 0]);
      await repo.undoUseUp(last, stamp);
      await repo.undoMeal(receipt);
      expect((await repo.listInventory()).map((e) => e.amount), [100, 100]);
    },
  );
}
