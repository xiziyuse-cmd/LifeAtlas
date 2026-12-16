import 'package:flutter/material.dart';
import '../domain/kitchen_models.dart';
import '../domain/meal.dart';

Future<List<RecipeMaterial>?> editUsage(
  BuildContext context,
  MealReceipt receipt,
) => showDialog<List<RecipeMaterial>>(
  context: context,
  builder: (_) => _UsageDialog(receipt: receipt),
);

class _UsageDialog extends StatefulWidget {
  const _UsageDialog({required this.receipt});
  final MealReceipt receipt;
  @override
  State<_UsageDialog> createState() => _UsageDialogState();
}

class _UsageDialogState extends State<_UsageDialog> {
  late final fields = [
    for (final m in widget.receipt.ingredients)
      TextEditingController(text: m.amount?.toString() ?? ''),
  ];
  String? error;
  @override
  void dispose() {
    for (final c in fields) {
      c.dispose();
    }
    super.dispose();
  }

  void save() {
    final result = <RecipeMaterial>[];
    for (var i = 0; i < fields.length; i++) {
      final m = widget.receipt.ingredients[i];
      final amount = double.tryParse(fields[i].text.trim());
      if (m.unit.isEmpty) {
        result.add(m);
        continue;
      }
      if (amount == null && fields[i].text.trim().isEmpty && m.amount == null) {
        result.add(m);
        continue;
      }
      if (amount == null || !amount.isFinite || amount < 0) {
        setState(() => error = '请填写非负用量');
        return;
      }
      result.add(RecipeMaterial(name: m.name, amount: amount, unit: m.unit));
    }
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('实际用量'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, m) in widget.receipt.ingredients.indexed)
          if (m.unit.isEmpty)
            Text('${m.name} · 缺少单位，未扣减')
          else
            TextField(
              controller: fields[i],
              decoration: InputDecoration(
                labelText: m.name,
                suffixText: m.unit,
              ),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
            ),
        if (error != null) Text(error!),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: save, child: const Text('更新库存')),
    ],
  );
}
