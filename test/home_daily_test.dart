import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifeatlas/features/home/data/home_repository.dart';
import 'package:lifeatlas/features/kitchen/data/kitchen_repository.dart';
import 'package:lifeatlas/features/kitchen/domain/kitchen_models.dart';
import 'package:lifeatlas/features/kitchen/domain/meal.dart';
import 'package:lifeatlas/features/skincare/data/skincare_repository.dart';
import 'support/test_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'calendar keeps plans separate and only shows recorded steps and enabled modules',
    () async {
      final db = await openTestAppDatabase();
      addTearDown(db.close);
      final home = HomeRepository(database: db);
      final skin = SkincareRepository(database: db);
      final kitchen = KitchenRepository(database: db);
      final date = kitchenDate(DateTime.now());
      final day = DateTime.parse(date);
      final conn = await db.database;
      final id = await kitchen.saveRecipe(
        const Recipe(
          name: '煎蛋',
          materials: [RecipeMaterial(name: '鸡蛋', amount: 2, unit: '个')],
          steps: [RecipeStep(name: '煎', content: '翻面', duration: 3)],
        ),
      );
      final recipe = (await kitchen.listRecipes()).firstWhere(
        (r) => r.id == id,
      );
      final meal = Meal(date, id, 2);
      await kitchen.setMeal(meal);
      final plan = (await home.loadMonth(day, kitchen: true))[day]!;
      expect(plan.plannedMeals, ['煎蛋 × 2份']);
      expect(plan.hasAnyRecord, false);
      await kitchen.finishMeal(meal, recipe);
      for (final period in ['am', 'pm']) {
        await conn.insert('skincare_executions', {
          'date': date,
          'period': period,
          'data': jsonEncode({
            'steps': [
              {'name': '面霜'},
              {'name': '精华'},
            ],
            'states': period == 'am'
                ? ['done', 'skipped']
                : ['pending', 'pending'],
          }),
        });
      }
      await skin.saveSetting('change/$date', ['干燥']);
      final shown = (await home.loadMonth(
        day,
        kitchen: true,
        skincare: true,
      ))[day]!;
      expect(shown.care, ['早间已用 · 面霜', '肤况变化 · 干燥']);
      expect(shown.plannedMeals, isEmpty);
      expect(shown.meals, ['煎蛋']);
      expect((await home.loadMonth(day))[day], isNull);
      await skin.saveSetting('change/$date', []);
      expect((await home.loadMonth(day, skincare: true))[day]!.care, [
        '早间已用 · 面霜',
      ]);
    },
  );
}
