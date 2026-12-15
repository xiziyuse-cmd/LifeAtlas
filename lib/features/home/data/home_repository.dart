import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/date_key_codec.dart';
import '../domain/home_day_data.dart';

class HomeRepository {
  HomeRepository({AppDatabase? database})
    : _database = database ?? _sharedDatabase;

  static final AppDatabase _sharedDatabase = AppDatabase();

  final AppDatabase _database;

  /// Read-only search view of existing calendar and outfit dates. Settings and
  /// encrypted profile records are deliberately outside this query.
  Future<List<HomeDayData>> searchDays() async {
    final db = await _database.database;
    final rows = await db.rawQuery('''
      SELECT substr(record_date, 1, 7) AS month FROM calendar_records
      UNION SELECT substr(record_date, 1, 7) AS month FROM daily_outfit_records
      ORDER BY month DESC
    ''');
    final days = <HomeDayData>[];
    for (final row in rows) {
      final month = DateTime.tryParse('${row['month']}-01');
      if (month == null) continue;
      days.addAll(
        (await loadMonth(
          month,
        )).values.where((d) => d.textEntries.isNotEmpty || d.hasOutfitRecord),
      );
    }
    days.sort((a, b) => b.date.compareTo(a.date));
    return days;
  }

  Future<Map<DateTime, HomeDayData>> loadMonth(
    DateTime month, {
    bool kitchen = false,
    bool skincare = false,
    bool outfits = true,
  }) async {
    final database = await _database.database;
    final firstDay = DateKeyCodec.encode(DateTime(month.year, month.month));
    final nextMonth = DateKeyCodec.encode(
      DateTime(month.year, month.month + 1),
    );
    final rangeArguments = [firstDay, nextMonth];
    final days = <DateTime, HomeDayData>{};

    final weatherRows = await database.rawQuery('''
      SELECT * FROM weather_records
      WHERE substr(record_date, 1, 10) >= ?
        AND substr(record_date, 1, 10) < ?
      ORDER BY record_date ASC
      ''', rangeArguments);
    for (final row in weatherRows) {
      final date = DateKeyCodec.decode(row['record_date'] as String);
      final current = days[date] ?? HomeDayData.empty(date);
      days[date] = current.copyWith(
        hasWeatherRecord: true,
        weatherType: row['weather_type'] as String?,
        currentTemperature: (row['current_temperature'] as num?)?.toDouble(),
        minTemperature: (row['min_temperature'] as num?)?.toDouble(),
        maxTemperature: (row['max_temperature'] as num?)?.toDouble(),
      );
    }

    if (outfits) {
      final outfitRows = await database.rawQuery('''
      SELECT dor.record_date,
             ci.id AS clothing_item_id,
             ci.name AS clothing_name,
             ci.image_path AS clothing_image_path
      FROM daily_outfit_records dor
      LEFT JOIN daily_outfit_items doi ON doi.daily_outfit_id = dor.id
      LEFT JOIN clothing_items ci ON ci.id = doi.clothing_item_id
      WHERE substr(dor.record_date, 1, 10) >= ?
        AND substr(dor.record_date, 1, 10) < ?
      ORDER BY dor.record_date ASC, doi.clothing_item_id ASC
      ''', rangeArguments);
      for (final row in outfitRows) {
        final date = DateKeyCodec.decode(row['record_date'] as String);
        final current = days[date] ?? HomeDayData.empty(date);
        final clothingItemId = row['clothing_item_id'] as int?;
        final outfitItems = [...current.outfitItems];
        if (clothingItemId != null) {
          outfitItems.add(
            HomeOutfitItem(
              id: clothingItemId,
              name: row['clothing_name'] as String? ?? '已删除衣服',
              imagePath: row['clothing_image_path'] as String? ?? '',
            ),
          );
        }
        days[date] = current.copyWith(
          hasOutfitRecord: true,
          outfitItems: outfitItems,
        );
      }
    }
    final calendarRows = await database.rawQuery('''
      SELECT * FROM calendar_records
      WHERE substr(record_date, 1, 10) >= ?
        AND substr(record_date, 1, 10) < ?
      ORDER BY created_at ASC
      ''', rangeArguments);
    for (final row in calendarRows) {
      final date = DateKeyCodec.decode(row['record_date'] as String);
      final current = days[date] ?? HomeDayData.empty(date);
      final entryType = row['entry_type'] as String;

      switch (entryType) {
        case 'weather':
          days[date] = current.copyWith(hasWeatherRecord: true);
          break;
        case 'outfit':
          if (!outfits) break;
          days[date] = current.copyWith(hasOutfitRecord: true);
          break;
        case 'text':
          final content = (row['text_content'] as String?)?.trim();
          if (content != null && content.isNotEmpty) {
            days[date] = current.copyWith(
              textEntries: [...current.textEntries, content],
            );
          }
          break;
        case 'image':
          final paths = _decodeImagePaths(row['image_paths'] as String?);
          if (paths.isNotEmpty) {
            days[date] = current.copyWith(
              imagePaths: [...current.imagePaths, ...paths],
            );
          }
          break;
      }
    }

    if (kitchen) {
      final rows = await database.rawQuery(
        '''
        SELECT day,name FROM meal_log WHERE day>=? AND day<?
        UNION ALL SELECT substr(create_time,1,10),recipe_name FROM cooking_record WHERE create_time>=? AND create_time<?
      ''',
        [...rangeArguments, ...rangeArguments],
      );
      for (final row in rows) {
        final day = DateKeyCodec.decode(row['day'] as String);
        final current = days[day] ?? HomeDayData.empty(day);
        days[day] = current.copyWith(
          meals: [...current.meals, row['name'] as String],
        );
      }
      final planned = await database.rawQuery(
        '''
        SELECT p.day,r.name,p.portions FROM meal_plan p JOIN recipe r ON p.recipe_id=r.id
        LEFT JOIN meal_log l ON l.recipe_id=p.recipe_id AND l.day=p.day
        WHERE p.day>=? AND p.day<? AND p.day>=? AND l.entry_id IS NULL
        AND r.is_deleted=0 AND (r.source_type!='public' OR r.public_active=1)
        AND (r.source_type='public' OR r.owner_id='' OR r.owner_id=?)
      ''',
        [
          ...rangeArguments,
          DateKeyCodec.encode(DateTime.now()),
          await _owner(database),
        ],
      );
      for (final row in planned) {
        final day = DateKeyCodec.decode(row['day'] as String);
        final current = days[day] ?? HomeDayData.empty(day);
        days[day] = current.copyWith(
          plannedMeals: [
            ...current.plannedMeals,
            '${row['name']}${row['portions'] == 1 ? '' : ' × ${row['portions']}份'}',
          ],
        );
      }
    }
    if (skincare) {
      final rows = await database.rawQuery(
        '''
        SELECT date,period,data FROM skincare_executions WHERE date>=? AND date<?
        UNION ALL SELECT substr(key,8),'change',data FROM skincare_settings WHERE key>=? AND key<?
        ORDER BY 1,2
      ''',
        [...rangeArguments, 'change/$firstDay', 'change/$nextMonth'],
      );
      for (final row in rows) {
        try {
          final day = DateKeyCodec.decode(row['date'] as String);
          final current = days[day] ?? HomeDayData.empty(day);
          final entry = jsonDecode(row['data'] as String);
          final period = row['period'];
          final names = <String>[];
          if (period == 'change' && entry is List) {
            names.addAll(entry.whereType<String>());
          } else if (entry is Map &&
              entry['states'] is List &&
              entry['steps'] is List) {
            final states = entry['states'] as List,
                steps = entry['steps'] as List;
            for (var i = 0; i < states.length && i < steps.length; i++) {
              final step = steps[i];
              if (states[i] == 'done' &&
                  step is Map &&
                  step['name'] is String) {
                names.add(step['name'] as String);
              }
            }
          }
          if (names.isEmpty) continue;
          final label = period == 'am'
              ? '早间已用'
              : period == 'pm'
              ? '晚间已用'
              : '肤况变化';
          days[day] = current.copyWith(
            care: [...current.care, '$label · ${names.join('、')}'],
          );
        } on FormatException {
          continue;
        }
      }
    }
    return days;
  }

