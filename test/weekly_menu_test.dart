import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifeatlas/features/kitchen/data/kitchen_repository.dart';
import 'package:lifeatlas/features/kitchen/domain/kitchen_models.dart';
import 'package:lifeatlas/features/kitchen/domain/meal.dart';
import 'package:lifeatlas/features/kitchen/domain/shopping_list.dart';
import 'package:lifeatlas/features/kitchen/presentation/menu_page.dart';

const eggs = Recipe(
  id: 5,
  name: '蒸蛋',
  materials: [RecipeMaterial(name: '鸡蛋', amount: 3, unit: '个')],
);

class _Kitchen extends KitchenRepository {
  final scheduled = <String, Meal>{};
  final logs = <String, MealReceipt>{};
  ShoppingListState list = const ShoppingListState();
  @override
  Future<List<Recipe>> listRecipes() async => [eggs];
  @override
  Future<List<Meal>> meals(String first, String last) async =>
      scheduled.values.toList();
  @override
  Future<Map<String, MealReceipt>> receipts(String first, String last) async =>
      Map.of(logs);
  @override
  Future<void> setMeal(Meal meal) async {
    scheduled[meal.key] = meal;
  }

  @override
  Future<ShoppingListState> loadShoppingList() async => list;
  @override
  Future<void> saveShoppingList(ShoppingListState state) async {
    list = state;
  }

  @override
  Future<List<InventoryItem>> listInventory() async => [
    InventoryItem(
      id: 3,
      name: '鸡蛋',
      amount: 4,
      unit: '个',
      updatedAt: DateTime.now(),
    ),
  ];
  @override
  Future<MealReceipt> finishMeal(
    Meal meal,
    Recipe recipe, {
    List<RecipeMaterial>? actual,
    MealReceipt? replace,
  }) async => logs[meal.key] = calculateMeal(
    meal.key,
    recipe.name,
    actual ?? ingredientsFor(recipe, meal.portions),
    await listInventory(),
    DateTime.now(),
  );
  @override
  Future<void> undoMeal(MealReceipt receipt) async {
    logs.remove(receipt.id);
  }
}

void main() {
  testWidgets(
    'weekly menu selects two portions, shows net deficit and supports one-tap cook, edit and undo',
    (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repo = _Kitchen();
      await tester.pumpWidget(
        MaterialApp(
          home: MenuPage(repository: repo, recipes: const [eggs]),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder target) async {
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.text('选菜').first);
      await tap(find.text('蒸蛋'));
      await tap(find.text('确定（1）'));
      await tap(find.byTooltip('增加份数'));
      await tap(find.text('按未做菜单生成购物清单'));
      expect(find.text('需要 6个 · 库存 4个'), findsOneWidget);
      expect(find.text('2个'), findsOneWidget);
      expect(repo.list.menuStart, isNotNull);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap(find.text('做完了'));
      expect(repo.logs.values.single.unmatched, ['鸡蛋']);
      await tap(find.text('改用量'));
      await tester.enterText(find.byType(TextField), '3');
      await tap(find.text('更新库存'));
      expect(repo.logs.values.single.changes.single['after'], 1);
      await tap(find.text('撤销'));
      expect(repo.logs, isEmpty);
      expect(find.text('做完了'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
