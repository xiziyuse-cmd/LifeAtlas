import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:image_picker/image_picker.dart';

import '../domain/skincare_models.dart';
import '../domain/skincare_rules.dart';

typedef SkinPackagingRead = ({
  SkinProduct product,
  String text,
  bool fullIngredients,
});

class SkincareAiService {
  SkincareAiService({this.tokenProvider, HttpClient? client})
    : _client = client ?? HttpClient();
  final Future<String> Function()? tokenProvider;
  final HttpClient _client;
  static const base = String.fromEnvironment(
    'LIFEATLAS_SKINCARE_PROXY_URL',
    defaultValue: 'https://lifeatlas-ai-proxy.xiziyuse.workers.dev/v1/skincare',
  );
  Future<Map<String, dynamic>> _post(
    String action,
    Map<String, dynamic> body,
  ) async {
    if (tokenProvider == null) throw StateError('请先在“我的－AI 服务账号”中登录');
    final uri = Uri.parse('$base/$action');
    if (uri.scheme != 'https' || uri.host.isEmpty) {
      throw StateError('护肤 AI 服务尚未配置');
    }
    try {
      return await (() async {
        final token = await tokenProvider!();
        final req = await _client.postUrl(uri);
        req.followRedirects = false;
        req.headers.contentType = ContentType.json;
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        req.write(jsonEncode(body));
        final response = await req.close();
        final bytes = <int>[];
        await for (final chunk in response) {
          bytes.addAll(chunk);
          if (bytes.length > 1024 * 1024) throw const FormatException('返回内容过大');
        }
        if (response.statusCode == 404) {
          throw StateError('护肤 AI 接口尚未部署，可使用基础规则方案');
        }
        if (response.statusCode == 401 || response.statusCode == 403) {
          throw StateError('AI 登录已失效，请重新登录');
        }
        if (response.statusCode == 429) {
          throw StateError('AI 服务请求过多或额度不足，请稍后重试');
        }
        if (response.statusCode == 503) {
          throw StateError('护肤 AI 服务暂不可用，请检查管理页的功能配置');
        }
        if (action == 'plan' && response.statusCode == 502) {
          throw StateError(planFailureMessage(bytes));
        }
        if (response.statusCode == 504) {
          throw StateError('护肤 AI 响应超时');
        }
        if (response.statusCode != 200) {
          throw StateError('护肤 AI 请求失败（${response.statusCode}）');
        }
        return object(jsonDecode(utf8.decode(bytes)));
      })().timeout(const Duration(seconds: 100));
    } on TimeoutException {
      throw StateError('识别或生成超时，请重试');
    } on SocketException {
      throw StateError('无法连接护肤 AI，请检查网络');
    } on HttpException {
      throw StateError('与护肤 AI 的连接中断，请重试或切换网络');
    } on HandshakeException {
      throw StateError('无法建立护肤 AI 的安全连接，请检查网络后重试');
    } on FormatException {
      throw StateError('AI 返回格式不完整，请重试');
    }
  }

  // Only display known messages. Gateway bodies may contain HTML or identifiers.
  static String planFailureMessage(List<int> bytes) {
    const generic = '护肤计划服务响应异常（502）';
    try {
      final payload = jsonDecode(utf8.decode(bytes));
      if (payload is! Map) return generic;
      return switch (payload['code']) {
        'ARK_GATEWAY' => 'AI 上游服务响应异常，未能生成护肤计划',
        'PLAN_INVALID' => 'AI 返回的计划未通过完整性或产品校验，未保存',
        _ => generic,
      };
    } on FormatException {
      return generic;
    }
  }

  Future<SkinPackagingRead> identify(XFile file, {required bool label}) async {
    if (await file.length() > 8 * 1024 * 1024) {
      throw StateError('图片请小于 8MB');
    }
    final bytes = await file.readAsBytes();
    final String mime;
    if (bytes.length >= 3 &&
        bytes[0] == 0xff &&
        bytes[1] == 0xd8 &&
        bytes[2] == 0xff) {
      mime = 'image/jpeg';
    } else if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4e &&
        bytes[3] == 0x47) {
      mime = 'image/png';
    } else if (bytes.length >= 12 &&
        ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
        ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP') {
      mime = 'image/webp';
    } else {
      throw StateError('图片格式无法识别，请拍照或选择 JPG、PNG、WebP 图片');
    }
    final data = await _post('identify', {
      'image': 'data:$mime;base64,${base64Encode(bytes)}',
      'side': label ? 'label' : 'front',
    });
    final raw = object(data['product']);
    String read(String key) => (raw[key] as String?)?.trim() ?? '';
    final product = SkinProduct(
      id: skinId(),
      name: read('name'),
      brand: read('brand'),
      category: skinCategories.contains(raw['category'])
          ? read('category')
          : '其他',
      region: read('region'),
      formula: read('formula'),
      size: read('size'),
      barcode: read('barcode'),
      evidence: 'ai',
      source: '包装照片 · AI 提取',
      ingredients: strings(raw['ingredients']),
      instructions: read('instructions'),
      cautions: read('cautions'),
    );
    return (
      product: product,
      text: read('visibleText'),
      fullIngredients: label && raw['ingredientsComplete'] == true,
    );
  }

  Future<SkinPlan> generate(
    SkinProfile profile,
    List<SkinProduct> products,
  ) async {
    final eligible = products
        .where((p) => p.usable && SkincareRules.canPlan(p))
        .toList();
    if (eligible.isEmpty) {
      throw StateError('请先在护肤柜核对至少一款产品的包装或资料版本');
    }
    final data = await _post('plan', {
      'profile': profile.toJson(),
      'products': eligible
          .map(
            (p) => p.toJson()
              ..remove('image')
              ..remove('labelImage')
              ..remove('labelText')
              ..remove('frontText'),
          )
          .toList(),
    });
    final plan = SkinPlan.fromJson({
      ...object(data['plan']),
      'id': skinId(),
      'source': 'ai',
      'start': skinDate(DateTime.now()),
    });
    final errors = SkincareRules.validate(plan, products, profile);
    if (errors.isNotEmpty) throw StateError('生成结果需要调整：\n${errors.join('\n')}');
    // Display names always come from the user's cabinet.
    for (final list in [plan.morning, plan.evening]) {
      for (var i = 0; i < list.length; i++) {
        final s = list[i];
        list[i] = SkinStep(
          productId: s.productId,
          name: products.firstWhere((p) => p.id == s.productId).name,
          amount: s.amount,
          area: s.area,
          note: s.note,
          days: s.days,
        );
      }
    }
    return plan;
  }
}
