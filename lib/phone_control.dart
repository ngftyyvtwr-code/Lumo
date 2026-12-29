import 'dart:convert';

import 'package:flutter/services.dart';

/// 无障碍服务状态
class PhoneControlStatus {
  /// 系统设置里是否已勾选本 App 的无障碍服务（以系统设置为唯一事实来源）
  final bool enabled;

  /// 无障碍服务当前是否已连接（真正可以执行动作）
  final bool running;

  /// 服务连接/断开序号，用于丢弃乱序的旧状态回包
  final int seq;

  /// 最近一次状态变化的时间戳（毫秒）
  final int changedAt;

  const PhoneControlStatus({
    required this.enabled,
    required this.running,
    this.seq = 0,
    this.changedAt = 0,
  });

  bool get ready => enabled && running;

  /// 系统开关已打开，但系统还没把无障碍服务绑定上来（切换瞬间/被系统回收后等待重绑）
  bool get waitingBind => enabled && !running;

  factory PhoneControlStatus.fromMap(Map? res) {
    if (res == null) return unsupported;
    return PhoneControlStatus(
      enabled: res['enabled'] == true,
      running: res['running'] == true,
      seq: (res['seq'] is num) ? (res['seq'] as num).toInt() : 0,
      changedAt: ((res['changedAt'] ?? res['connectedAt']) is num)
          ? ((res['changedAt'] ?? res['connectedAt']) as num).toInt()
          : 0,
    );
  }

  /// 仅 Android 支持
  static const unsupported = PhoneControlStatus(enabled: false, running: false);
}

/// Active phone-control work must stop as soon as accessibility is disabled or
/// the service is no longer bound. Non-phone chat work is unaffected.
bool shouldStopForAccessibilityLoss({
  required PhoneControlStatus status,
  required bool taskActive,
}) =>
    taskActive && !status.ready;

/// 启动时要检查的系统权限状态（无障碍 + 悬浮窗 + 相册 + 通知 + 电池优化白名单）
class SystemPermStatus {
  /// 当前平台是否支持检查（仅 Android）
  final bool supported;

  /// 无障碍服务是否已在系统设置里勾选
  final bool accessibility;

  /// 无障碍服务是否已连接
  final bool accessibilityRunning;

  /// 是否已获得读取相册图片的权限
  final bool photos;

  /// 是否已允许发通知
  final bool notifications;

  /// 悬浮窗权限（显示在其他应用上层）
  final bool overlay;

  /// 是否已加入电池优化白名单（允许后台运行）
  final bool battery;

  /// 是否已授予「所有文件访问权限」（MANAGE_EXTERNAL_STORAGE，AI 可读写手机存储）
  final bool allFiles;

  /// 是否已授予麦克风权限（语音输入）
  final bool microphone;

  /// 当前 APK versionCode（用于识别新装版本首次启动）
  final int versionCode;

  const SystemPermStatus({
    required this.supported,
    required this.accessibility,
    required this.accessibilityRunning,
    required this.photos,
    required this.notifications,
    this.overlay = true,
    this.battery = true,
    this.allFiles = false,
    this.microphone = false,
    this.versionCode = 0,
  });

  bool get allGranted =>
      accessibility && photos && notifications && overlay && battery;

  factory SystemPermStatus.fromMap(Map? res) {
    if (res == null) return SystemPermStatus.unsupported;
    return SystemPermStatus(
      supported: res['supported'] != false,
      accessibility: res['accessibility'] == true,
      accessibilityRunning: res['accessibilityRunning'] == true,
      photos: res['photos'] == true,
      notifications: res['notifications'] == true,
      overlay: res.containsKey('overlay') ? res['overlay'] == true : true,
      battery: res.containsKey('battery') ? res['battery'] == true : true,
      allFiles: res['allFiles'] == true,
      microphone: res['microphone'] == true,
      versionCode: (res['versionCode'] as num?)?.toInt() ?? 0,
    );
  }

  static const unsupported = SystemPermStatus(
    supported: false,
    accessibility: false,
    accessibilityRunning: false,
    photos: false,
    notifications: false,
    overlay: false,
    battery: false,
  );
}

/// 与 Android 端 PocketAccessibilityService 通信（MethodChannel: pocket_agent/accessibility）
class PhoneControl {
  static const MethodChannel _ch = MethodChannel('pocket_agent/accessibility');

