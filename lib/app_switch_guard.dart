/// 应用跳转与全局按键防乱跳守卫（纯函数，便于单元测试）。
/// 目标：杜绝「用户让模型根据发的截图完成练习，模型却自作主张一直跳到学习通 / 桌面 / 无关 App」。
library;

/// 常见 App 别名（用户口语 -> 包名关键字 / 常见 label 片段）
const Map<String, List<String>> _appAliases = {
  '微信': ['微信', 'weixin', 'tencent.mm'],
  'qq': ['qq', 'tencent.mobileqq'],
  '学习通': ['学习通', '超星', 'chaoxing'],
  '豆包': ['豆包', 'doubao'],
  '欢乐斗地主': ['斗地主', 'hlddz'],
  '斗地主': ['斗地主', 'hlddz'],
  '浏览器': ['浏览器', 'browser', 'chrome'],
  '设置': ['设置', 'settings'],
  '相册': ['相册', '图库', 'gallery', 'photos'],
  '图库': ['相册', '图库', 'gallery', 'photos'],
  '相机': ['相机', 'camera'],
  '地图': ['地图', 'map'],
  '淘宝': ['淘宝', 'taobao'],
  '抖音': ['抖音', 'aweme'],
  '小红书': ['小红书', 'xingin', 'xhs'],
  '网易云音乐': ['网易云', 'music', 'netease'],
  '音乐': ['音乐', 'music'],
};

/// 判断目标 App 是否出现在用户任务文本里
bool isAppMentionedByUser(String userText, String label, String pkg) {
  final text = userText.toLowerCase();
  if (text.isEmpty) return false;
  final lb = label.trim().toLowerCase();
  final pk = pkg.trim().toLowerCase();

  // 包名整体或末段出现
  if (pk.isNotEmpty && pk.contains('.') && text.contains(pk)) return true;
  final seg = pk.contains('.') ? pk.split('.').last : pk;
  if (seg.length >= 4 && RegExp(r'^[a-z0-9_]+$').hasMatch(seg) && text.contains(seg)) {
    return true;
  }

  // label 本身（长度 ≥ 2）直接出现
  if (lb.length >= 2 && text.contains(lb)) return true;

  // 别名表映射
  for (final entry in _appAliases.entries) {
    final keys = entry.value.map((e) => e.toLowerCase()).toList();
    final userHasAlias = text.contains(entry.key.toLowerCase()) ||
        keys.any((k) => k.length >= 4 && text.contains(k));
    final targetMatchesAlias = lb == entry.key.toLowerCase() ||
        keys.any((k) => lb.contains(k) || pk.contains(k));
    if (userHasAlias && targetMatchesAlias) return true;
  }
  return false;
}