  Future<String> _owner(Database database) async {
    final rows = await database.query(
      'app_settings',
      where: 'setting_key=?',
      whereArgs: ['mobile_identity_v1'],
    );
    if (rows.isEmpty) return '';
    final identity = jsonDecode(rows.single['setting_value'] as String);
    return identity['ownerId'] as String;
  }

  Future<void> saveQuickRecord({
    required DateTime date,
    required String text,
    required List<String> imagePaths,
  }) async {
    final normalizedText = text.trim();
    if (normalizedText.isEmpty && imagePaths.isEmpty) {
      throw ArgumentError('快捷记录不能同时缺少文字和图片。');
    }

    final database = await _database.database;
    final recordDate = DateKeyCodec.encode(date);
    final createdAt = DateTime.now().toIso8601String();

    await database.transaction((transaction) async {
      if (normalizedText.isNotEmpty) {
        await _insertCalendarRecord(
          transaction,
          recordDate: recordDate,
          entryType: 'text',
          textContent: normalizedText,
          imagePaths: const [],
          createdAt: createdAt,
        );
      }
      if (imagePaths.isNotEmpty) {
        await _insertCalendarRecord(
          transaction,
          recordDate: recordDate,
          entryType: 'image',
          imagePaths: imagePaths,
          createdAt: createdAt,
        );
      }
    });
  }

  Future<void> _insertCalendarRecord(
    DatabaseExecutor database, {
    required String recordDate,
    required String entryType,
    String? textContent,
    required List<String> imagePaths,
    required String createdAt,
  }) async {
    await database.insert('calendar_records', {
      'record_date': recordDate,
      'entry_type': entryType,
      'text_content': textContent,
      'image_paths': jsonEncode(imagePaths),
      'created_at': createdAt,
    });
  }

  static List<String> _decodeImagePaths(String? encodedPaths) {
    if (encodedPaths == null || encodedPaths.isEmpty) {
      return const [];
    }

    try {
      final decoded = jsonDecode(encodedPaths);
      if (decoded is! List) {
        return const [];
      }
      return decoded.whereType<String>().toList(growable: false);
    } on FormatException {
      return const [];
    }
  }
}
