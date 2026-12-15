import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../../../core/database/app_database.dart';
import '../domain/kitchen_models.dart';
import '../domain/shopping_list.dart';
import '../domain/meal.dart';
import 'community_images.dart';

class KitchenRepository {
  KitchenRepository({AppDatabase? database})
    : _database = database ?? AppDatabase();
  final AppDatabase _database;

  // Retained for compatibility; fixed preset import was retired in 2.3.0.
  Future<void> initializePresets() async {}

  Future<ShoppingListState> loadShoppingList() async {
    final db = await _database.database;
    final rows = await db.query(
      'app_settings',
      where: 'setting_key = ?',
      whereArgs: ['kitchen_shopping_list'],
    );
    if (rows.isEmpty) return const ShoppingListState();
    final saved = ShoppingListState.decode(
      rows.single['setting_value'] as String,
    );
    final start = DateTime.tryParse(saved.menuStart ?? '');
    if (start == null) return saved;
    final end = DateTime(start.year, start.month, start.day + 6);
    final remaining = await db.rawQuery(
      '''
      SELECT p.recipe_id, SUM(p.portions) AS portions
      FROM meal_plan p LEFT JOIN meal_log l ON l.day=p.day AND l.recipe_id=p.recipe_id
      WHERE p.day BETWEEN ? AND ? AND p.day>=? AND l.entry_id IS NULL
      GROUP BY p.recipe_id
    ''',
      [kitchenDate(start), kitchenDate(end), kitchenDate(DateTime.now())],
    );
    final servings = {
      for (final row in remaining)
        row['recipe_id'] as int: row['portions'] as int,
    };
    if (servings.values.any((n) => n > 99)) throw StateError('单道菜合计不能超过 99 份');
    return ShoppingListState(
      recipeIds: servings.keys.toSet(),
      servings: servings,
      prepared: saved.prepared,
      menuStart: saved.menuStart,
    );
  }