String? evaluateAppJump({
  required String targetPkg,
  required String targetLabel,
  required String userText,
  required Set<String> recentExternalPkgs,
  required String lastExternalPkg,
  required String lastExternalLabel,
  required bool selfRequestedByUser,
  String selfPackage = 'com.pocketagent.pocket_agent',
}) {
  final pkg = targetPkg.trim();
  final label = targetLabel.trim().isEmpty ? pkg : targetLabel.trim();
  if (pkg.isEmpty) return null;

  // 1) 禁止主动切回Lumo自身（除非用户明确就是要操作Lumo自身）
  if (pkg == selfPackage) {
    if (selfRequestedByUser) return null;
    return '已拦截切回「Lumo」自身界面：执行任务时切回本聊天页会导致屏幕来回跳动或误触本机停止按钮。'
        '请继续在当前目标应用内完成操作，任务结束后用 done 汇报结果（若用户刚给了题目截图要你作答，请直接根据图片内容作答并用 done 给出答案）。';
  }

  final text = userText.toLowerCase();

  // 2) 学习通专项保护：用户没提「学习通/超星/chaoxing」时，严禁模型因「练习/作业/答题」联想擅自跳学习通
  if (pkg == 'com.chaoxing.mobile') {
    final mentionsChaoxing = text.contains('学习通') ||
        text.contains('超星') ||
        text.contains('chaoxing');
    if (!mentionsChaoxing) {
      final goLast = lastExternalPkg.isNotEmpty
          ? '若用户指的是「发截图给他那个 / 刚才那个 App」，请执行 open "$lastExternalPkg"（${lastExternalLabel.isEmpty ? lastExternalPkg : lastExternalLabel}）。'
          : '请先查看用户指定的应用或根据图片作答。';
      return '已拦截跳转到学习通（用户本次没有要求打开学习通，严禁把「练习/作业/答题」自动联想成学习通！）。'
          '正确做法：① 如果用户消息里附带了练习/题目截图或文字，请直接看懂图片内容作答并用 done "完整答案与解析" 汇报，不要打开任何其他 App；'
          '② 如果练习在用户的某个其他应用里，请打开用户明确指定的那个应用。$goLast';
    }
    return null;
  }

  // 3) 通用放行条件
  // 3a. 用户明确提到了这个应用
  if (isAppMentionedByUser(userText, label, pkg)) return null;

  // 3b. 目标是用户最近刚使用过的外部应用（「回到发截图那个 / 刚才那个」场景）
  if (recentExternalPkgs.contains(pkg)) return null;

  // 3c. 内建必须依赖的系统/工具组件
  if (pkg == 'com.netpen.mobile') return null;
  if (pkg == 'com.android.settings') {
    if (RegExp(r'(设置|权限|无障碍|电池|网络|wi-?fi|蓝牙|vpn|应用信息)', caseSensitive: false)
        .hasMatch(userText)) {
      return null;
    }
  }

  // 3d. 用户明确表达了泛测试/随便打开意图
  if (RegExp(r'(随便打开|任意应用|随机打开|测试打开|换个应用试试|随便找个)').hasMatch(userText)) {
    return null;
  }

  // 4) 其余未在用户指令中出现的陌生 App：拦截并给出上下文引导，防止模型乱猜乱切
  final backHint = lastExternalPkg.isNotEmpty
      ? '用户切到Lumo之前正在使用的应用是「${lastExternalLabel.isEmpty ? lastExternalPkg : lastExternalLabel}」（$lastExternalPkg），若用户说的「发截图给他那个 / 刚才那个」是指它，请执行 open "$lastExternalPkg"。'
      : '';
  return '已拦截跳转到「$label」（$pkg）：用户本次指令中没有要求打开这个应用，为防止乱切软件已阻止。'
      '请不要自作主张打开无关 App。若用户发了题目/练习截图，请直接根据图片作答并 done；若需看当前屏幕请先 shot；'
      '若用户指定了其他应用请 open 用户指定的名称。$backHint';
}

String? evaluateGlobalKey({
  required String keyName,
  required String userText,
}) {
  final k = keyName.trim().toUpperCase();
  final isHome = k == 'HOME';
  final isRecents = k == 'RECENTS' || k == 'RECENT' || k == 'OVERVIEW';
  final isShade = k == 'NOTIFICATIONS' || k == 'NOTIFICATION' || k == 'SHADE';
  if (!isHome && !isRecents && !isShade) return null;

  final text = userText.toLowerCase();
  final allowed = switch (k) {
    'HOME' => RegExp(r'(回桌面|回到桌面|主屏幕|桌面|home键|按home|返回桌面)', caseSensitive: false)
        .hasMatch(userText),
    'RECENTS' || 'RECENT' || 'OVERVIEW' =>
      RegExp(r'(最近任务|多任务|任务列表|后台卡片|后台程序|最近使用)', caseSensitive: false)
          .hasMatch(userText),
    _ => RegExp(r'(通知栏|下拉通知|状态栏|通知中心)').hasMatch(text),
  };
  if (allowed) return null;

  return '已拦截全局按键 $k：非用户明确要求时回桌面 / 打开最近任务 / 下拉通知栏会导致跳离目标应用并误点其他软件。'
      '如需关闭弹窗或返回上一级页面请用 key BACK 或点页面内返回箭头；如需查看目标应用请继续在当前应用内操作。';
}
