import 'dart:convert';

import 'models.dart';
import 'store.dart';

typedef CapsulePlan = ({
  String title,
  String details,
  String nextStep,
  String status
});

/// A preview is immutable and bound to the target content the user reviewed.
/// Only the public, portable fields of plans and appearance may cross devices.
class CapsuleImportPreview {
  final List<CapsulePlan> additions;
  final int duplicates;
  final String? themeMode;
  final double? fontScale;
  final String _target;
  final bool _includesPlans;
  bool _used = false;

  CapsuleImportPreview._(this.additions, this.duplicates, this.themeMode,
      this.fontScale, this._target, this._includesPlans);

  static Map<String, dynamic> exportState(AppStore store,
          {required bool plans, required bool appearance}) =>
      {
        if (plans)
          'plans': [
            for (final p in store.taskPlans)
              {
                'title': p.title,
                'details': p.details,
                'nextStep': p.nextStep,
                'status': p.status
              }
          ],
        if (appearance)
          'appearance': {
            'themeMode': store.themeMode,
            'fontScale': store.fontScale,
          }
      };

  static String _snapshot(AppStore store, bool plans, bool appearance) =>
      jsonEncode(exportState(store, plans: plans, appearance: appearance));

  static String _field(Map item, String key, int max, {String fallback = ''}) {
    final raw = item.containsKey(key) ? item[key] : fallback;
    if (raw is! String || raw.length > max) {
      throw const FormatException('计划字段类型或长度不符合当前版本');
    }
    return raw.trim();
  }

  static CapsuleImportPreview inspect(
      Map<String, dynamic> state, AppStore store) {
    if (state.isEmpty ||
        state.keys.any((k) => !const {'plans', 'appearance'}.contains(k))) {
      throw const FormatException('胶囊含有当前版本不支持的内容');
    }
    final includePlans = state.containsKey('plans');
    final includeAppearance = state.containsKey('appearance');
    final additions = <CapsulePlan>[];
    var duplicates = 0;
    if (includePlans) {
      final input = state['plans'];
      if (input is! List || input.length > 100) {
        throw const FormatException('计划格式错误或超过 100 条');
      }
      final seen = <CapsulePlan>{
        for (final p in store.taskPlans)
          (
            title: p.title,
            details: p.details,
            nextStep: p.nextStep,
            status: p.status
          )
      };
      for (final item in input) {
        if (item is! Map ||
            item.keys.any((k) => !const {
                  'title',
                  'details',
                  'nextStep',
                  'status'
                }.contains(k))) {
          throw const FormatException('计划包含不兼容的内容');
        }
        final record = (
          title: _field(item, 'title', 100),
          details: _field(item, 'details', 1000),
          nextStep: _field(item, 'nextStep', 300),
          status: _field(item, 'status', 10, fallback: 'planned'),
        );
        if (record.title.isEmpty ||
            !const {'planned', 'active', 'paused', 'done'}
                .contains(record.status)) {
          throw const FormatException('计划缺少标题或包含不支持的状态');
        }
        if (seen.add(record)) {
          additions.add(record);
        } else {
          duplicates++;
        }
      }
      if (store.taskPlans.length + additions.length > 100) {
        throw FormatException(
            '本机还能添加 ${100 - store.taskPlans.length} 条计划，无法完整恢复。请先腾出空间。');
      }
    }
    String? theme;
    double? scale;
    if (includeAppearance) {
      final appearance = state['appearance'];
      if (appearance is! Map ||
          appearance.keys
              .any((k) => !const {'themeMode', 'fontScale'}.contains(k))) {
        throw const FormatException('外观设置格式不兼容');
      }
      final mode = appearance['themeMode'];
      final value = appearance['fontScale'];
      if (mode is! String ||
          !const {'system', 'dark', 'light'}.contains(mode) ||
          value is! num ||
          !value.isFinite ||
          value < 0.85 ||
          value > 1.30) {
        throw const FormatException('主题或字体大小不在当前版本支持范围内');
      }
      theme = mode;
      scale = value.toDouble();
    }
    return CapsuleImportPreview._(
        List.unmodifiable(additions),
        duplicates,
        theme,
        scale,
        _snapshot(store, includePlans, includeAppearance),
        includePlans);
  }

  String get summary {
    final theme = switch (themeMode) {
      'light' => '浅色',
      'dark' => '深色',
      _ => '跟随系统',
    };
    return [
      if (_includesPlans)
        '追加 ${additions.length} 条计划，跳过 $duplicates 条完全重复的计划。保留本机计划。',
      if (themeMode != null)
        '将本机主题改为$theme，字号改为 ${(fontScale! * 100).round()}%。',
    ].join('\n');
  }

  Future<void> apply(AppStore store) async {
    if (_used ||
        _target != _snapshot(store, _includesPlans, themeMode != null)) {
      throw StateError('本机内容已变化或预览已使用，请重新解密预览');
    }
    _used = true;
    final now = DateTime.now().millisecondsSinceEpoch;
    final imported = [
      for (final p in additions)
        TaskPlan(
          id: newId(),
          title: p.title,
          details: p.details,
          nextStep: p.nextStep,
          status: p.status,
          createdAt: now,
          updatedAt: now,
          sourceLabel: '来自加密胶囊',
          events: [
            TaskPlanEvent(
                id: newId(),
                createdAt: now,
                type: 'imported',
                detail: '从加密胶囊恢复计划')
          ],
        )
    ];
    await store.commitCapsule(imported, theme: themeMode, scale: fontScale);
  }
}