  Future<void> saveShoppingList(ShoppingListState state) async {
    final db = await _database.database;
    await db.insert('app_settings', {
      'setting_key': 'kitchen_shopping_list',
      'setting_value': state.encode(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String> _owner(DatabaseExecutor tx) async {
    final rows = await tx.query(
      'app_settings',
      where: 'setting_key = ?',
      whereArgs: ['mobile_identity_v1'],
    );
    return rows.isEmpty
        ? ''
        : (jsonDecode(rows.first['setting_value'] as String) as Map)['ownerId']
              as String;
  }

  Future<List<Recipe>> listRecipes() async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      'SELECT r.*, (SELECT COUNT(*) FROM cooking_record c WHERE c.recipe_id = r.id) AS cook_count FROM recipe r WHERE is_deleted = 0 AND (source_type != \'public\' OR public_active = 1) AND (source_type = \'public\' OR owner_id = ? OR owner_id = \'\') ORDER BY id DESC',
      [await _owner(db)],
    );
    final result = <Recipe>[];
    for (final row in rows) {
      final id = row['id'] as int;
      final materials = await db.query(
        'recipe_material',
        where: 'recipe_id = ?',
        whereArgs: [id],
        orderBy: 'sort, id',
      );
      final seasonings = await db.query(
        'recipe_seasoning',
        where: 'recipe_id = ?',
        whereArgs: [id],
        orderBy: 'sort, id',
      );
      final steps = await db.query(
        'recipe_step',
        where: 'recipe_id = ?',
        whereArgs: [id],
        orderBy: 'sort, id',
      );
      result.add(
        Recipe.fromMap(
          {
            'name': row['name'],
            'image': row['image'],
            'categories': jsonDecode(row['category'] as String),
            'difficulty': row['difficulty'],
            'cookTime': row['cook_time'],
            'materials': materials,
            'seasonings': seasonings,
            'steps': steps
                .map(
                  (s) => {
                    ...s,
                    'name': s['step_name'],
                    'parallelWithPrevious': s['parallel_with_previous'] == 1,
                    'materials': jsonDecode(s['materials'] as String),
                    'seasonings': jsonDecode(s['seasonings'] as String),
                  },
                )
                .toList(),
          },
          id: id,
          sourceType: row['source_type'] as String,
          cookCount: row['cook_count'] as int,
        ),
      );
    }
    return result;
  }

  Future<int> saveRecipe(Recipe recipe) async {
    recipe.validate();
    final db = await _database.database;
    if (recipe.id != null) {
      final current = await db.query(
        'recipe',
        where: 'id = ?',
        whereArgs: [recipe.id],
      );
      if (current.isNotEmpty &&
          current.first['source_type'] == 'public' &&
          recipe.image.isNotEmpty) {
        recipe = Recipe.fromMap(
          {
            ...recipe.toMap(),
            'image': await CommunityImages.personalCopy(recipe.image),
          },
          id: recipe.id,
          sourceType: recipe.sourceType,
        );
      }
    }
    return db.transaction(
      (tx) => _save(
        tx,
        recipe,
        source: recipe.sourceType == 'ai' ? 'ai' : 'personal',
      ),
    );
  }

  Future<int> _save(
    DatabaseExecutor tx,
    Recipe recipe, {
    String source = 'personal',
    bool copyPreset = true,
  }) async {
    final now = DateTime.now().toIso8601String();
    final values = {
      'name': recipe.name.trim(),
      'image': recipe.image,
      'category': jsonEncode(recipe.categories),
      'difficulty': recipe.difficulty,
      'cook_time': recipe.totalDuration,
      'source_type': source,
      'update_time': now,
      'owner_id': source == 'public' ? '' : await _owner(tx),
    };
    var id = recipe.id;
    if (id != null) {
      final current = await tx.query(
        'recipe',
        where: 'id = ? AND is_deleted = 0',
        whereArgs: [id],
      );
      if (current.isEmpty) {
        throw StateError('菜谱已删除，请返回刷新');
      }
      if (current.first['owner_id'] != '' &&
          current.first['owner_id'] != await _owner(tx)) {
        throw StateError('无法编辑其他用户的菜谱');
      }
      if (copyPreset &&
          ['preset', 'public'].contains(current.first['source_type'])) {
        id = null;
      }
    }
    if (id == null) {
      id = await tx.insert('recipe', {...values, 'create_time': now});
    } else {
      await tx.update('recipe', values, where: 'id = ?', whereArgs: [id]);
      for (final table in [
        'recipe_material',
        'recipe_seasoning',
        'recipe_step',
      ]) {
        await tx.delete(table, where: 'recipe_id = ?', whereArgs: [id]);
      }
    }
    for (final entry in {
      'recipe_material': recipe.materials,
      'recipe_seasoning': recipe.seasonings,
    }.entries) {
      for (final m in entry.value) {
        await tx.insert(entry.key, {...m.toMap(), 'recipe_id': id});
      }
    }
    for (var i = 0; i < recipe.steps.length; i++) {
      final s = recipe.steps[i];
      await tx.insert('recipe_step', {
        'recipe_id': id,
        'step_name': s.name,
        'content': s.content,
        'duration': s.duration,
        'parallel_with_previous': i > 0 && s.parallelWithPrevious ? 1 : 0,
        'sort': i,
        'materials': jsonEncode(s.materials),
        'seasonings': jsonEncode(s.seasonings),
        'image': s.image,
        'video': s.video,
      });
    }
    if (source != 'public') {
      await tx.rawInsert(
        'INSERT OR REPLACE INTO recipe_sync_queue(recipe_id,deleted,version) VALUES(?,0,?)',
        [id, now],
      );
    }
    return id;
  }

  Future<void> applyPublicRecipes(List<Map<String, dynamic>> values) async {
    final recipes = values.map((v) {
      final r = Recipe.fromMap(v, sourceType: 'public');
      r.validate();
      return r;
    }).toList();
    final db = await _database.database;
    await db.transaction((tx) async {
      await tx.update(
        'recipe',
        {'public_active': 0},
        where: 'source_type = ?',
        whereArgs: ['public'],
      );
      for (var i = 0; i < values.length; i++) {
        final v = values[i],
            old = await tx.query(
              'recipe',
              where: 'public_id = ? AND source_type = ?',
              whereArgs: [v['publicId'], 'public'],
              limit: 1,
            );
        final r = Recipe.fromMap(
          recipes[i].toMap(),
          id: old.isEmpty ? null : old.first['id'] as int,
          sourceType: 'public',
        );
        if (old.isNotEmpty && old.first['is_deleted'] == 1) {
          continue;
        }
        final id = await _save(tx, r, source: 'public', copyPreset: false);
        await tx.update(
          'recipe',
          {
            'public_id': v['publicId'],
            'public_revision': v['revision'],
            'public_active': 1,
          },
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    });
  }

  Future<void> deleteRecipe(int id) async {
    final db = await _database.database;
    await db.transaction((tx) async {
      final rows = await tx.query('recipe', where: 'id = ?', whereArgs: [id]);
      if (rows.isEmpty) {
        return;
      }
      if (rows.first['owner_id'] != '' &&
          rows.first['owner_id'] != await _owner(tx)) {
        throw StateError('无法删除其他用户的菜谱');
      }
      await tx.update(
        'recipe',
        {'is_deleted': 1},
        where: 'id = ?',
        whereArgs: [id],
      );
      if (rows.first['source_type'] != 'public') {
        await tx.rawInsert(
          'INSERT OR REPLACE INTO recipe_sync_queue(recipe_id,deleted,version) VALUES(?,1,?)',
          [id, DateTime.now().toIso8601String()],
        );
      }
    });
  }

  Future<List<Meal>> meals(String first, String last) async =>
      (await (await _database.database).query(
        'meal_plan',
        where: 'day BETWEEN ? AND ?',
        whereArgs: [first, last],
        orderBy: 'day,recipe_id',
      )).map(Meal.fromMap).toList();

  Future<void> setMeal(Meal meal) async {
    final db = await _database.database;
    await db.transaction((tx) async {
      if (await _readReceipt(tx, meal.key) != null) {
        throw StateError('这道菜已完成，请先撤销');
      }
      if (meal.portions == 0) {
        await tx.delete(
          'meal_plan',
          where: 'day=? AND recipe_id=?',
          whereArgs: [meal.day, meal.recipeId],
        );
      } else {
        await tx.insert('meal_plan', {
          'day': meal.day,
          'recipe_id': meal.recipeId,
          'portions': meal.portions,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }

  Future<Map<String, MealReceipt>> receipts(String first, String last) async {
    final rows = await (await _database.database).query(
      'meal_log',
      where: 'day BETWEEN ? AND ?',
      whereArgs: [first, last],
    );
    return {
      for (final row in rows) row['entry_id'] as String: MealReceipt.read(row),
    };
  }

  Future<MealReceipt?> _readReceipt(DatabaseExecutor tx, String id) async {
    final rows = await tx.query(
      'meal_log',
      where: 'entry_id=?',
      whereArgs: [id],
    );
    return rows.isEmpty ? null : MealReceipt.read(rows.single);
  }

  Future<void> _reverse(Transaction tx, MealReceipt receipt) async {
    for (final change in receipt.changes) {
      final changed = await tx.update(
        'ingredient_inventory',
        {'amount': change['before'], 'update_time': change['previousTime']},
        where: 'id=? AND name=? AND unit=? AND amount=? AND update_time=?',
        whereArgs: [
          change['id'],
          change['name'],
          change['unit'],
          change['after'],
          change['time'],
        ],
      );
      if (changed != 1) throw StateError('关联库存已变更，请先撤销后续操作或在库存页调整');
    }
    await tx.delete('meal_log', where: 'entry_id=?', whereArgs: [receipt.id]);
  }

  Future<void> undoMeal(MealReceipt receipt) async {
    await (await _database.database).transaction((tx) async {
      final saved = await _readReceipt(tx, receipt.id);
      if (saved == null) return;
      if (saved.encode() != receipt.encode()) throw StateError('记录已更新，请重新打开菜单');
      await _reverse(tx, saved);
    });
  }

  Future<MealReceipt> finishMeal(
    Meal meal,
    Recipe recipe, {
    List<RecipeMaterial>? actual,
    MealReceipt? replace,
  }) async {
    final now = DateTime.now();
    if (meal.day != kitchenDate(now) ||
        recipe.id != meal.recipeId ||
        meal.portions < 1 ||
        meal.portions > 99) {
      throw StateError('请查看今天的菜单');
    }
    final db = await _database.database;
    return db.transaction((tx) async {
      final old = await _readReceipt(tx, meal.key);
      if (replace != null) {
        if (old == null || old.encode() != replace.encode()) {
          throw StateError('制作记录已变更');
        }
        await _reverse(tx, old);
      } else if (old != null) {
        return old;
      }
      final rows = await tx.query(
        'ingredient_inventory',
        where: 'amount>0',
        orderBy: 'expire_date IS NULL,expire_date,id',
      );
      final receipt = calculateMeal(
        meal.key,
        recipe.name,
        actual ?? ingredientsFor(recipe, meal.portions),
        rows.map(InventoryItem.fromMap).toList(),
        now,
      );
      for (final c in receipt.changes) {
        c['time'] = now.toIso8601String();
        c['previousTime'] = rows.firstWhere(
          (r) => r['id'] == c['id'],
        )['update_time'];
        await tx.update(
          'ingredient_inventory',
          {'amount': c['after'], 'update_time': c['time']},
          where: 'id=?',
          whereArgs: [c['id']],
        );
      }
      await tx.insert('meal_plan', {
        'day': meal.day,
        'recipe_id': meal.recipeId,
        'portions': meal.portions,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await tx.insert('meal_log', {
        'day': meal.day,
        'entry_id': meal.key,
        'name': recipe.name,
        'recipe_id': meal.recipeId,
        'detail': receipt.encode(),
      });
      return receipt;
    });
  }

  Future<String> useUp(InventoryItem item) async {
    final stamp = DateTime.now().toIso8601String();
    final changed = await (await _database.database).update(
      'ingredient_inventory',
      {'amount': 0.0, 'update_time': stamp},
      where: 'id=? AND amount=? AND name=? AND unit=?',
      whereArgs: [item.id, item.amount, item.name, item.unit],
    );
    if (changed != 1) throw StateError('库存已变化，请刷新');
    return stamp;
  }

  Future<void> undoUseUp(InventoryItem item, String stamp) async {
    final changed = await (await _database.database).update(
      'ingredient_inventory',
      {'amount': item.amount, 'update_time': item.updatedAt.toIso8601String()},
      where: 'id=? AND amount=0 AND update_time=?',
      whereArgs: [item.id, stamp],
    );
    if (changed != 1) throw StateError('库存已变化，已保留最新记录');
  }

  Future<List<InventoryItem>>
  listInventory() async => (await (await _database.database).query(
    'ingredient_inventory',
    orderBy:
        'CASE WHEN expire_date IS NULL THEN 1 ELSE 0 END, expire_date ASC, id DESC',
  )).map(InventoryItem.fromMap).toList();
  Future<List<FoodBaseInfo>> listFoodBaseInfo() async =>
      (await (await _database.database).query(
        'food_base_info',
        orderBy: 'category, name',
      )).map(FoodBaseInfo.fromMap).toList();
  Future<void> saveInventory(InventoryItem item) async {
    if (item.name.trim().isEmpty ||
        item.unit.trim().isEmpty ||
        !item.amount.isFinite ||
        item.amount < 0) {
      throw const FormatException('请填写食材名称、非负数量和单位');
    }
    if (item.shelfLifeDays != null && item.shelfLifeDays! <= 0) {
      throw const FormatException('保质期需要填写正整数天数');
    }
    final db = await _database.database;
    final values = {
      ...item.toMap(),
      'name': item.name.trim(),
      'unit': item.unit.trim(),
      'update_time': DateTime.now().toIso8601String(),
    };
    if (item.id == null) {
      await db.insert('ingredient_inventory', values);
    } else {
      await db.update(
        'ingredient_inventory',
        values,
        where: 'id = ?',
        whereArgs: [item.id],
      );
    }
  }

  Future<void> deleteInventory(int id) async => (await _database.database)
      .delete('ingredient_inventory', where: 'id = ?', whereArgs: [id]);
  Future<void> saveRecord(CookingRecord record) async {
    if (record.score < 1 || record.score > 5) {
      throw const FormatException('评分须为 1－5 星');
    }
    final db = await _database.database;
    await db.insert('cooking_record', {
      'recipe_id': record.recipeId,
      'recipe_name': record.recipeName,
      'image': record.image,
      'score': record.score,
      'remark': record.remark,
      'create_time': record.date.toIso8601String(),
    });
  }

  Future<List<CookingRecord>> listRecords() async =>
      (await (await _database.database).query(
            'cooking_record',
            orderBy: 'create_time DESC, id DESC',
          ))
          .map(
            (m) => CookingRecord(
              id: m['id'] as int,
              recipeId: m['recipe_id'] as int,
              recipeName: m['recipe_name'] as String,
              date: DateTime.parse(m['create_time'] as String),
              image: m['image'] as String,
              score: m['score'] as int,
              remark: m['remark'] as String,
            ),
          )
          .toList();
}
