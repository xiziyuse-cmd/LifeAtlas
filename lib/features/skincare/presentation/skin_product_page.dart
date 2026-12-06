import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../data/skincare_repository.dart';
import '../data/beauty_barcode_service.dart';
import '../data/skincare_ai_service.dart';
import '../domain/skincare_models.dart';
import '../domain/skincare_rules.dart';

class SkinProductPage extends StatefulWidget {
  const SkinProductPage({
    super.key,
    required this.repository,
    required this.ai,
    this.product,
  });
  final SkincareRepository repository;
  final SkincareAiService ai;
  final SkinProduct? product;
  @override
  State<SkinProductPage> createState() => _SkinProductPageState();
}

class _SkinProductPageState extends State<SkinProductPage> {
  final query = TextEditingController();
  late final name = TextEditingController(text: widget.product?.name ?? '');
  late SkinProduct? selected = widget.product;
  List<SkinProduct> results = [];
  String? error;
  String? recognitionHint;
  bool busy = false;
  int searchRevision = 0;
  @override
  void initState() {
    super.initState();
    if (selected == null) search('');
  }

  @override
  void dispose() {
    query.dispose();
    name.dispose();
    super.dispose();
  }

  static final _barcode = RegExp(r'^\d{8,14}$');

  Future<void> search(String q) async {
    final revision = ++searchRevision;
    try {
      final barcode = _barcode.hasMatch(q.trim());
      final values = await widget.repository.search(q, barcode: barcode);
      if (mounted && revision == searchRevision) {
        setState(() {
          results = values;
          error = barcode && values.isEmpty ? '本地产品库未收录该条码，可查询公开库或拍摄包装' : null;
        });
      }
    } catch (_) {
      if (mounted && revision == searchRevision) {
        setState(() => error = '产品库读取失败，请返回重试');
      }
    }
  }

  void choose(SkinProduct candidate) {
    final current = selected;
    final usePackaging =
        current != null &&
        current.evidence == 'packaging' &&
        candidate.evidence == 'community' &&
        current.barcode.isNotEmpty &&
        current.barcode == candidate.barcode;
    final details = usePackaging ? current : candidate;
    final keepPhotos =
        current != null &&
        (current.catalogId.isEmpty || current.catalogId == candidate.catalogId);
    ++searchRevision;
    setState(() {
      selected = details.copy({
        'name': candidate.name,
        'brand': details.brand.isEmpty ? candidate.brand : details.brand,
        'id': current?.id ?? skinId(),
        'versionConfirmed': false,
        'status': current?.status ?? candidate.status,
        'opened': current?.opened ?? '',
        'expires': current?.expires ?? '',
        if (keepPhotos) ...{
          'image': current.image,
          'labelImage': current.labelImage,
          'labelText': current.labelText,
          'frontText': current.frontText,
        },
      });
      name.text = candidate.name;
      query.clear();
      error = null;
      recognitionHint = null;
    });
  }

