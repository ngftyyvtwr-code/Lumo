import 'dsl.dart';

/// 本机 Safety Engine（规范第 6 章）。
///
/// 原则：
/// - 本机策略优先于云端指令，云端策略只能加严不能放松；
/// - 风险等级结合动作类型、目标文本 / resource-id、目标 App 包名判断，不只靠单一正则；
/// - 无法判断风险时默认不自动执行（require_user）；
/// - L3（支付/密码/验证码等）必须逐次用户确认，自动同意也不能绕过。

class SafetyDecision {
  /// L0 ~ L3
  final String level;

  /// allow（自动执行）| require_user（需要确认）| block（直接禁止）
  final String decision;
  final String reason;

  const SafetyDecision(this.level, this.decision, this.reason);

  bool get isAllow => decision == 'allow';
  bool get isRequireUser => decision == 'require_user';
  bool get isBlock => decision == 'block';

  Map<String, dynamic> toJson() => {
        'level': level,
        'decision': decision,
        'reason': reason,
      };
}

const List<String> _l3Keywords = [
  '支付',
  '付款',
  '转账',
  '付款码',
  '确认支付',
  '立即支付',
  '密码',
  'password',
  'pwd',
  '验证码',
  '银行卡',
  '绑卡',
  '实名',
  '提现',
  '充值',
  '人脸识别',
  '指纹',
  '账户授权',
  '安全设置',
];

const List<String> _l2Keywords = [
  '发送',
  '提交',
  '发布',
  '删除',
  '清空',
  '移除',
  '购买',
  '下单',
  '下单支付',
  '注销',
  '退出登录',
  '卸载',
  '格式化',
  '恢复出厂',
  '分享',
  '同意并',
];

const List<String> _l3Packages = [
  'bank',
  'alipay',
  'unionpay',
  'wallet',
];

class SafetyEngine {
  /// 由 AppStore 同步的安全配置（DSL 与普通工具共用）
  static bool guardPaymentApps = true;
  static Set<String> extraBlockedPkgs = <String>{};

  static bool matchesBlockedPkg(String pkg) {
    final p = pkg.trim().toLowerCase();
    if (p.isEmpty) return false;
    for (final raw in extraBlockedPkgs) {
      final b = raw.trim().toLowerCase();
      if (b.isEmpty) continue;
      if (p == b || p.startsWith('$b.')) return true;
    }
    return false;
  }

  static bool isPaymentOrBankPkg(String pkg) {
    final p = pkg.trim().toLowerCase();
    if (p.isEmpty) return false;
    const keys = <String>[
      'alipay',
      'unionpay',
      'tenpay',
      'creditcard',
      '.bank',
      'bankof',
      'icbc',
      'ccb',
      'abchina',
      'cmbchina',
      'cmbc',
      'spdb',
      'cebbank',
      'pingan',
      'boc.cn',
      'bocd',
      'wallet',
    ];
    return keys.any(p.contains);
  }

  /// 普通工具模式（非 DSL）的安全评估：映射到与 DSL 一致的 L0~L3 规则。
  static SafetyDecision evaluateToolCall(
    String toolName,
    Map<String, dynamic> args, {
    String pkg = '',
    String targetText = '',
    bool isPasswordTarget = false,
    bool autoApproveAll = false,
  }) {
    // 技能工具内部逐步由 DslExecutor 评估安全，不在外层重复弹确认
    if (toolName == 'skill_save' ||
        toolName == 'skill_run' ||
        toolName == 'skill_list') {
      return const SafetyDecision('L0', 'allow', '技能工具内部自带逐步安全闸');
    }
    if (toolName == 'phone_screen') {
      return const SafetyDecision('L0', 'allow', '只读屏幕');
    }
    if (toolName == 'ask_workbuddy') {
      return SafetyDecision(
        'L1',
        autoApproveAll ? 'allow' : 'require_user',
        '调用 WorkBuddy 外脑（会切到 WorkBuddy App 提问并消耗其积分）',
      );
    }
    final isMutatingPhone = toolName.startsWith('phone_tap') ||
        toolName == 'phone_input' ||
        toolName == 'phone_swipe';
    if (isMutatingPhone && matchesBlockedPkg(pkg)) {
      return const SafetyDecision('L3', 'block', '当前 App 在「不碰名单」中，禁止操作');
    }
    if (toolName == 'phone_global') {
      final act = (args['action'] ?? '').toString().toUpperCase();
      if (act == 'BACK' || act == 'HOME') {
        return const SafetyDecision('L0', 'allow', '退出/返回桌面允许直接执行');
      }
      return const SafetyDecision('L1', 'allow', '普通系统按键');
    }
    if (toolName == 'phone_open_app') {
      final targetApp = (args['app'] ?? '').toString().trim();
      if (matchesBlockedPkg(targetApp)) {
        return const SafetyDecision('L3', 'block', '目标 App 在「不碰名单」中，禁止打开');
      }
      return SafetyDecision('L1', autoApproveAll ? 'allow' : 'require_user', '打开应用');
    }
    if (toolName.startsWith('netpen_')) {
      const readOnly = {
        'netpen_status',
        'netpen_remote_status',
        'netpen_remote_log',
      };
      if (readOnly.contains(toolName)) {
        return const SafetyDecision('L0', 'allow', '只读查询 NetPen 状态');
      }
      if (toolName == 'netpen_remote_service') {
        final act = (args['action'] ?? '').toString();
        if (act == 'stop' || act == 'netfix' || act == 'uninstall') {
          return const SafetyDecision('L3', 'require_user', '停止/卸载电脑网络服务需本人确认');
        }
      }
      if (autoApproveAll) {
        return const SafetyDecision('L2', 'allow', '修改网络分流配置（已开启自动同意）');
      }
      return const SafetyDecision('L2', 'require_user', '修改网络分流配置');
    }

    DslAction? pseudo;
    switch (toolName) {
      case 'phone_tap':
        pseudo = DslAction(verb: 'tap', text: targetText);
        break;
      case 'phone_tap_text':
        pseudo = DslAction(verb: 'tap', text: (args['text'] ?? '').toString());
        break;
      case 'phone_input':
        pseudo = DslAction(verb: 'type', text: (args['text'] ?? '').toString());
        break;
      case 'phone_swipe':
        pseudo = const DslAction(verb: 'swipe', dur: 300);
        break;
      default:
        // 本地非手机工具：保持原有按 autoApproveAll / autoAllowedTools 行为（L1 allow）
        return const SafetyDecision('L1', 'allow', '本地工具');
    }

    var dec = evaluate(pseudo,
        pkg: pkg, targetText: targetText, autoApproveAll: autoApproveAll);
    if (isPasswordTarget && pseudo.verb == 'type' && !dec.isBlock) {
      dec = const SafetyDecision('L3', 'require_user', '正在向密码/验证码输入框输入，需本人确认');
    }
    if (guardPaymentApps &&
        isPaymentOrBankPkg(pkg) &&
        (pseudo.verb == 'tap' || pseudo.verb == 'type' || pseudo.verb == 'swipe')) {
      return const SafetyDecision('L3', 'require_user', '当前处于支付/银行/钱包类应用，操作需逐次本人确认');
    }
    return dec;
  }

