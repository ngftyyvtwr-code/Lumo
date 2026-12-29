import 'dart:convert';
import 'permission_policy.dart';
import 'skydive/dsl.dart';
import 'skydive/safety.dart';

enum ForecastKind { safe, review, deny, unknown }

class ForecastStep {
  final DslAction action;
  final SafetyDecision safety;
  final String permission;
  final ForecastKind kind;
  final bool dynamic;
  final String note;
  const ForecastStep(this.action, this.safety, this.permission, this.kind,
      {this.dynamic = false, this.note = ''});
}

class ForecastAlternative {
  final String source;
  final DslBatch? batch;
  final String? error;
  final List<ForecastStep> steps;
  final int ttlMs;
  const ForecastAlternative(
      this.source, this.batch, this.error, this.steps, this.ttlMs);
  bool get valid => batch != null;
  int get denied => steps.where((s) => s.kind == ForecastKind.deny).length;
  int get review => steps.where((s) => s.kind == ForecastKind.review).length;
  int get unknown => steps.where((s) => s.kind == ForecastKind.unknown).length;
  int get high => steps.where((s) => s.safety.level == 'L3').length;
  int get phoneWrites => steps
      .where((s) => const {
            'tap',
            'press',
            'swipe',
            'scroll',
            'type',
            'key',
            'open'
          }.contains(s.action.verb))
      .length;
}

class CounterfactualSimulator {
  static ForecastAlternative evaluate(
    String source, {
    required String packageName,
    required PermissionPolicy policy,
  }) {
    final text = source.trim();
    if (text.isEmpty) return const ForecastAlternative('', null, '方案为空', [], 0);
    if (text.length > 4000)
      return const ForecastAlternative('', null, '方案超过 4,000 字符', [], 0);
    try {
      final batch = DslParser.parse(text);
      if (batch.actions.length > 10)
        return const ForecastAlternative('', null, '每套方案最多 10 步', [], 0);
      final steps = <ForecastStep>[];
      for (final a in batch.actions) {
        final tool = a.toolName ?? '';
        final readOnly = const {
              'shot',
              'screenshot',
              'wait',
              'noop',
              'done',
              'ask'
            }.contains(a.verb) ||
            (a.verb == 'call' && isReadOnlyTool(tool));
        final phone = const {
              'tap',
              'press',
              'swipe',
              'scroll',
              'type',
              'key',
              'open'
            }.contains(a.verb) ||
            (a.verb == 'call' && isPhoneControlTool(tool));
        final unresolved = {'skill', 'ddz'}.contains(a.verb) ||
            (a.verb == 'call' &&
                !isReadOnlyTool(tool) &&
                !isPhoneControlTool(tool) &&
                !tool.startsWith('netpen_'));
        SafetyDecision safety;
        if (a.verb == 'call') {
          Map<String, dynamic> args = {};
          try {
            final value = jsonDecode(a.toolArgs ?? '{}');
            if (value is Map) args = Map<String, dynamic>.from(value);
          } catch (_) {}
          safety = SafetyEngine.evaluateToolCall(tool, args,
              pkg: packageName,
              targetText: a.text ?? '',
              autoApproveAll: false);
        } else if (a.verb == 'remember') {
          safety = const SafetyDecision('L1', 'allow', '写入本地记忆，需检查会话权限');
        } else if (unresolved) {
          safety =
              const SafetyDecision('L2', 'require_user', '包含需运行时解释的技能或动态动作');
        } else {
          safety =
              SafetyEngine.evaluate(a, pkg: packageName, autoApproveAll: false);
        }
        final permission = policy.decide(
            level: safety.level,
            safetyAllowed: safety.isAllow,
            isPhone: phone,
            readOnlyAction: readOnly);
        final kind = safety.isBlock || permission == decisionDeny
            ? ForecastKind.deny
            : unresolved
                ? ForecastKind.unknown
                : safety.isRequireUser || permission == decisionAsk
                    ? ForecastKind.review
                    : ForecastKind.safe;
        steps.add(ForecastStep(a, safety, permission, kind,
            dynamic: unresolved,
            note: unresolved
                ? '只显示已知本机规则。实际技能步骤、页面变化和工具副作用无法静态预测。'
                : safety.reason));
      }
      return ForecastAlternative(text, batch, null, List.unmodifiable(steps),
          batch.actions.fold<int>(0, (total, a) => total + a.effectiveTtl));
    } on DslError catch (e) {
      return ForecastAlternative(
          text,
          null,
          '${e.code} · ${e.message}${e.position == null ? '' : '（位置 ${e.position}）'}',
          const [],
          0);
    } catch (_) {
      return const ForecastAlternative('', null, '方案无法解析', [], 0);
    }
  }
}
