/// 权限策略与对话预设（纯逻辑 + 文案，不依赖 Flutter，方便单元测试）。
///
/// 三档「新对话默认 / 这次对话的权限」：
///   readonly  仅可查看   只看文件，不做修改
///   workspace 工作区内修改 可改工作区内的文件，越界先问你（默认）
///   full      完全权限   不再确认，直接执行（L3 高危仍然强制确认，这是不可关闭的硬底线）
///
/// 「手机操控确认」：
///   always_allow      始终免确认
///   sensitive         敏感操作先确认（默认：点支付/删数据/输密码等 L2/L3 才问）
///   every             每次操控都确认（L0/L1 的手机点击、输入也会先问）
library;

const String permReadonly = 'readonly';
const String permWorkspace = 'workspace';
const String permFull = 'full';

const List<String> permModes = <String>[permReadonly, permWorkspace, permFull];

const Map<String, String> permTitles = <String, String>{
  permReadonly: '仅可查看',
  permWorkspace: '工作区内修改',
  permFull: '完全权限',
};

const Map<String, String> permDescs = <String, String>{
  permReadonly: '只看文件，不做修改',
  permWorkspace: '可改工作区内的文件，越界先问你',
  permFull: '不再确认，直接执行',
};

String normalizePermMode(String? m) =>
    (m != null && permModes.contains(m)) ? m : permWorkspace;

String permTitle(String? m) => permTitles[normalizePermMode(m)]!;
String permDesc(String? m) => permDescs[normalizePermMode(m)]!;

const String phoneConfirmAlways = 'always_allow';
const String phoneConfirmSensitive = 'sensitive';
const String phoneConfirmEvery = 'every';

const List<String> phoneConfirmModes = <String>[
  phoneConfirmAlways,
  phoneConfirmSensitive,
  phoneConfirmEvery,
];

const Map<String, String> phoneConfirmTitles = <String, String>{
  phoneConfirmAlways: '始终免确认',
  phoneConfirmSensitive: '敏感操作先确认',
  phoneConfirmEvery: '每次都确认',
};

const Map<String, String> phoneConfirmDescs = <String, String>{
  phoneConfirmAlways: '手机操控（点击/输入/滑动/打开应用）不再逐次确认；支付、输密码、删数据等 L3 高危仍强制确认',
  phoneConfirmSensitive: '只在支付、输密码、删除数据等敏感操作（L2/L3）前先问你（默认）',
  phoneConfirmEvery: '每次点击屏幕、输入、滑动、打开应用前都先问你（L3 高危照旧强制确认）',
};

String normalizePhoneConfirm(String? v) =>
    (v != null && phoneConfirmModes.contains(v)) ? v : phoneConfirmSensitive;

String phoneConfirmTitle(String? v) => phoneConfirmTitles[normalizePhoneConfirm(v)]!;

/// 会修改手机状态 / 影响外部世界的普通模式工具（手机操控确认策略作用于它们）
const Set<String> phoneControlTools = <String>{
  'phone_tap',
  'phone_tap_text',
  'phone_input',
  'phone_swipe',
  'phone_global',
  'phone_open_app',
};

/// 只读工具：仅可查看模式下仍然允许（看时间、算数、看设备信息、截图感知）
const Set<String> readOnlyTools = <String>{
  'get_current_time',
  'calc',
  'device_info',
  'phone_screen',
  'memory_save',
  'memory_forget',
  'doudizhu_hint',
  'skill_list',
  'skill_save',
};

bool isPhoneControlTool(String name) => phoneControlTools.contains(name);
bool isReadOnlyTool(String name) => readOnlyTools.contains(name);

/// DSL 里会改变手机/外部状态的动作
const Set<String> mutatingDslVerbs = <String>{
  'tap',
  'press',
  'swipe',
  'scroll',
  'type',
  'key',
  'open',
  'call',
  'skill',
};

bool isMutatingDslVerb(String verb) => mutatingDslVerbs.contains(verb);

const String decisionAllow = 'allow';
const String decisionAsk = 'ask';
const String decisionDeny = 'deny';

/// 审批策略：把安全引擎的等级 + 用户选的权限档，合成最终动作。
class PermissionPolicy {
  /// readonly | workspace | full
  final String mode;

  /// always_allow | sensitive | every
  final String phoneConfirm;

  const PermissionPolicy({
    String mode = permWorkspace,
    String phoneConfirm = phoneConfirmSensitive,
  })  : mode = mode == permFull || mode == permReadonly ? mode : permWorkspace,
        phoneConfirm = phoneConfirm == phoneConfirmAlways ||
                phoneConfirm == phoneConfirmEvery
            ? phoneConfirm
            : phoneConfirmSensitive;

  bool get isReadOnly => mode == permReadonly;
  bool get isFull => mode == permFull;

