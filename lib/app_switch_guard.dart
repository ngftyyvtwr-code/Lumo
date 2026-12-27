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
  'wps': ['wps', 'kingsoft', 'moffice'],
  'b站': ['bilibili', '哔哩哔哩', 'bili'],
  '哔哩哔哩': ['bilibili', '哔哩哔哩', 'bili'],
  'bilibili': ['bilibili', '哔哩哔哩', 'bili'],
  '高德': ['高德', 'amap', 'autonavi'],
  '高德地图': ['高德', 'amap', 'autonavi'],
  '支付宝': ['支付宝', 'alipay'],
  '快手': ['快手', 'kuaishou'],
  '美团': ['美团', 'meituan'],
  '拼多多': ['拼多多', 'pinduoduo', 'pdd'],
  '微博': ['微博', 'weibo'],
  '知乎': ['知乎', 'zhihu'],
  '钉钉': ['钉钉', 'dingtalk'],
  '夸克': ['夸克', 'quark'],
  '爱奇艺': ['爱奇艺', 'iqiyi'],
  '腾讯视频': ['腾讯视频', 'qqlive'],
  '优酷': ['优酷', 'youku'],
  'qq音乐': ['qq音乐', 'qqmusic'],
  '酷狗音乐': ['酷狗', 'kugou'],
  '百度': ['百度', 'baidu'],
  '闲鱼': ['闲鱼', 'goofish', 'xianyu'],
  '京东': ['京东', 'jd'],
  '饿了么': ['饿了么', 'eleme'],
  '日历': ['日历', 'calendar'],
  '计算器': ['计算器', 'calculator'],
  '时钟': ['时钟', 'clock', 'deskclock'],
  '联系人': ['联系人', '通讯录', 'contacts'],
  '电话': ['电话', '拨号', 'dialer'],
  '短信': ['短信', 'messaging', 'mms'],
  '文件管理': ['文件管理', 'filemanager', 'documentsui'],
};

/// 从用户原话里提取「打开 / 启动 / 进入 XX」中的 XX（用户口头点名的应用名，用来提示模型直接去试）。
/// 例：「帮我打开一下高德」→「高德」；「打开 WPS 吧」→「WPS」；「打开学习通做作业」→「学习通」。
/// 没提打开请求、或宾语是泛称（软件/应用/文件…）时返回 null。
String? extractOpenRequestApp(String userText) {
  final text = userText.trim();
  if (text.isEmpty) return null;
  final re = RegExp(
    r'(?:打开|启动|进入|开启|开一下|点开|切到|切换到|回到|运行)\s*(?:一下|下|那个|这个)?\s*[「『“"《]?([A-Za-z0-9\u4e00-\u9fff_.\-]{2,20})',
  );
  final m = re.firstMatch(text);
  if (m == null) return null;
  var s = m.group(1) ?? '';
  // 截断后面的动作描述：「打开抖音刷视频」→「抖音」，「打开QQ音乐听歌」→「QQ音乐」
  s = s.replaceFirst(
      RegExp(r'(?:并|然后|再|帮我|帮忙|刷|搜|查|听|玩|买|继续|完成|做|看看|看一?下).*$'), '');
  // 「打开设置里的蓝牙」→「设置」；截完太短（如「我的世界」只剩「我」）就保留原样
  final cut = s.replaceFirst(RegExp(r'(?:里面|里的|里|中的|的).*$'), '');
  if (cut.length >= 2) s = cut;
  // 去掉常见语气词/泛称尾巴
  const tail = r'(?:这个|那个|一下|软件|应用|app|吧|呗|啊|呀|谢谢|给我|看看|里|里面|界面|页面|的)$';
  var prev = '';
  while (s != prev) {
    prev = s;
    s = s.replaceFirst(RegExp(tail, caseSensitive: false), '');
  }
  s = s.replaceAll(RegExp(r'[，。,.!！?？;；:：]+$'), '').trim();
  if (s.length < 2) return null;
  const stop = <String>{
    '文件', '图片', '照片', '链接', '网页', '网址', '开关', '通知', '蓝牙', 'wifi', 'wi-fi',
    '热点', '权限', '定位', '声音', '音量', '手电筒', '录音', '视频', '题目', '作业', '练习',
    '答案', '聊天', '摄像头', '麦克风', '输入法', '键盘',
    '一个', '一款', '这款', '那个', '这个', '它',
  };
  if (stop.contains(s.toLowerCase())) return null;
  return s;
}

/// label 片段是否出现在用户文本里（≥2 个汉字，或 ≥3 个字母数字）：
/// 「打开高德」匹配「高德地图」、「打开WPS」匹配「WPS Office」。
bool _labelPartMentioned(String text, String lb) {
  if (lb.length < 2) return false;
  final cjk = RegExp(r'[\u4e00-\u9fff]');
  for (var len = lb.length; len >= 2; len--) {
    for (var i = 0; i + len <= lb.length; i++) {
      final sub = lb.substring(i, i + len).trim();
      if (sub.length < 2) continue;
      if (cjk.hasMatch(sub)) {
        if (text.contains(sub)) return true;
      } else {
        final compact = sub.replaceAll(RegExp(r'[\s._\-]'), '');
        if (compact.length >= 3 && text.contains(compact)) return true;
      }
    }
  }
  return false;
}

/// 提示词用：用户文本里是否**明确点名**了某个常见 App（只认强别名，避免「设置」「音乐」「地图」这类
/// 普通词被误判）。返回该 App 的别名 key（如「学习通」），没点名返回 null。
String? detectExplicitAppMention(String userText) {
  final text = userText.toLowerCase();
  if (text.isEmpty) return null;
  const strong = <String, List<String>>{
    '学习通': ['学习通', '超星'],
    '微信': ['微信'],
    'qq': ['qq'],
    '豆包': ['豆包'],
    '欢乐斗地主': ['欢乐斗地主'],
    '斗地主': ['斗地主'],
    '淘宝': ['淘宝'],
    '抖音': ['抖音'],
    '小红书': ['小红书'],
    '网易云音乐': ['网易云音乐', '网易云'],
    '浏览器': ['浏览器'],
  };
  for (final e in strong.entries) {
    for (final a in e.value) {
      if (a == 'qq') {
        // 「qq」必须是独立词，避免命中英文单词内部
        if (RegExp(r'(?<![a-z])qq(?![a-z])').hasMatch(text)) return e.key;
      } else if (text.contains(a)) {
        return e.key;
      }
    }
  }
  return null;
}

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

  // label 片段（简称/口语）出现：如「打开高德」→「高德地图」，「打开WPS」→「WPS Office」
  if (_labelPartMentioned(text, lb)) return true;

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
    // 用户刚在学习通里 / 刚从学习通切回 Lumo（用户连续追问「作答」「继续」「为什么被拦」时
    // 原话可能只写了「作答」不再重复「学习通」）：放行切回，避免把任务卡死在 Lumo 里。
    final justUsedChaoxing = lastExternalPkg == 'com.chaoxing.mobile' ||
        recentExternalPkgs.contains('com.chaoxing.mobile');
    if (!mentionsChaoxing && !justUsedChaoxing) {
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
      '若用户明确说了「打开 XX」，请直接 open "XX"（用用户原话里的那个名字再去试，不要凭猜测换成别的 App，也不要反问用户要打开哪一个）。$backHint';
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