  Future<void> photo(ImageSource source, {required bool label}) async {
    final consent = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(label ? '识别成分及用法背标' : '识别产品正面'),
        content: Text(
          '图片会发送至已配置的 AI 服务。'
          '${label ? '请拍全成分表和使用说明，文字对焦清晰。' : '请对准品牌、完整品名和规格，避开反光。'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('继续'),
          ),
        ],
      ),
    );
    if (consent != true || !mounted) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final picked = await ImagePicker().pickImage(
        source: source,
        maxWidth: 2200,
        imageQuality: 92,
      );
      if (!mounted || picked == null) return;
      final current = selected ?? SkinProduct(id: skinId(), name: '');
      setState(() {
        selected = current.copy({
          (label ? 'labelImage' : 'image'): picked.path,
          'versionConfirmed': false,
          (label ? 'labelText' : 'frontText'): '',
          if (label && current.evidence != 'verified') ...{
            'evidence': 'ai',
            'source': '包装照片 · AI 提取',
            'ingredients': <String>[],
            'instructions': '',
            'cautions': '',
          },
        });
      });
      await _readPhoto(picked.path, label: label, previous: current);
    } catch (_) {
      if (mounted) setState(() => error = '无法打开照片，请检查权限或重新选择');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _readPhoto(
    String path, {
    required bool label,
    SkinProduct? previous,
  }) async {
    setState(() {
      busy = true;
      error = null;
      recognitionHint = null;
    });
    try {
      final read = await widget.ai.identify(XFile(path), label: label);
      if (!mounted) return;
      final current = selected!;
      final observed = read.product;
      if (current.barcode.isNotEmpty &&
          observed.barcode.isNotEmpty &&
          current.barcode.padLeft(14, '0') !=
              observed.barcode.padLeft(14, '0')) {
        setState(() {
          selected = (previous ?? current).copy({'versionConfirmed': false});
          error = '照片条码与当前产品不一致，请核对后重拍';
        });
        return;
      }
      final hasLabel =
          read.fullIngredients &&
          observed.ingredients.isNotEmpty &&
          observed.instructions.isNotEmpty;
      final isCatalog = current.evidence == 'verified';
      final isCommunity = current.evidence == 'community';
      String prefer(String existing, String value) =>
          existing.isEmpty ? value : existing;
      setState(() {
        selected = current.copy({
          'name': prefer(current.name, observed.name),
          'brand': prefer(current.brand, observed.brand),
          if (!isCatalog) 'barcode': prefer(current.barcode, observed.barcode),
          (label ? 'labelText' : 'frontText'): read.text,
          if (label) 'versionConfirmed': false,
          if (!isCatalog) ...{
            'region': prefer(
              isCommunity ? '' : current.region,
              observed.region,
            ),
            'formula': prefer(current.formula, observed.formula),
            'size': prefer(isCommunity ? '' : current.size, observed.size),
            'category': current.category == '其他'
                ? observed.category
                : current.category,
            if (label || current.labelImage.isEmpty) ...{
              'ingredients': observed.ingredients,
              'instructions': observed.instructions,
              'cautions': observed.cautions,
            },
            'evidence': hasLabel || (!label && current.evidence == 'packaging')
                ? 'packaging'
                : 'ai',
            'source': '包装照片 · AI 提取',
          },
        });
        if (name.text.isEmpty) name.text = selected!.name;
        recognitionHint = observed.name.isEmpty
            ? label && (read.text.isNotEmpty || observed.ingredients.isNotEmpty)
                  ? '已保留背标资料，可补拍正面或输入产品名称'
                  : observed.brand.isNotEmpty ||
                        observed.barcode.isNotEmpty ||
                        read.text.isNotEmpty
                  ? '已读到部分包装文字，可从候选中选择或输入名称'
                  : '未读到清晰文字，可重试、搜索或输入名称后保存'
            : '请核对读到的资料和包装是否一致';
      });
      await _findPhotoCandidates(observed, read.text);
    } on StateError catch (e) {
      if (mounted) setState(() => error = '${e.message}。可重试或输入产品名称。');
    } catch (_) {
      if (mounted) setState(() => error = '照片识别失败，可重试或输入产品名称');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _findPhotoCandidates(SkinProduct observed, String text) async {
    final revision = ++searchRevision;
    final keywords = [
      observed.barcode,
      observed.name,
      selected!.name.trim(),
      observed.brand,
      if (observed.name.isEmpty && observed.brand.isEmpty)
        text.split('\n').first.trim(),
    ].where((value) => value.isNotEmpty).toSet();
    final candidates = <String, SkinProduct>{};
    try {
      for (final term in keywords) {
        final matches = await widget.repository.search(
          term,
          barcode: _barcode.hasMatch(term),
        );
        if (!mounted || revision != searchRevision) return;
        for (final match in matches) {
          candidates.putIfAbsent(match.id, () => match);
        }
      }
      if (!mounted || revision != searchRevision) return;
      setState(() {
        results = candidates.values.take(40).toList();
        query.text = keywords.isEmpty ? '' : keywords.first;
      });
    } catch (_) {
      if (mounted && revision == searchRevision) {
        setState(() => error = '产品库读取失败，已识别的资料仍可保存');
      }
    }
  }

  void editName(String value) {
    final current = selected!;
    final changed = current.name.trim() != value.trim();
    setState(() {
      selected =
          changed &&
              (current.catalogId.isNotEmpty ||
                  current.evidence == 'verified' ||
                  current.evidence == 'community')
          ? SkinProduct(
              id: current.id,
              name: value,
              category: current.category,
              image: current.image,
              labelImage: current.labelImage,
              labelText: current.labelText,
              frontText: current.frontText,
              status: current.status,
              opened: current.opened,
              expires: current.expires,
            )
          : current.copy({
              'name': value,
              if (changed) 'versionConfirmed': false,
            });
    });
  }

  Future<void> save() async {
    final current = selected!;
    if (current.name.trim().isEmpty) {
      setState(() => error = '请填写产品名称');
      return;
    }
    if (current.opened.isNotEmpty &&
        current.expires.isNotEmpty &&
        current.opened.compareTo(current.expires) > 0) {
      setState(() => error = '到期日期应晚于开封日期');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final created = <File>[];
    Future<String> persist(String path, String? original) async {
      if (path.isEmpty || path == original) return path;
      final directory = await getApplicationDocumentsDirectory();
      final target = await Directory('${directory.path}/lifeatlas/skincare')
          .create(recursive: true);
      final file = File('${target.path}/${skinId()}.img');
      created.add(file);
      await XFile(path).saveTo(file.path);
      return file.path;
    }

    try {
      await widget.repository.saveProduct(
        current.copy({
          'name': current.name.trim(),
          'image': await persist(current.image, widget.product?.image),
          'labelImage': await persist(
            current.labelImage,
            widget.product?.labelImage,
          ),
        }),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      for (final file in created) {
        try {
          await file.delete();
        } on FileSystemException {
          // A failed copy may not have created the file.
        }
      }
      if (mounted) {
        setState(() {
          busy = false;
          error = '保存失败，请重试';
        });
      }
    }
  }

  Future<void> lookupBarcode() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final product = await BeautyBarcodeService().lookup(query.text.trim());
      if (mounted) {
        if (product == null) {
          setState(() => error = '公开库也未收录，可拍摄包装或先记录名称');
        } else {
          choose(product);
          query.clear();
        }
      }
    } catch (e) {
      if (mounted) setState(() => error = '在线查询失败：$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> scan() async {
    final barcode = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const _BarcodePage()),
    );
    if (mounted && barcode != null) {
      query.text = barcode;
      await search(barcode);
    }
  }

  Future<void> date(String field) async {
    final picked = await showDatePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      initialDate: DateTime.now(),
    );
    if (mounted && picked != null) {
      setState(() => selected = selected!.copy({field: skinDate(picked)}));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = selected;
    return Scaffold(
      appBar: AppBar(title: Text(widget.product == null ? '添加护肤品' : '产品资料')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          TextField(
            controller: query,
            enabled: !busy,
            onChanged: (q) => search(q),
            decoration: const InputDecoration(
              labelText: '搜索品牌、品名、别名或条码',
              prefixIcon: Icon(Icons.search),
            ),
          ),
          const SizedBox(height: 12),
          _photoActions('产品正面', p?.image ?? '', label: false),
          _photoActions('成分及用法背标', p?.labelImage ?? '', label: true),
          OutlinedButton.icon(
            onPressed: busy ? null : scan,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('扫条码'),
          ),
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (recognitionHint != null) Text(recognitionHint!),
          if (p == null || query.text.isNotEmpty) ...[
            const SizedBox(height: 12),
            if (p == null)
              TextButton(
                onPressed: busy
                    ? null
                    : () => choose(
                        SkinProduct(
                          id: skinId(),
                          name: _barcode.hasMatch(query.text.trim())
                              ? ''
                              : query.text,
                          barcode: _barcode.hasMatch(query.text.trim())
                              ? query.text.trim()
                              : '',
                        ),
                      ),
                child: const Text('手动填写产品名称'),
              ),
            if (results.isNotEmpty) const Text('产品库候选'),
            if (_barcode.hasMatch(query.text.trim()) &&
                !results.any((result) => result.barcode == query.text.trim()))
              OutlinedButton(
                onPressed: busy ? null : lookupBarcode,
                child: const Text('在 Open Beauty Facts 查询此条码'),
              ),
            for (final result in results)
              Card(
                child: ListTile(
                  title: Text(result.name),
                  subtitle: Text(
                    [
                      result.brand,
                      result.category,
                      result.region.isEmpty ? '地区待确认' : result.region,
                      if (result.size.isNotEmpty) result.size,
                      if (result.formula.isNotEmpty) result.formula,
                    ].where((text) => text.isNotEmpty).join(' · '),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: busy ? null : () => choose(result),
                ),
              ),
          ],
          if (p != null) ...[
            const SizedBox(height: 20),
            Text('确认产品信息', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            TextField(
              controller: name,
              enabled: !busy,
              decoration: const InputDecoration(labelText: '产品名称'),
              onChanged: editName,
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              key: ValueKey(p.category),
              initialValue: p.category,
              decoration: const InputDecoration(labelText: '分类'),
              items: skinCategories
                  .map((v) => DropdownMenuItem(value: v, child: Text(v)))
                  .toList(),
              onChanged: busy || p.evidence == 'verified'
                  ? null
                  : (v) => setState(
                      () => selected = p.copy({
                        'category': v,
                        'versionConfirmed': false,
                      }),
                    ),
            ),
            const SizedBox(height: 16),
            Text(
              '${p.brand.isEmpty ? '' : '${p.brand}\n'}地区：${p.region.isEmpty ? '待确认' : p.region}\n规格：${p.size.isEmpty ? '未知' : p.size}\n配方版本：${p.formula.isEmpty ? '待确认' : p.formula}'
              '${p.barcode.isEmpty ? '' : '\n条码：${p.barcode}'}',
            ),
            const Divider(height: 32),
            Text(
              p.trusted
                  ? '资料状态：已确认产品库版本'
                  : SkincareRules.canPlan(p)
                  ? '资料状态：已核对背标，可用于基础护理'
                  : p.evidence == 'verified'
                  ? '资料状态：待核对手中包装'
                  : '资料状态：待确认',
            ),
            SelectableText(
              '来源：${p.source.isEmpty ? '未提供' : p.source}'
              '${p.verifiedAt.isEmpty ? '' : '\n资料核对日期：${p.verifiedAt}'}',
            ),
            Text(
              '已知关键成分：${p.ingredients.isEmpty ? '待确认' : p.ingredients.join('、')}'
              '${p.concentration == null ? '' : '\n浓度：${p.concentration}'}'
              '${p.claims.isEmpty ? '' : '\n宣称功效：${p.claims.join('、')}'}'
              '\n使用说明：${p.instructions.isEmpty ? '待确认' : p.instructions}'
              '${p.cautions.isEmpty ? '' : '\n${p.cautions}'}',
            ),
            if (p.frontText.isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('正面识别文字'),
                children: [SelectableText(p.frontText)],
              ),
            if (p.labelText.isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('背标识别文字'),
                children: [SelectableText(p.labelText)],
              ),
            if (p.evidence == 'verified' || SkincareRules.canConfirmLabel(p))
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  p.evidence == 'verified'
                      ? '已核对手中包装与产品库的地区、版本和说明一致'
                      : '已核对名称、完整成分和用法与手中包装一致',
                ),
                value: p.versionConfirmed,
                onChanged: busy
                    ? null
                    : (v) => setState(
                        () =>
                            selected = p.copy({'versionConfirmed': v ?? false}),
                      ),
              )
            else
              const Text('可先保存，补齐资料后再用于护肤计划。'),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: p.status,
              decoration: const InputDecoration(labelText: '使用状态'),
              items: [
                '使用中',
                '暂停使用',
                '已用完',
              ].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
              onChanged: busy
                  ? null
                  : (v) => setState(() => selected = p.copy({'status': v})),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('开封日期'),
              subtitle: Text(p.opened.isEmpty ? '未设置' : p.opened),
              onTap: busy ? null : () => date('opened'),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('到期日期'),
              subtitle: Text(p.expires.isEmpty ? '未设置' : p.expires),
              onTap: busy ? null : () => date('expires'),
            ),
            const SizedBox(height: 16),
            if (error == '请填写产品名称' ||
                error == '到期日期应晚于开封日期' ||
                error == '保存失败，请重试')
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            FilledButton(
              onPressed: busy ? null : save,
              child: const Text('确认并保存到护肤柜'),
            ),
            if (widget.product != null)
              TextButton(
                onPressed: busy
                    ? null
                    : () async {
                        final yes = await showDialog<bool>(
                          context: context,
                          builder: (c) => AlertDialog(
                            title: const Text('删除此产品？'),
                            content: const Text('历史护理记录保留，后续计划需要重新确认。'),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(c),
                                child: const Text('取消'),
                              ),
                              TextButton(
                                onPressed: () => Navigator.pop(c, true),
                                child: const Text('删除'),
                              ),
                            ],
                          ),
                        );
                        if (yes == true) {
                          try {
                            await widget.repository.deleteProduct(p.id);
                            if (context.mounted) Navigator.pop(context, true);
                          } catch (_) {
                            if (mounted) setState(() => error = '删除失败，请重试');
                          }
                        }
                      },
                child: const Text('删除产品'),
              ),
          ],
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  Widget _photoActions(String title, String path, {required bool label}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        if (path.isNotEmpty)
          SizedBox(
            height: 88,
            child: Image.file(
              File(path),
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.image_not_supported_outlined),
            ),
          ),
        Wrap(
          spacing: 8,
          children: [
            TextButton.icon(
              onPressed: busy
                  ? null
                  : () => photo(ImageSource.camera, label: label),
              icon: const Icon(Icons.camera_alt_outlined),
              label: const Text('拍照'),
            ),
            TextButton.icon(
              onPressed: busy
                  ? null
                  : () => photo(ImageSource.gallery, label: label),
              icon: const Icon(Icons.photo_outlined),
              label: const Text('相册'),
            ),
            if (path.isNotEmpty)
              TextButton(
                onPressed: busy ? null : () => _readPhoto(path, label: label),
                child: const Text('重新识别'),
              ),
          ],
        ),
      ],
    );
  }
}

class _BarcodePage extends StatefulWidget {
  const _BarcodePage();
  @override
  State<_BarcodePage> createState() => _BarcodePageState();
}

class _BarcodePageState extends State<_BarcodePage> {
  final controller = MobileScannerController(
    formats: [
      BarcodeFormat.ean13,
      BarcodeFormat.ean8,
      BarcodeFormat.upcA,
      BarcodeFormat.upcE,
    ],
  );
  bool done = false;
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('扫描产品条码')),
    body: MobileScanner(
      controller: controller,
      onDetect: (capture) {
        final value = capture.barcodes.firstOrNull?.rawValue;
        if (!done && value != null) {
          done = true;
          Navigator.pop(context, value);
        }
      },
    ),
  );
}