  /// - [level] 安全引擎等级：L0 / L1 / L2 / L3
  /// - [safetyAllowed] 安全引擎自身给出 allow（L0/L1 恒为 true；L2 仅「始终允许该工具」时为 true）
  /// - [isPhone] 是否手机操控类动作
  /// - [readOnlyAction] 是否只读动作（仅可查看模式下放行）
  String decide({
    required String level,
    required bool safetyAllowed,
    required bool isPhone,
    required bool readOnlyAction,
  }) {
    // 仅可查看：只读动作放行，其余一律拒绝（不是逐次询问，而是直接不允许执行）
    if (mode == permReadonly) {
      return readOnlyAction ? decisionAllow : decisionDeny;
    }
    // L3 高危（支付 / 密码框 / 银行卡等）：任何模式下都强制确认，永不自动放行
    if (level == 'L3') return decisionAsk;
    if (mode == permFull) return decisionAllow;
    // 工作区内修改（默认）
    if (isPhone && phoneConfirm == phoneConfirmEvery) return decisionAsk;
    if (level == 'L2') {
      if (isPhone && phoneConfirm == phoneConfirmAlways) return decisionAllow;
      if (safetyAllowed) return decisionAllow;
      return decisionAsk;
    }
    return decisionAllow;
  }

  /// 「本次对话内始终允许」是否可用（L3、以及「每次都确认」的手机操控不可勾选）
  bool canAllowForTurn({required String level, required bool isPhone}) {
    if (level == 'L3') return false;
    if (isPhone && phoneConfirm == phoneConfirmEvery) return false;
    return true;
  }

  /// 旧「自动同意所有工具」开关的等价表达
  bool get autoApproveAllTools => mode == permFull;

  @override
  bool operator ==(Object other) =>
      other is PermissionPolicy &&
      other.mode == mode &&
      other.phoneConfirm == phoneConfirm;

  @override
  int get hashCode => Object.hash(mode, phoneConfirm);

  @override
  String toString() => 'PermissionPolicy($mode, $phoneConfirm)';
}

// ---------------------------------------------------------------------------
// 对话预设（「这次对话的预设」）
// ---------------------------------------------------------------------------

const String presetStandard = 'standard';
const String presetChat = 'chat';
const String presetPtc = 'ptc';
const String presetMinimal = 'minimal';
const String presetCreative = 'creative';
const String presetCompanion = 'companion';

class ChatPreset {
  final String id;
  final String title;
  final String desc;

  /// false = 本次对话不挂任何工具、不操作手机（纯聊天）
  final bool tools;

  /// 是否使用 Lumo 默认人格（伙伴模式会换成陪聊口吻）
  final String? promptAddon;

  const ChatPreset({
    required this.id,
    required this.title,
    required this.desc,
    this.tools = true,
    this.promptAddon,
  });
}

const List<ChatPreset> chatPresets = <ChatPreset>[
  ChatPreset(
    id: presetStandard,
    title: '标准模式',
    desc: '工具、屏幕操作和记忆，适合大多数任务',
  ),
  ChatPreset(
    id: presetChat,
    title: 'chat',
    desc: '纯聊天，不调用任何工具',
    tools: false,
  ),
  ChatPreset(
    id: presetPtc,
    title: 'PTC 模式',
    desc: '批量调用工具，再筛选、统计、汇总',
    promptAddon: '【本次对话预设：PTC 批量工具模式】可以在一轮里连续调用多个工具批量收集信息，'
        '再统一筛选、统计、汇总后回答用户；能并行的读取类工具尽量一起调用，减少往返轮数。'
        'L3 高危操作（支付/输密码/删除数据）仍会逐次请用户确认。',
  ),
  ChatPreset(
    id: presetMinimal,
    title: '极简模式',
    desc: '步骤和回复都最少，只给结果',
    promptAddon: '【本次对话预设：极简模式】尽量用最少的步骤完成，不做多余解释和寒暄，'
        '回复只给结论、关键数字和必要的下一步。',
  ),
  ChatPreset(
    id: presetCreative,
    title: '创造模式',
    desc: '让 Lumo 把可复用流程写成本机技能宏',
    promptAddon: '【本次对话预设：创造模式】除了完成任务，还留意可复用的流程：'
        '任务完成后可用 skill_save 把稳定步骤保存成本机技能宏（DSL），方便下次 skill_run 一键回放；'
        '也可以帮用户写小工具脚本或改进提示词。',
  ),
  ChatPreset(
    id: presetCompanion,
    title: '伙伴',
    desc: '只有角色人设的聊天，没有工具',
    tools: false,
    promptAddon: '【本次对话预设：伙伴】以温暖、口语化、有记忆感的伙伴口吻陪用户聊天，'
        '不调用任何工具、不操作手机；用简短自然的话回应，像朋友一样。',
  ),
];

ChatPreset presetById(String? id) {
  for (final p in chatPresets) {
    if (p.id == id) return p;
  }
  return chatPresets.first;
}

String presetTitle(String? id) => presetById(id).title;
String presetDesc(String? id) => presetById(id).desc;
bool presetUsesTools(String? id) => presetById(id).tools;
String? presetPromptAddon(String? id) => presetById(id).promptAddon;