import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:lifeatlas/features/skincare/application/skincare_reminders.dart';
import 'package:lifeatlas/features/skincare/data/skincare_ai_service.dart';
import 'package:lifeatlas/features/skincare/data/skincare_repository.dart';
import 'package:lifeatlas/features/skincare/domain/skincare_models.dart';
import 'package:lifeatlas/features/skincare/presentation/skincare_page.dart';
import 'package:lifeatlas/features/skincare/presentation/skin_product_page.dart';

import 'package:lifeatlas/features/skincare/domain/skincare_rules.dart';

class NoNotifications extends SkincareReminders {
  NoNotifications(super.repository);
  @override
  bool get supported => false;
}

class LabelReader extends SkincareAiService {
  @override
  Future<SkinPackagingRead> identify(XFile file, {required bool label}) async {
    if (!label) throw StateError('应识别背标');
    return (
      product: SkinProduct(
        id: 'observation',
        name: '',
        category: '面霜',
        ingredients: ['甘油'],
        instructions: '涂于面部',
      ),
      text: '成分：甘油',
      fullIngredients: true,
    );
  }
}

class DisconnectedPlanClient implements HttpClient {
  int attempts = 0;

  @override
  Future<HttpClientRequest> postUrl(Uri url) async {
    attempts++;
    throw HttpException(
      'Connection closed before full header was received',
      uri: url,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'plan failures distinguish gateway and validation without showing upstream data',
    () {
      String message(String raw) =>
          SkincareAiService.planFailureMessage(utf8.encode(raw));
      expect(message('{"code":"ARK_GATEWAY"}'), contains('上游'));
      expect(message('{"code":"PLAN_INVALID"}'), contains('校验'));
      for (final body in [
        '<html>private</html>',
        '{"message":"private"}',
        '[]',
        '',
      ]) {
        expect(message(body), '护肤计划服务响应异常（502）');
      }
    },
  );
  testWidgets('disconnected AI plan can retry or preview basic rules', (
    tester,
  ) async {
    final repo = MemorySkinRepository();
    await repo.saveSetting('profile', SkinProfile(goals: ['保湿补水']).toJson());
    await repo.saveProduct(
      SkinProduct(
        id: 'cream',
        name: '测试面霜',
        category: '面霜',
        evidence: 'verified',
        versionConfirmed: true,
        instructions: '按需保湿',
      ),
    );
    final client = DisconnectedPlanClient();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SkincarePage(
            repository: repo,
            ai: SkincareAiService(
              tokenProvider: () async => 'test',
              client: client,
            ),
            reminders: NoNotifications(repo),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final generate = find.text('AI 生成计划');
    await tester.scrollUntilVisible(
      generate,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(generate);
    await tester.pumpAndSettle();
    final retry = find.text('重试 AI 生成');
    await tester.scrollUntilVisible(
      retry,
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(client.attempts, 1);
    expect(find.text('与护肤 AI 的连接中断，请重试或切换网络'), findsOneWidget);
    expect(find.textContaining('workers.dev'), findsNothing);

    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(client.attempts, 2);

    final basic = find.text('使用基础规则');
    await tester.ensureVisible(basic);
    await tester.tap(basic);
    await tester.pumpAndSettle();
    expect(find.text('计划预览'), findsOneWidget);
    expect(await repo.activePlan(), isNull);
  });

  testWidgets(
    'product search confirms source without ingredient entry fields',
    (tester) async {
      final repo = MemorySkinRepository();
      await repo.importCatalog();
      await tester.pumpWidget(
        MaterialApp(
          home: SkinProductPage(repository: repo, ai: SkincareAiService()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'C霜');
      await tester.pumpAndSettle();
      await tester.tap(find.text('适乐肤保湿面霜 Moisturizing Cream'));
      await tester.pumpAndSettle();
      expect(find.textContaining('美国官网'), findsWidgets);
      expect(find.byType(TextField), findsNWidgets(2)); // search and name only
      await tester.scrollUntilVisible(
        find.text('已核对手中包装与产品库的地区、版本和说明一致'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('已核对手中包装与产品库的地区、版本和说明一致'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('a product can be saved using only its name', (tester) async {
    final repo = MemorySkinRepository();
    await tester.pumpWidget(
      MaterialApp(
        home: SkinProductPage(repository: repo, ai: SkincareAiService()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('手动填写产品名称'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, ' 未收录产品 ');
    final save = find.text('确认并保存到护肤柜');
    await tester.scrollUntilVisible(
      save,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    final product = (await repo.products()).single;
    expect(product.name, '未收录产品');
    expect(SkincareRules.canPlan(product), isFalse);
  });

  testWidgets('back label without a name supplements an existing item', (
    tester,
  ) async {
    final repo = MemorySkinRepository();
    await tester.pumpWidget(
      MaterialApp(
        home: SkinProductPage(
          repository: repo,
          ai: LabelReader(),
          product: SkinProduct(
            id: 'mine',
            name: '我的面霜',
            labelImage: '/test-label.png',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新识别'));
    await tester.pumpAndSettle();
    final confirmation = find.text('已核对名称、完整成分和用法与手中包装一致');
    await tester.scrollUntilVisible(
      confirmation,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(confirmation);
    await tester.pumpAndSettle();
    final save = find.text('确认并保存到护肤柜');
    await tester.scrollUntilVisible(
      save,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    final product = (await repo.products()).single;
    expect(product.id, 'mine');
    expect(product.name, '我的面霜');
    expect(product.ingredients, ['甘油']);
    expect(product.labelText, '成分：甘油');
    expect(SkincareRules.canPlan(product), isTrue);
  });

  testWidgets(
    'read steps freely, opt in to a single period and log a change independently',
    (tester) async {
      final repo = MemorySkinRepository();
      final profile = SkinProfile(goals: ['保湿补水']);
      await repo.saveSetting('profile', profile.toJson());
      await repo.saveProduct(
        SkinProduct(
          id: 'cream',
          name: '测试面霜',
          category: '面霜',
          evidence: 'verified',
          versionConfirmed: true,
          instructions: '按需保湿',
        ),
      );
      await repo.activate(SkincareRules.basic(await repo.products(), profile));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SkincarePage(
              repository: repo,
              ai: SkincareAiService(),
              reminders: NoNotifications(repo),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('按包装说明'), findsWidgets);
      expect(await repo.history(), isEmpty);
      final quick = find.byKey(const ValueKey('complete-pm'));
      await tester.ensureVisible(quick);
      await tester.pumpAndSettle();
      await tester.tap(quick);
      await tester.pumpAndSettle();
      expect((await repo.history()).single.period, 'pm');
      expect((await repo.history()).single.status, '已完成');
      await tester.ensureVisible(find.text('记录肤况变化'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('记录肤况变化'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('干燥'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(await repo.setting('change/${skinDate(DateTime.now())}'), ['干燥']);
      expect(await repo.history(), hasLength(1));
    },
  );
  testWidgets(
    'rule plan preview activates then execution persists a completed session',
    (tester) async {
      final repo = MemorySkinRepository();
      await repo.saveSetting('profile', SkinProfile(goals: ['保湿补水']).toJson());
      await repo.saveProduct(
        SkinProduct(
          id: 'cream',
          name: '测试面霜',
          category: '面霜',
          evidence: 'verified',
          versionConfirmed: true,
          instructions: '按需保湿',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SkincarePage(
              repository: repo,
              ai: SkincareAiService(),
              reminders: NoNotifications(repo),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('使用基础规则生成'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('使用基础规则生成'));
      await tester.pumpAndSettle();
      expect(find.text('计划预览'), findsOneWidget);
      expect(await repo.activePlan(), isNull);
      await tester.scrollUntilVisible(
        find.text('确认并启用此版本'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('确认并启用此版本'));
      await tester.pumpAndSettle();
      expect(await repo.activePlan(), isNotNull);
      await tester.scrollUntilVisible(
        find.text('开始护理').first,
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('开始护理').first);
      await tester.pumpAndSettle();
      expect(find.text('完成这一步'), findsOneWidget);
      await tester.tap(find.text('完成这一步'));
      await tester.pumpAndSettle();
      expect((await repo.history()).single.status, '已完成');
      expect(
        (await repo.history()).single.steps.single.productSnapshot['name'],
        '测试面霜',
      );
      expect(tester.takeException(), isNull);
    },
  );
}

// Widget tests exercise the UI contract without real SQLite isolate work inside
// Flutter's fake clock. Real persistence and migrations are in skincare_test.
class MemorySkinRepository extends SkincareRepository {
  final _settings = <String, Object>{};
  final _products = <String, SkinProduct>{};
  final _entries = <String, SkinExecution>{};
  SkinPlan? _plan;
  @override
  Future<void> importCatalog({String? json}) async {}
  @override
  Future<List<SkinProduct>> search(
    String query, {
    bool barcode = false,
  }) async => [
    SkinProduct(
      id: 'catalog',
      name: '适乐肤保湿面霜 Moisturizing Cream',
      category: '面霜',
      brand: 'CeraVe',
      region: '美国官网',
      source: 'https://www.cerave.com',
      verifiedAt: '2026-10-29',
      evidence: 'verified',
      instructions: '按需保湿',
    ),
  ];
  @override
  Future<Object?> setting(String key) async => _settings[key];
  @override
  Future<void> saveSetting(String key, Object value) async {
    _settings[key] = value;
  }

  @override
  Future<SkinProfile?> profile() async => _settings['profile'] == null
      ? null
      : SkinProfile.fromJson(
          Map<String, dynamic>.from(_settings['profile'] as Map),
        );
  @override
  Future<List<SkinProduct>> products() async => _products.values.toList();
  @override
  Future<void> saveProduct(SkinProduct product) async {
    _products[product.id] = product;
  }

  @override
  Future<SkinPlan?> activePlan() async => _plan;
  @override
  Future<void> activate(SkinPlan plan) async {
    final errors = SkincareRules.validate(
      plan,
      await products(),
      (await profile())!,
    );
    if (errors.isNotEmpty) throw StateError(errors.join('\n'));
    SkinStep snapshot(SkinStep s) => SkinStep(
      productId: s.productId,
      name: s.name,
      amount: s.amount,
      area: s.area,
      note: s.note,
      days: s.days,
      productSnapshot: _products[s.productId]!.toJson(),
    );
    _plan = SkinPlan(
      id: plan.id,
      name: plan.name,
      strategy: plan.strategy,
      start: plan.start,
      source: plan.source,
      morning: plan.morning.map(snapshot).toList(),
      evening: plan.evening.map(snapshot).toList(),
    );
  }

  @override
  Future<SkinExecution> start(DateTime date, String period) async {
    final steps = _plan!.steps(date, period);
    return _entries.putIfAbsent(
      '${skinDate(date)}-$period',
      () => SkinExecution(
        date: skinDate(date),
        period: period,
        planId: _plan!.id,
        steps: steps,
        states: List.filled(steps.length, 'pending'),
      ),
    );
  }

  @override
  Future<void> progress(SkinExecution entry) async {
    _entries['${entry.date}-${entry.period}'] = entry;
  }

  @override
  Future<List<SkinExecution>> history({int? limit = 200}) async =>
      _entries.values.toList();
}
