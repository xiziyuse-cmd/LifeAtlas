import 'package:flutter/material.dart';
import '../data/kitchen_ai_service.dart';
import '../data/kitchen_repository.dart';
import '../data/recipe_cloud_sync.dart';
import '../domain/kitchen_models.dart';
import 'inventory_form_dialog.dart';
import 'kitchen_recommendation_page.dart';
import 'kitchen_widgets.dart';
import 'recipe_detail_page.dart';
import 'recipe_form_page.dart';
import 'shopping_list_page.dart';
import 'menu_page.dart';

class KitchenPage extends StatefulWidget {
  const KitchenPage({
    super.key,
    required this.repository,
    required this.aiService,
    this.cloudSync,
    this.initialTab = 0,
  });
  final KitchenRepository repository;
  final KitchenAiService aiService;
  final RecipeCloudSync? cloudSync;
  final int initialTab;
  @override
  State<KitchenPage> createState() => _KitchenPageState();
}

class _KitchenPageState extends State<KitchenPage> with WidgetsBindingObserver {
  final _search = TextEditingController();
  List<Recipe> _recipes = [];
  List<InventoryItem> _inventory = [];
  bool _loading = true;
  bool _shopping = false;
  bool _loadingSelection = false;
  final _selectedRecipes = <int>{};
  String? _error;
  String? _cloudStatus;
  bool _cloudBusy = false;

