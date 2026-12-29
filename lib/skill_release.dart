import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'p2_capabilities.dart';
import 'skills.dart';
import 'store.dart';

/// The UI obtains explicit approval for the selected entry and the current snapshot.
/// An applied version is local only. Restoring never re-enables a disabled skill.
class SkillRelease {
  static Future<void> applySigned({
    required AppStore store,
    required P2EvolutionLedger ledger,
    required EvolutionEntry entry,
    required String reviewedSnapshot,
  }) async {
    final old = store.skills.where((s) => s.id == entry.skillId).firstOrNull;
    if (old == null || jsonEncode(old.toJson()) != reviewedSnapshot) {
      throw StateError('当前技能已经变更，请重新审核');
    }
    final next = await ledger.signedReplacement(entry, old);
    await store.commitReviewedSkill(next, expected: reviewedSnapshot);
  }

  static Future<void> enableTested({
    required AppStore store,
    required SkillForgeReport report,
    required String? reviewedSnapshot,
  }) async {
    final candidate = report.candidate;
    if (!report.passed ||
        candidate == null ||
        !report.matchesTestedDefinition ||
        !P2PluginGuard.scan(candidate).valid) {
      throw StateError('请重新运行本地测试并审核');
    }
    final prefs = await SharedPreferences.getInstance();
    if (!report.matchesTestedDefinition) throw StateError('候选版本已变化，请重新测试');
    final existing = store.findSkill(candidate.name);
    final next = SkillItem(
      id: existing?.id ?? newId(),
      name: candidate.name,
      title: candidate.title,
      desc: candidate.desc,
      dsl: candidate.dsl,
      params: Map.of(candidate.params),
      enabled: true,
      createdAt: existing?.createdAt,
      useCount: existing?.useCount ?? 0,
      okCount: existing?.okCount ?? 0,
      failCount: existing?.failCount ?? 0,
    );
    if (PluginQuarantineRegistry(prefs).isQuarantined(next.id)) {
      throw StateError('请先复核隔离状态，再启用这个技能');
    }
    await store.commitReviewedSkill(next, expected: reviewedSnapshot);
  }
}
