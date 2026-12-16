import 'package:flutter/material.dart';
import '../data/kitchen_repository.dart';
import '../domain/kitchen_models.dart';
import '../domain/meal.dart';
import 'kitchen_widgets.dart';
import 'usage_dialog.dart';
import 'shopping_list_page.dart';
import 'recipe_detail_page.dart';

class MenuPage extends StatefulWidget {
  const MenuPage({super.key, required this.repository, required this.recipes});
  final KitchenRepository repository;
  final List<Recipe> recipes;
  @override
  State<MenuPage> createState() => _MenuPageState();
}

class _MenuPageState extends State<MenuPage> {
  final today = DateUtils.dateOnly(DateTime.now());
  late DateTime first = today;
  DateTime day(int i) => DateTime(first.year, first.month, first.day + i);
  List<Meal> meals = [];
  Map<String, MealReceipt> done = {};
  bool busy = true;
  String? error;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([Future<void> Function()? write]) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (write != null) await write();
      final a = kitchenDate(first), b = kitchenDate(day(6));
      final recipes = widget.recipes.map((r) => r.id).toSet();
      final saved = await widget.repository.meals(a, b);
      final records = await widget.repository.receipts(a, b);
      if (mounted) {
        setState(() {
          meals = saved.where((m) => recipes.contains(m.recipeId)).toList();
          done = records;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => error = e is StateError ? e.message : '菜单操作失败，请刷新');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> choose(String date) async {
    final existing = meals
        .where((m) => m.day == date)
        .map((m) => m.recipeId)
        .toSet();
    final selected = await showDialog<Set<int>>(
      context: context,
      builder: (_) => RecipePicker(recipes: widget.recipes, selected: existing),
    );
    if (selected == null || !mounted) return;
    await load(() async {
      for (final id in selected.difference(existing)) {
        await widget.repository.setMeal(Meal(date, id, 1));
      }
      for (final id in existing.difference(selected)) {
        final meal = Meal(date, id, 0);
        if (!done.containsKey(meal.key)) await widget.repository.setMeal(meal);
      }
    });
  }

  Future<void> adjust(Meal m, Recipe r, MealReceipt receipt) async {
    final actual = await editUsage(context, receipt);
    if (!mounted || actual == null) return;
    await load(() async {
      await widget.repository.finishMeal(
        m,
        r,
        actual: actual,
        replace: receipt,
      );
    });
  }

  Widget dish(Meal m) {
    final recipe = widget.recipes.firstWhere((r) => r.id == m.recipeId);
    final receipt = done[m.key];
    final current = m.day == kitchenDate(DateTime.now());
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: busy
                ? null
                : () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => RecipeDetailPage(
                          recipe: recipe,
                          repository: widget.repository,
                          meal: m,
                        ),
                      ),
                    );
                    if (mounted) await load();
                  },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      receipt?.name ?? recipe.name,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  const Icon(Icons.chevron_right, size: 20),
                ],
              ),
            ),
          ),
          if (receipt == null)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                IconButton(
                  tooltip: m.portions == 1 ? '移出菜单' : '减少份数',
                  onPressed: busy
                      ? null
                      : () => load(
                          () => widget.repository.setMeal(
                            Meal(m.day, m.recipeId, m.portions - 1),
                          ),
                        ),
                  icon: Icon(
                    m.portions == 1
                        ? Icons.remove_circle_outline
                        : Icons.remove,
                  ),
                ),
                Text('${m.portions} 份'),
                IconButton(
                  tooltip: '增加份数',
                  onPressed: busy || m.portions >= 99
                      ? null
                      : () => load(
                          () => widget.repository.setMeal(
                            Meal(m.day, m.recipeId, m.portions + 1),
                          ),
                        ),
                  icon: const Icon(Icons.add),
                ),
                if (current)
                  FilledButton.tonal(
                    onPressed: busy
                        ? null
                        : () => load(() async {
                            await widget.repository.finishMeal(m, recipe);
                          }),
                    child: const Text('做完了'),
                  ),
              ],
            )
          else ...[
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('已做 · ${m.portions} 份'),
                if (current)
                  TextButton(
                    onPressed: busy ? null : () => adjust(m, recipe, receipt),
                    child: const Text('改用量'),
                  ),
                TextButton(
                  onPressed: busy
                      ? null
                      : () => load(() => widget.repository.undoMeal(receipt)),
                  child: const Text('撤销'),
                ),
              ],
            ),
            if (receipt.unmatched.isNotEmpty)
              Text(
                '未足额扣减 · ${receipt.unmatched.join('、')}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final portions = <int, int>{};
    for (final m in meals) {
      if (!done.containsKey(m.key) &&
          m.day.compareTo(kitchenDate(today)) >= 0) {
        portions[m.recipeId] = (portions[m.recipeId] ?? 0) + m.portions;
      }
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('每周菜单'),
        actions: [
          IconButton(
            tooltip: '选择起始日',
            icon: const Icon(Icons.date_range),
            onPressed: busy
                ? null
                : () async {
                    final d = await showDatePicker(
                      context: context,
                      initialDate: first,
                      firstDate: DateTime(2000),
                      lastDate: DateTime(2100),
                    );
                    if (d != null && mounted) {
                      first = d;
                      await load();
                    }
                  },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            TextButton(onPressed: () => load(), child: Text('$error · 刷新')),
          for (var i = 0; i < 7; i++)
            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${DateUtils.isSameDay(day(i), today) ? '今天 · ' : ''}${day(i).month}月${day(i).day}日  周${'一二三四五六日'[day(i).weekday - 1]}',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        if (!day(i).isBefore(today))
                          TextButton(
                            onPressed: busy
                                ? null
                                : () => choose(kitchenDate(day(i))),
                            child: const Text('选菜'),
                          ),
                      ],
                    ),
                    for (final m in meals.where(
                      (m) => m.day == kitchenDate(day(i)),
                    ))
                      dish(m),
                  ],
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.all(16),
        child: FilledButton(
          onPressed: busy || portions.isEmpty || error != null
              ? null
              : () {
                  if (portions.values.any((n) => n > 99)) {
                    kitchenError(context, '单道菜合计不能超过 99 份');
                    return;
                  }
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ShoppingListPage(
                        repository: widget.repository,
                        recipeIds: portions.keys.toSet(),
                        menuServings: portions,
                        menuStart: kitchenDate(first),
                      ),
                    ),
                  );
                },
          child: const Text('按未做菜单生成购物清单'),
        ),
      ),
    );
  }
}
