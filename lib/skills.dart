import 'skydive/dsl.dart';

/// 一条可本地回放的「手机技能 / DSL 宏」。
/// 模板用 {{key}} 表示参数，params 存参数默认值；执行时先在本地替换参数再交给 DslExecutor 执行，
/// 全程不需要模型逐动作决策（零模型轮次、零 token），任何一步失败即停止。
class SkillItem {
  final String id;
  String name;
  String title;
  String desc;
  String dsl;
  Map<String, String> params;
  bool enabled;
  bool builtin;
  int createdAt;
  int useCount;
  int okCount;
  int failCount;

  SkillItem({
    required this.id,
    required this.name,
    required this.title,
    required this.desc,
    required this.dsl,
    Map<String, String>? params,
    this.enabled = true,
    this.builtin = false,
    int? createdAt,
    this.useCount = 0,
    this.okCount = 0,
    this.failCount = 0,
  })  : params = params ?? <String, String>{},
        createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'title': title,
        'desc': desc,
        'dsl': dsl,
        'params': params,
        'enabled': enabled,
        'builtin': builtin,
        'createdAt': createdAt,
        'useCount': useCount,
        'okCount': okCount,
        'failCount': failCount,
      };

  factory SkillItem.fromJson(Map<String, dynamic> j) {
    final rawParams = j['params'];
    final p = <String, String>{};
    if (rawParams is Map) {
      for (final e in rawParams.entries) {
        p[e.key.toString()] = e.value?.toString() ?? '';
      }
    }
    return SkillItem(
      id: (j['id'] ?? '') as String,
      name: (j['name'] ?? '') as String,
      title: (j['title'] ?? j['name'] ?? '') as String,
      desc: (j['desc'] ?? '') as String,
      dsl: (j['dsl'] ?? '') as String,
      params: p,
      enabled: j['enabled'] != false,
      builtin: j['builtin'] == true,
      createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
      useCount: (j['useCount'] as num?)?.toInt() ?? 0,
      okCount: (j['okCount'] as num?)?.toInt() ?? 0,
      failCount: (j['failCount'] as num?)?.toInt() ?? 0,
    );
  }
}

final RegExp _paramToken = RegExp(r'\{\{\s*([a-zA-Z_][a-zA-Z0-9_]*)\s*\}\}');

/// 提取 DSL 模板里用到的全部 {{参数名}}
Set<String> extractSkillParamNames(String dsl) {
  final out = <String>{};
  for (final m in _paramToken.allMatches(dsl)) {
    out.add(m.group(1)!);
  }
  return out;
}

/// 转义嵌入到 DSL 双引号字符串里的值（即使在非引号位置，转义也不影响普通字母数字参数）
String _escapeForDsl(String v) =>
    v.replaceAll('\\', r'\\').replaceAll('"', r'\"');

/// 解析 `技能名|key=value|key2=value2` 形式的调用参数（与 ddz 的 | 分隔风格一致，省去 JSON 嵌套转义）。
({String name, Map<String, String> args}) parseSkillSpec(String text) {
  final t = text.trim();
  if (t.isEmpty) throw const FormatException('skill 参数不能为空，格式：技能名 或 技能名|key=value');
  final parts = t.split('|');
  final name = parts.first.trim().replaceAll('"', '');
  if (name.isEmpty) throw const FormatException('skill 技能名不能为空');
  final args = <String, String>{};
  for (var i = 1; i < parts.length; i++) {
    final seg = parts[i].trim();
    if (seg.isEmpty) continue;
    final eq = seg.indexOf('=');
    if (eq <= 0) {
      throw FormatException('skill 参数段「$seg」格式不对，应为 key=value（例如 app=com.android.settings）');
    }
    final k = seg.substring(0, eq).trim();
    final v = seg.substring(eq + 1).trim();
    if (k.isNotEmpty) args[k] = v;
  }
  return (name: name, args: args);
}