  List<Recipe> get _visibleRecipes {
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) return _recipes;
    return _recipes
        .where(
          (recipe) => [
            recipe.name,
            ...recipe.categories,
            ...recipe.materials.map((e) => e.name),
            ...recipe.seasonings.map((e) => e.name),
          ].join(' ').toLowerCase().contains(query),
        )
        .toList();
  }

  @override
  void initState() {
    super.initState();
    _search.addListener(_refreshSearch);
    _load();
    WidgetsBinding.instance.addObserver(this);
    _syncCloud();
  }

  void _refreshSearch() => setState(() {});
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _search.removeListener(_refreshSearch);
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        widget.repository.listRecipes(),
        widget.repository.listInventory(),
      ]);
      if (!mounted) return;
      setState(() {
        _recipes = results[0] as List<Recipe>;
        _selectedRecipes.retainAll(_recipes.map((r) => r.id).whereType<int>());
        _inventory = results[1] as List<InventoryItem>;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '加载失败：$error';
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _syncCloud();
    }
  }

  Future<void> _syncCloud() async {
    if (widget.cloudSync == null || _cloudBusy) return;
    setState(() => _cloudBusy = true);
    try {
      final status = await widget.cloudSync!.synchronize();
      if (mounted) {
        setState(() => _cloudStatus = status);
        await _load();
      }
    } catch (_) {
      if (mounted) setState(() => _cloudStatus = '菜谱已保存在本机，联网后可重试同步');
    } finally {
      if (mounted) setState(() => _cloudBusy = false);
    }
  }

  Future<void> _open(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    if (mounted) {
      await _load();
      _syncCloud();
    }
  }

  Future<void> _editInventory([InventoryItem? item]) async {
    try {
      final foods = await widget.repository.listFoodBaseInfo();
      if (!mounted) return;
      final value = await Navigator.push<InventoryItem>(
        context,
        MaterialPageRoute(
          builder: (_) => InventoryFormDialog(
            item: item,
            foods: foods,
            onSave: widget.repository.saveInventory,
          ),
        ),
      );
      if (value == null || !mounted) return;
      await _load();
    } catch (error) {
      if (mounted) kitchenError(context, error);
    }
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
    initialIndex: widget.initialTab,
    length: 2,
    child: Column(
      children: [
        const TabBar(
          tabs: [
            Tab(text: '菜谱'),
            Tab(text: '库存'),
          ],
        ),
        if (widget.cloudSync != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _cloudBusy
                        ? '正在同步菜谱…'
                        : _cloudStatus ?? '公共菜谱由管理员公开；个人菜谱按用户隔离',
                    style: Theme.of(context).textTheme.bodySmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: '刷新公共菜谱与同步',
                  onPressed: _cloudBusy ? null : _syncCloud,
                  icon: const Icon(Icons.sync),
                ),
              ],
            ),
          ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
              ? Center(
                  child: TextButton(
                    onPressed: _load,
                    child: Text('$_error\n点击重试'),
                  ),
                )
              : TabBarView(children: [_recipesView(), _inventoryView()]),
        ),
      ],
    ),
  );

  Future<void> _toggleShopping() async {
    if (_shopping) {
      setState(() => _shopping = false);
      return;
    }
    setState(() => _loadingSelection = true);
    try {
      final saved = await widget.repository.loadShoppingList();
      if (!mounted) return;
      _search.clear();
      setState(() {
        _selectedRecipes
          ..clear()
          ..addAll(
            saved.recipeIds.intersection(
              _recipes.map((r) => r.id).whereType<int>().toSet(),
            ),
          );
        _shopping = true;
      });
    } catch (error) {
      if (mounted) kitchenError(context, '菜谱选择加载失败，请重试');
    } finally {
      if (mounted) setState(() => _loadingSelection = false);
    }
  }

  void _selectRecipe(Recipe recipe) {
    final id = recipe.id;
    if (id == null) return;
    setState(() {
      _selectedRecipes.contains(id)
          ? _selectedRecipes.remove(id)
          : _selectedRecipes.add(id);
    });
  }

  Widget _recipesView() => Column(
    children: [
      Expanded(child: _recipeGrid()),
      if (_shopping)
        SafeArea(
          top: false,
          minimum: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: Text('已选 ${_selectedRecipes.length} 道菜谱')),
                  TextButton(
                    onPressed: _toggleShopping,
                    child: const Text('取消'),
                  ),
                ],
              ),
              FilledButton(
                onPressed: _selectedRecipes.isEmpty
                    ? null
                    : () => _open(
                        ShoppingListPage(
                          repository: widget.repository,
                          recipeIds: {..._selectedRecipes},
                        ),
                      ),
                child: const Text('生成购物清单'),
              ),
            ],
          ),
        ),
    ],
  );

  Widget _recipeGrid() {
    final recipes = _visibleRecipes;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  decoration: InputDecoration(
                    hintText: '搜索菜名、分类或食材',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            onPressed: _search.clear,
                            icon: const Icon(Icons.clear),
                            tooltip: '清空',
                          ),
                  ),
                ),
              ),
              IconButton(
                tooltip: '每周菜单',
                icon: const Icon(Icons.date_range_outlined),
                onPressed: () => _open(
                  MenuPage(repository: widget.repository, recipes: _recipes),
                ),
              ),
              IconButton.filled(
                onPressed: () =>
                    _open(RecipeFormPage(repository: widget.repository)),
                icon: const Icon(Icons.add),
                tooltip: '新建菜谱',
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _loadingSelection ? null : _toggleShopping,
                isSelected: _shopping,
                icon: const Text('购'),
                selectedIcon: Text(
                  '购',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onPrimary,
                  ),
                ),
                tooltip: _shopping ? '退出菜谱多选' : '多选菜谱购买',
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (recipes.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 64),
              child: Column(
                children: [
                  const Icon(Icons.search_off, size: 48),
                  const SizedBox(height: 12),
                  Text(_search.text.trim().isEmpty ? '暂无菜谱' : '没有找到相关菜谱'),
                ],
              ),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
                return GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: recipes.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    mainAxisExtent:
                        constraints.maxWidth / 3 +
                        (recipes.any((r) => r.sourceType == 'public')
                                ? 104
                                : 78) *
                            scale,
                  ),
                  itemBuilder: (_, index) {
                    final recipe = recipes[index];
                    return Card(
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: ValueKey('recipe-card-${recipe.id}'),
                        onTap: _shopping
                            ? () => _selectRecipe(recipe)
                            : () => _open(
                                RecipeDetailPage(
                                  recipe: recipe,
                                  repository: widget.repository,
                                ),
                              ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Stack(
                              children: [
                                KitchenImage(
                                  recipe.image,
                                  height: constraints.maxWidth / 3 - 16,
                                ),
                                if (_shopping)
                                  Positioned(
                                    top: 4,
                                    right: 4,
                                    child: Material(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.surface,
                                      shape: const CircleBorder(),
                                      child: SizedBox.square(
                                        dimension: 24,
                                        child: Checkbox(
                                          materialTapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                          visualDensity: VisualDensity.compact,
                                          value: _selectedRecipes.contains(
                                            recipe.id,
                                          ),
                                          semanticLabel: '选择${recipe.name}',
                                          onChanged: (_) =>
                                              _selectRecipe(recipe),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            Padding(
                              padding: const EdgeInsets.all(6),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (recipe.sourceType == 'public')
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 4),
                                      child: Container(
                                        key: ValueKey(
                                          'recipe-public-${recipe.id}',
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.secondaryContainer,
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                        child: Text(
                                          '公共库',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 10,
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.onSecondaryContainer,
                                          ),
                                        ),
                                      ),
                                    ),
                                  Text(
                                    recipe.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    recipe.categories.take(2).join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.bodySmall,
                                  ),
                                  Text(
                                    '${recipe.totalDuration}分钟',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.bodySmall,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
        ],
      ),
    );
  }

  Future<void> _useUp(InventoryItem item) async {
    try {
      final stamp = await widget.repository.useUp(item);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${item.name}已用完'),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () async {
              try {
                await widget.repository.undoUseUp(item, stamp);
                if (mounted) await _load();
              } catch (e) {
                if (mounted) kitchenError(context, e);
              }
            },
          ),
        ),
      );
    } catch (e) {
      if (mounted) kitchenError(context, e);
    }
  }

  Widget _inventoryView() => RefreshIndicator(
    onRefresh: _load,
    child: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: _editInventory,
              icon: const Icon(Icons.add),
              label: const Text('新增库存'),
            ),
            OutlinedButton.icon(
              onPressed: () => _open(
                KitchenRecommendationPage(
                  repository: widget.repository,
                  service: widget.aiService,
                ),
              ),
              icon: const Icon(Icons.auto_awesome),
              label: const Text('AI推荐菜谱'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Text('全部库存', style: Theme.of(context).textTheme.titleLarge),
        if (!_inventory.any((i) => i.amount > 0))
          const Padding(
            padding: EdgeInsets.all(24),
            child: Text('暂无库存，添加家中已有的食材和调料'),
          ),
        if (_inventory.any((i) => i.amount == 0))
          ExpansionTile(
            title: const Text('已用完'),
            children: [
              for (final i in _inventory.where((i) => i.amount == 0))
                ListTile(
                  title: Text(i.name),
                  onTap: () => _editInventory(i),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      if (!await confirmKitchenDelete(context, i.name)) return;
                      await widget.repository.deleteInventory(i.id!);
                      if (mounted) await _load();
                    },
                  ),
                ),
            ],
          ),
        for (final item in _inventory.where((i) => i.amount > 0))
          Card(
            child: ListTile(
              title: Text(
                '${item.name}  ${item.amount == item.amount.roundToDouble() ? item.amount.toInt() : item.amount}${item.unit}',
              ),
              subtitle: Text(
                item.expireDate == null
                    ? '${kitchenDate(item.updatedAt)}更新'
                    : '预计过期：${kitchenDate(item.expireDate!)} · ${_remainingText(item)}',
              ),
              onTap: () => _editInventory(item),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: () => _useUp(item),
                    child: const Text('用完'),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: '删除库存',
                    onPressed: () async {
                      if (!await confirmKitchenDelete(context, item.name)) {
                        return;
                      }
                      await widget.repository.deleteInventory(item.id!);
                      await _load();
                    },
                  ),
                ],
              ),
            ),
          ),
      ],
    ),
  );

  String _remainingText(InventoryItem item) {
    final days = item.remainingDays();
    if (days == null) return '未设置';
    if (days < 0) return '已过期${-days}天';
    if (days == 0) return '今天到期';
    return '剩余$days天';
  }
}