  /// 启动时检查系统权限：无障碍、悬浮窗、相册、通知、电池优化白名单
  static final Future<String> versionName = _readVersion();

  static Future<String> _readVersion() async {
    try {
      return await _ch.invokeMethod<String>('appVersionName') ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<SystemPermStatus> permissionStatus() async {
    try {
      final res = await _ch.invokeMethod<Map>('permissionStatus');
      return SystemPermStatus.fromMap(res);
    } catch (_) {
      return SystemPermStatus.unsupported;
    }
  }

  static Future<SystemPermStatus> _statusMethod(String method) async {
    try {
      final res = await _ch.invokeMethod<Map>(method);
      final cur = SystemPermStatus.fromMap(res);
      return cur.supported ? cur : await permissionStatus();
    } catch (_) {
      return permissionStatus();
    }
  }

  /// 一次批量申请缺失的通知 + 相册运行时权限（系统连续弹授权框）
  static Future<SystemPermStatus> requestAllRuntimePermissions() =>
      _statusMethod('requestAllRuntimePermissions');

  /// 跳系统悬浮窗权限页，返回或授权后自动回传最新权限状态
  static Future<SystemPermStatus> requestOverlayPermissionAwait() =>
      _statusMethod('requestOverlayPermissionAwait');

  /// 弹系统「允许后台运行」电池优化白名单确认框
  static Future<SystemPermStatus> requestBatteryOptimization() =>
      _statusMethod('requestBatteryOptimization');

  /// 跳系统无障碍设置页，开启或返回后自动回传最新权限状态
  static Future<SystemPermStatus> openAccessibilitySettingsAwait() =>
      _statusMethod('openAccessibilitySettingsAwait');

  /// 跳本应用系统详情设置页（用于被拒权限或「允许受限设置」），返回后回传最新状态
  static Future<SystemPermStatus> openAppDetailsSettings() =>
      _statusMethod('openAppDetailsSettings');

  /// 跳「所有文件访问权限」系统页，授权或返回后自动回传最新权限状态
  static Future<SystemPermStatus> requestAllFilesAccessAwait() =>
      _statusMethod('requestAllFilesAccessAwait');

  /// 申请麦克风运行时权限（语音输入），返回最新权限状态
  static Future<SystemPermStatus> requestMicPermission() =>
      _statusMethod('requestMicPermission');

  static Future<bool> hasSpeechActivity() async {
    try {
      return await _ch.invokeMethod<bool>('hasSpeechActivity') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Starts the system's visible speech recognition activity after consent and
  /// runtime mic permission. Returns a status map without retaining audio.
  static Future<Map<String, dynamic>> recognizeSpeech() async {
    try {
      return await _ch.invokeMapMethod<String, dynamic>('recognizeSpeech') ??
          const {'status': 'cancelled'};
    } on PlatformException catch (e) {
      return {'status': 'error', 'error': e.message ?? e.code};
    } catch (e) {
      return {'status': 'error', 'error': e.toString()};
    }
  }

  /// 应用预解析（不启动应用）：精确匹配包名与 label，歧义时返回 ambiguous 候选
  static Future<Map<String, dynamic>> resolveApp(String app,
      {bool allowSelf = false}) async {
    try {
      final raw = await _ch.invokeMethod<String>('resolveApp', {
        'app': app,
        'allowSelf': allowSelf,
      });
      if (raw != null && raw.isNotEmpty) {
        final d = jsonDecode(raw);
        if (d is Map) return Map<String, dynamic>.from(d);
      }
    } catch (_) {}
    return {'ok': false};
  }

  /// 查询当前前台包名与用户最近使用的外部应用列表
  static Future<Map<String, dynamic>> foregroundAppInfo() async {
    try {
      final raw = await _ch.invokeMethod<String>('foregroundApp');
      if (raw != null && raw.isNotEmpty) {
        final d = jsonDecode(raw);
        if (d is Map) return Map<String, dynamic>.from(d);
      }
    } catch (_) {}
    return const {'ok': false};
  }

  /// 启动请求只发一次。只信当前活动窗口，不用最近打开记录推断。
  static Future<Map<String, dynamic>> openVerified(String app,
      {bool Function()? stopped, int attempts = 12}) async {
    final raw = await call('openApp', {'app': app});
    final Map<String, dynamic> result;
    try {
      result = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return {'ok': false, 'error': raw};
    }
    if (result['ok'] != true) return result;
    final target = result['package'];
    var current = '';
    var hits = 0;
    for (var i = 0; i < attempts; i++) {
      if (stopped?.call() == true) break;
      await Future<void>.delayed(const Duration(milliseconds: 150));
      if (stopped?.call() == true) break;
      final info = await foregroundAppInfo()
          .timeout(const Duration(milliseconds: 350), onTimeout: () => {});
      current = (info['current'] ?? '').toString();
      hits = current.isNotEmpty && current == target ? hits + 1 : 0;
      if (hits >= 2) {
        return {...result, 'verified': true, 'current': current};
      }
    }
    return {
      ...result,
      'ok': false,
      'verified': false,
      'current': current,
      'dispatched': true,
      'error': '已请求启动，但未确认目标应用在前台。请先检查当前页面和弹窗，不要重复启动。'
    };
  }

  /// 本机 OCR（ML Kit 中文 + 拉丁，离线可用）：识别截图/附图里的文字，
  /// 返回 JSON `{ok, text, lines:[{t,x,y}], chars}`，不依赖无障碍服务。
  /// 用于给不支持图片输入的纯文本模型（如 deepseek-flash）提供「截图文字回执」。
  static Future<String> ocrImage(String path) =>
      call('ocr', {'path': path}).timeout(
        const Duration(seconds: 12),
        onTimeout: () => jsonEncode({'ok': false, 'error': '本机文字识别超时（12秒无回调）'}),
      );

  /// 弹出系统的相册读取授权框，返回是否已授权
  static Future<bool> requestPhotos() async {
    try {
      final ok = await _ch.invokeMethod<bool>('requestPhotos');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 弹出系统的通知授权框（Android 13+ 的 POST_NOTIFICATIONS），返回是否已授权
  static Future<bool> requestNotifications() async {
    try {
      final ok = await _ch.invokeMethod<bool>('requestNotifications');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 发一条本地通知。返回是否成功发出（没给通知权限时返回 false）
  static Future<bool> notify(String title, String body, {int id = 1001}) async {
    try {
      final ok = await _ch.invokeMethod<bool>('notify', {
        'title': title,
        'body': body,
        'id': id,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 清掉本 App 已发出的所有通知（回到 App 时用）
  static Future<void> cancelNotifications() async {
    try {
      await _ch.invokeMethod('cancelAll');
    } catch (_) {
      // 忽略：非 Android 平台没有通知通道
    }
  }

  /// Revoke this package's own service only. Re-enabling stays in Android settings.
  static Future<bool> disableOwnAccessibility() async {
    try {
      if (await _ch.invokeMethod<bool>('disableOwnAccessibility') != true)
        return false;
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final raw = await _ch.invokeMethod<Map>('status');
        if (raw?['enabled'] == false && raw?['running'] == false) return true;
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  static Future<PhoneControlStatus> status() async {
    try {
      final res = await _ch.invokeMethod<Map>('status');
      return PhoneControlStatus.fromMap(res);
    } catch (_) {
      return PhoneControlStatus.unsupported;
    }
  }

  static final List<void Function(PhoneControlStatus)> _accessibilityListeners =
      <void Function(PhoneControlStatus)>[];

  /// 监听系统无障碍开关/服务绑定的实时变化（原生 onServiceConnected / onUnbind 主动推送）。
  static void addAccessibilityListener(void Function(PhoneControlStatus) cb) {
    _ensureControlDispatcher();
    if (!_accessibilityListeners.contains(cb)) _accessibilityListeners.add(cb);
  }

  static void removeAccessibilityListener(
      void Function(PhoneControlStatus) cb) {
    _accessibilityListeners.remove(cb);
  }

  /// 打开系统无障碍设置页
  static Future<bool> openSettings() async {
    try {
      final ok = await _ch.invokeMethod<bool>('openSettings');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 智能体最近一次向原生下发屏幕触摸类动作的时刻（用于「没点停止却自动停了」的防自杀时间窗判定）
  static DateTime? lastAgentTouchAt;

  static const Set<String> _touchMethods = <String>{
    'tap',
    'tapAt',
    'press',
    'tapText',
    'swipe',
    'scroll',
    'inputText',
    'type',
    'key',
    'keyEvent',
    'openApp',
    'open',
  };

  /// 调用具体能力，统一返回 JSON 字符串（ok / error）
  static Future<String> call(String method,
      [Map<String, dynamic>? args]) async {
    if (_touchMethods.contains(method)) {
      lastAgentTouchAt = DateTime.now();
    }
    try {
      final res = await _ch.invokeMethod<String>(method, args);
      if (res == null || res.isEmpty) {
        return jsonEncode({'ok': false, 'error': '无障碍服务没有返回结果'});
      }
      return res;
    } on MissingPluginException {
      return jsonEncode({'ok': false, 'error': '当前平台不支持手机屏幕操作（仅 Android）'});
    } on PlatformException catch (e) {
      return jsonEncode({
        'ok': false,
        'error': e.message ?? '无障碍服务不可用（${e.code}）',
      });
    } catch (e) {
      return jsonEncode({'ok': false, 'error': '$e'});
    }
  }

  // ---------- Keystore 加解密（原生直接返回值） ----------

  static Future<String?> encryptSecret(String text) async {
    try {
      return await _ch.invokeMethod<String>('encryptSecret', {'text': text});
    } catch (_) {
      return null;
    }
  }

  static Future<String?> decryptSecret(String blob) async {
    try {
      return await _ch.invokeMethod<String>('decryptSecret', {'text': blob});
    } catch (_) {
      return null;
    }
  }

  // ---------- 普通工具安全目标探测 ----------

  static Future<Map<String, dynamic>?> targetInfo(
      {double? x, double? y}) async {
    try {
      final raw = await call('targetInfo', {'x': x, 'y': y});
      final m = jsonDecode(raw);
      if (m is Map && m['ok'] == true) return Map<String, dynamic>.from(m);
    } catch (_) {
      // 降级返回 null
    }
    return null;
  }

  // ---------- 悬浮窗 / 前台服务 / 可交互审批通知 ----------

  static Future<bool> overlayPermission() async {
    try {
      final r = await _ch.invokeMethod<bool>('overlayPermission');
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> requestOverlayPermission() async {
    try {
      final r = await _ch.invokeMethod<bool>('requestOverlayPermission');
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> startTaskService({
    required String token,
    required String text,
    bool overlay = true,
    bool miniWindow = false,
  }) async {
    try {
      final r = await _ch.invokeMethod<bool>('startTaskService', {
        'token': token,
        'text': text,
        'overlay': overlay,
        'miniWindow': miniWindow,
      });
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setTaskMiniWindowEnabled(bool enabled) async {
    try {
      final r = await _ch.invokeMethod<bool>('setTaskMiniWindowEnabled', {
        'enabled': enabled,
      });
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> updateTaskService(
    String text, {
    bool paused = false,
    bool overlay = true,
  }) async {
    try {
      await _ch.invokeMethod('updateTaskService', {
        'text': text,
        'paused': paused,
        'overlay': overlay,
      });
    } catch (_) {
      // 忽略
    }
  }

  static Future<void> setPausedNative(bool paused) async {
    try {
      await _ch.invokeMethod('setPaused', {'paused': paused});
    } catch (_) {}
  }

  static Future<bool> showTaskOverlay(String text,
      {bool paused = false, String token = ''}) async {
    try {
      final r = await _ch.invokeMethod<bool>('showTaskOverlay', {
        'token': token,
        'text': text,
        'paused': paused,
      });
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> hideTaskOverlay() async {
    try {
      await _ch.invokeMethod('hideTaskOverlay');
    } catch (_) {
      // 忽略
    }
  }

  /// 更新灵动岛详情（不强制改变用户手动收起状态，allowShow=false 不主动重开悬浮窗）
  static Future<void> updateTaskOverlay(
    String text, {
    bool paused = false,
    String? detail,
  }) async {
    try {
      await _ch.invokeMethod('updateTaskOverlay', {
        'text': text,
        'paused': paused,
        if (detail != null) 'detail': detail,
      });
    } catch (_) {}
  }

  /// 向系统提交结果通知
  static Future<void> showIslandResult({
    required String text,
    String phase = 'done',
    String? title,
  }) async {
    try {
      await _ch.invokeMethod('showIslandResult', {
        'text': text,
        'phase': phase,
        if (title != null) 'title': title,
      });
    } catch (_) {}
  }

  /// 预览灵动岛效果：mode = auto（运行态展开）| compact（小药丸）| result（完成结果卡）
  static Future<bool> previewIsland({String mode = 'auto'}) async {
    try {
      final r = await _ch.invokeMethod<bool>('previewIsland', {'mode': mode});
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 查询小米 HyperOS 原生超级岛 / 焦点通知状态
  static Future<Map<String, dynamic>> hyperIslandStatus() async {
    try {
      final m =
          await _ch.invokeMethod<Map<dynamic, dynamic>>('hyperIslandStatus');
      return m == null ? <String, dynamic>{} : Map<String, dynamic>.from(m);
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// 开关小米系统超级岛
  static Future<void> setNativeIslandEnabled(bool enabled) async {
    try {
      await _ch.invokeMethod('setNativeIslandEnabled', {'enabled': enabled});
    } catch (_) {}
  }

  /// 强制发送一次原生超级岛测试通知，返回系统协议与焦点权限状态
  static Future<Map<String, dynamic>> previewHyperIsland(
      {String mode = 'auto'}) async {
    try {
      final m = await _ch.invokeMethod<Map<dynamic, dynamic>>(
          'previewHyperIsland', {'mode': mode});
      return m == null ? <String, dynamic>{} : Map<String, dynamic>.from(m);
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// 跳转本应用的系统通知设置页（小米澎湃OS 在这里开启「焦点通知/超级岛」开关）
  static Future<bool> openAppNotificationSettings() async {
    try {
      final r = await _ch.invokeMethod<bool>('openAppNotificationSettings');
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopTaskService({bool keepOverlay = false}) async {
    try {
      await _ch.invokeMethod('stopTaskService', {'keepOverlay': keepOverlay});
    } catch (_) {
      // 忽略
    }
  }

  static Future<bool> notifyApproval({
    required String approvalId,
    required String title,
    required String body,
    required String token,
  }) async {
    try {
      final r = await _ch.invokeMethod<bool>('notifyApproval', {
        'approvalId': approvalId,
        'title': title,
        'body': body,
        'token': token,
      });
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> cancelApprovalNotify(String approvalId) async {
    try {
      await _ch
          .invokeMethod('cancelApprovalNotify', {'approvalId': approvalId});
    } catch (_) {
      // 忽略
    }
  }

  static final List<void Function(Map<String, dynamic>)> _controlListeners =
      <void Function(Map<String, dynamic>)>[];
  static bool _controlDispatcherInstalled = false;

  static void _ensureControlDispatcher() {
    if (_controlDispatcherInstalled) return;
    _controlDispatcherInstalled = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'onControlEvent' && call.arguments is Map) {
        final m = Map<String, dynamic>.from(call.arguments as Map);
        for (final cb in List<void Function(Map<String, dynamic>)>.from(
            _controlListeners)) {
          try {
            cb(m);
          } catch (_) {
            // A stale or faulty page listener must not block sibling listeners.
          }
        }
      } else if (call.method == 'onAccessibilityState' &&
          call.arguments is Map) {
        final s = PhoneControlStatus.fromMap(
            Map<String, dynamic>.from(call.arguments as Map));
        for (final cb in List<void Function(PhoneControlStatus)>.from(
            _accessibilityListeners)) {
          try {
            cb(s);
          } catch (_) {}
        }
      }
      return null;
    });
  }

  /// 注册控制事件监听（悬浮胶囊停止/暂停、通知栏允许/拒绝、通知暂停）。
  /// 页面销毁时务必调用 removeControlListener 移除自身回调，不要清空整个 MethodChannel 处理器：
  /// Flutter 替换 ChatPage 时旧 State.dispose 晚于新 State.initState 执行，单槽位回调会被旧页面误清。
  static void addControlListener(void Function(Map<String, dynamic>) cb) {
    _ensureControlDispatcher();
    if (!_controlListeners.contains(cb)) _controlListeners.add(cb);
  }

  static void removeControlListener(void Function(Map<String, dynamic>) cb) {
    _controlListeners.remove(cb);
  }

  /// 兼容旧调用：整体替换所有监听；页面级生命周期请用 addControlListener/removeControlListener。
  static void setControlEventHandler(
      void Function(Map<String, dynamic>)? handler) {
    _controlListeners.clear();
    if (handler != null) addControlListener(handler);
  }
}