/// 用默认值 + 调用参数渲染并解析技能 DSL 为 DslBatch。
/// 会校验：所有 {{参数}} 都有值、语法合法、动作数 ≤10、不含嵌套 skill（防无限递归）。
DslBatch renderSkillBatch(
  SkillItem skill,
  Map<String, String> callArgs, {
  bool allowNestedSkill = false,
}) {
  final values = <String, String>{...skill.params};
  for (final e in callArgs.entries) {
    values[e.key] = e.value;
  }
  final rendered = skill.dsl.replaceAllMapped(_paramToken, (m) {
    final k = m.group(1)!;
    final v = values[k];
    if (v == null) {
      throw FormatException('技能「${skill.name}」缺少参数 $k 的值（可传参数 $k=... 或在技能里设默认值）');
    }
    return _escapeForDsl(v);
  });
  if (rendered.contains('{{')) {
    throw FormatException('技能「${skill.name}」模板里存在无法识别的占位符 {{...}}');
  }
  try {
    final batch = DslParser.parse(rendered);
    if (!allowNestedSkill && batch.actions.any((a) => a.verb == 'skill')) {
      throw const FormatException('技能模板里不能再嵌套 skill 调用（防止无限递归）');
    }
    return batch;
  } on DslError catch (e) {
    throw FormatException('技能 DSL 不合法：$e');
  }
}

/// 保存前校验技能定义（含参数默认值齐全、语法、动作数、无嵌套 skill），合法时返回 null，否则返回错误原因。
String? validateSkillDefinition({
  required String name,
  required String dsl,
  required Map<String, String> params,
}) {
  final n = name.trim();
  if (n.isEmpty) return '技能标识名（name）不能为空';
  if (n.contains('|') || n.contains('"') || n.contains('\n')) {
    return '技能标识名不能包含 |、双引号或换行';
  }
  if (dsl.trim().isEmpty) return 'DSL 模板不能为空';
  final missing = <String>[];
  for (final p in extractSkillParamNames(dsl)) {
    if (!params.containsKey(p)) missing.add(p);
  }
  if (missing.isNotEmpty) {
    return '模板里用到了占位符 {{${missing.join('}}, {{')}}，请在参数默认值里为它们各设一个默认值';
  }
  try {
    renderSkillBatch(
      SkillItem(id: 'check', name: n, title: n, desc: '', dsl: dsl, params: params),
      const <String, String>{},
    );
    return null;
  } on FormatException catch (e) {
    return e.message;
  }
}

/// 首次启动预置的安全内置技能（不含任何盲点按钮坐标，纯 open/key/wait/shot，安全可验证）。
List<SkillItem> buildDefaultSkills() {
  return [
    SkillItem(
      id: 'builtin_open_app_shot',
      name: 'open-app-shot',
      title: '打开应用并截图',
      desc: '按包名或应用名打开一个应用，等待加载后截图回传，适合作为任务第一步本地预热。',
      dsl: 'open "{{app}}" ttl=8000 ; wait {{wait_ms}} ; shot ttl=4000',
      params: {'app': 'com.android.settings', 'wait_ms': '800'},
      builtin: true,
    ),
    SkillItem(
      id: 'builtin_back_shot',
      name: 'back-and-shot',
      title: '按返回键并截图',
      desc: '按一次 BACK 返回上一级，等待过渡动画后截图回传，用于退出弹窗或页面后确认界面。',
      dsl: 'key BACK ttl=2000 ; wait 500 ; shot ttl=4000',
      params: const <String, String>{},
      builtin: true,
    ),
    SkillItem(
      id: 'builtin_home_shot',
      name: 'home-and-shot',
      title: '回桌面并截图',
      desc: '按 HOME 回到手机桌面并截图确认，用于任务收尾或卡住时先退回干净桌面。',
      dsl: 'key HOME ttl=2000 ; wait 800 ; shot ttl=4000',
      params: const <String, String>{},
      builtin: true,
    ),
  ];
}