  /// 评估一条动作。[pkg] 为当前前台包名，[targetText] 为已解析目标节点的文本
  /// （节点 text / desc / resource-id 拼接），[autoApproveAll] 为用户是否开启了
  /// 「自动同意所有工具」（任务级授权）。
  static SafetyDecision evaluate(
    DslAction action, {
    String? pkg,
    String targetText = '',
    bool autoApproveAll = false,
  }) {
    final verb = action.verb;

    // 0) 「不碰名单」硬拦截（key BACK/HOME 放行以便退出该 App）
    final pkgLower = (pkg ?? '').toLowerCase();
    final allowExitKey =
        verb == 'key' && (action.keyName == 'BACK' || action.keyName == 'HOME');
    if (!allowExitKey) {
      if (matchesBlockedPkg(pkgLower)) {
        return const SafetyDecision('L3', 'block', '当前 App 在「不碰名单」中，禁止操作');
      }
      if (verb == 'open' && matchesBlockedPkg(action.text ?? '')) {
        return const SafetyDecision('L3', 'block', '目标 App 在「不碰名单」中，禁止打开');
      }
    }

    // 1) 收集用于风险判断的文本：动作里写的目标 + 实际解析到的节点文本
    final parts = <String>[
      if (action.selector != null &&
          (action.selector!.kind == SelectorKind.exactText ||
              action.selector!.kind == SelectorKind.regex ||
              action.selector!.kind == SelectorKind.resource))
        action.selector!.value,
      if (action.text != null) action.text!,
      if (action.expect != null) action.expect!,
      if (targetText.isNotEmpty) targetText,
    ];
    final hay = parts.join(' ').toLowerCase();

    bool hasAny(List<String> words) =>
        words.any((w) => hay.contains(w.toLowerCase()));

    // 2) 基础等级（按动作类型）
    String level = 'L0';
    var reason = '普通界面操作';
    switch (verb) {
      case 'type':
        level = 'L1';
        reason = '文本输入';
        break;
      case 'open':
        level = 'L0';
        reason = '启动应用';
        break;
      case 'swipe':
      case 'scroll':
        level = 'L0';
        reason = '滚动/滑动';
        break;
      case 'key':
        level = 'L0';
        reason = '系统按键';
        break;
      case 'ask':
        level = 'L0';
        reason = '向用户提问';
        break;
      case 'shot':
      case 'screenshot':
        level = 'L0';
        reason = '截取屏幕（只读）';
        break;
      case 'tap':
      case 'press':
        level = 'L0';
        reason = '点击控件';
        break;
    }

    // 3) 关键词 / 包名提级
    if (verb == 'open' && _l3Packages.any(pkgLower.contains)) {
      // 打开银行/支付类 App 不算高危，只是提示级别
    }
    if (hasAny(_l3Keywords)) {
      level = 'L3';
      reason = '命中高危关键词（支付 / 密码 / 验证码等）';
    } else if (hasAny(_l2Keywords)) {
      if (level != 'L3') {
        level = 'L2';
        reason = '命中敏感关键词（发送 / 提交 / 删除等）';
      }
    } else if (pkgLower.contains('bank') ||
        (guardPaymentApps && isPaymentOrBankPkg(pkgLower))) {
      if (verb == 'tap' ||
          verb == 'press' ||
          verb == 'type' ||
          verb == 'swipe' ||
          verb == 'scroll') {
        level = 'L3';
        reason = '当前在支付/银行/钱包类 App 内，防止误触资金键盘';
      }
    }

    // 4) 决定
    switch (level) {
      case 'L0':
      case 'L1':
        return SafetyDecision(level, 'allow', reason);
      case 'L2':
        if (autoApproveAll) {
          return SafetyDecision(level, 'allow', '$reason（已开启自动同意所有工具）');
        }
        return SafetyDecision(level, 'require_user', reason);
      case 'L3':
      default:
        return SafetyDecision('L3', 'require_user', '$reason，必须逐次确认');
    }
  }
}
