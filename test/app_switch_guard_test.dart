import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/app_switch_guard.dart';

void main() {
  group('防乱跳学习通 / 乱切 App 守卫', () {    test('用户发练习截图让做题时，模型跳学习通被拦截', () {
      final r = evaluateAppJump(
        targetPkg: 'com.chaoxing.mobile',
        targetLabel: '学习通',
        userText: '帮我完成这个练习',
        recentExternalPkgs: const {'com.larus.nova'},
        lastExternalPkg: 'com.larus.nova',
        lastExternalLabel: '豆包',
        selfRequestedByUser: false,
      );
      expect(r, isNotNull);
      expect(r, contains('已拦截跳转到学习通'));
      expect(r, contains('com.larus.nova'));
    });

    test('用户明确点名学习通时放行', () {
      final r = evaluateAppJump(
        targetPkg: 'com.chaoxing.mobile',
        targetLabel: '学习通',
        userText: '打开学习通签到',
        recentExternalPkgs: const {},
        lastExternalPkg: '',
        lastExternalLabel: '',
        selfRequestedByUser: false,
      );
      expect(r, isNull);
    });

    test('用户说去发截图给他那个 App（豆包），切回豆包放行', () {
      final r = evaluateAppJump(
        targetPkg: 'com.larus.nova',
        targetLabel: '豆包',
        userText: '去发截图给他那个应用帮我完成练习',
        recentExternalPkgs: const {'com.larus.nova'},
        lastExternalPkg: 'com.larus.nova',
        lastExternalLabel: '豆包',
        selfRequestedByUser: false,
      );
      expect(r, isNull);
    });

    test('模型擅自切回随身智能体自身被拦截', () {
      final r = evaluateAppJump(
        targetPkg: 'com.pocketagent.pocket_agent',
        targetLabel: 'Lumo',
        userText: '帮我操作微信发消息',
        recentExternalPkgs: const {'com.tencent.mm'},
        lastExternalPkg: 'com.tencent.mm',
        lastExternalLabel: '微信',
        selfRequestedByUser: false,
      );
      expect(r, isNotNull);
      expect(r, contains('Lumo'));
    });

    test('模型未受指令要求擅自 open 陌生浏览器/设置被拦截', () {
      final r = evaluateAppJump(
        targetPkg: 'com.android.browser',
        targetLabel: '浏览器',
        userText: '帮我完成这个练习',
        recentExternalPkgs: const {'com.larus.nova'},
        lastExternalPkg: 'com.larus.nova',
        lastExternalLabel: '豆包',
        selfRequestedByUser: false,
      );
      expect(r, isNotNull);
      expect(r, contains('已拦截跳转到'));
    });

    test('用户提到「微信」时 open 微信放行（别名匹配）', () {
      expect(isAppMentionedByUser('发消息给张三', '微信', 'com.tencent.mm'), isFalse);
      expect(isAppMentionedByUser('去微信发消息', '微信', 'com.tencent.mm'), isTrue);
    });

    test('非用户要求时拦截 HOME / RECENTS / 通知栏，放行 BACK', () {
      expect(evaluateGlobalKey(keyName: 'HOME', userText: '帮我完成练习'), isNotNull);
      expect(evaluateGlobalKey(keyName: 'RECENTS', userText: '帮我完成练习'), isNotNull);
      expect(evaluateGlobalKey(keyName: 'BACK', userText: '帮我完成练习'), isNull);
      expect(evaluateGlobalKey(keyName: 'HOME', userText: '先回桌面再打开设置'), isNull);
    });

    test('刚从学习通切回 Lumo 后，短跟进「作答…」再切回学习通放行（不误拦）', () {
      final r = evaluateAppJump(
        targetPkg: 'com.chaoxing.mobile',
        targetLabel: '学习通',
        userText: '作答',
        recentExternalPkgs: const {'com.chaoxing.mobile'},
        lastExternalPkg: 'com.chaoxing.mobile',
        lastExternalLabel: '学习通',
        selfRequestedByUser: false,
      );
      expect(r, isNull);
    });

    test('只是在历史里用过学习通、但当前没点名且最近外部应用不是它时，仍拦截', () {
      final r = evaluateAppJump(
        targetPkg: 'com.chaoxing.mobile',
        targetLabel: '学习通',
        userText: '完成学习通的这个练习',
        recentExternalPkgs: const {'com.larus.nova'},
        lastExternalPkg: 'com.larus.nova',
        lastExternalLabel: '豆包',
        selfRequestedByUser: false,
      );
      expect(r, isNull); // 文本里明确点名了学习通 → 放行
      final r2 = evaluateAppJump(
        targetPkg: 'com.chaoxing.mobile',
        targetLabel: '学习通',
        userText: '帮我做这道题',
        recentExternalPkgs: const {'com.larus.nova'},
        lastExternalPkg: 'com.larus.nova',
        lastExternalLabel: '豆包',
        selfRequestedByUser: false,
      );
      expect(r2, isNotNull);
      expect(r2, contains('已拦截跳转到学习通'));
    });

    test('detectExplicitAppMention 只认明确点名的 App', () {
      expect(detectExplicitAppMention('打开学习通'), '学习通');
      expect(detectExplicitAppMention('完成学习通的这个练习'), '学习通');
      expect(detectExplicitAppMention('去微信发消息给老板'), '微信');
      expect(detectExplicitAppMention('玩欢乐斗地主'), '欢乐斗地主');
      expect(detectExplicitAppMention('帮我做这道题'), isNull);
      expect(detectExplicitAppMention('在设置里切换模型'), isNull);
      expect(detectExplicitAppMention(''), isNull);
    });

    test('extractOpenRequestApp 从「打开/进入 XX」里提取应用名，泛称与无关句返回 null', () {
      expect(extractOpenRequestApp('打开设置'), '设置');
      expect(extractOpenRequestApp('帮我打开一下高德地图'), '高德地图');
      expect(extractOpenRequestApp('打开WPS吧'), 'WPS');
      expect(extractOpenRequestApp('打开抖音刷视频'), '抖音');
      expect(extractOpenRequestApp('打开QQ音乐听歌'), 'QQ音乐');
      expect(extractOpenRequestApp('打开学习通做作业'), '学习通');
      expect(extractOpenRequestApp('打开设置里的蓝牙'), '设置');
      expect(extractOpenRequestApp('打开我的世界'), '我的世界');
      expect(extractOpenRequestApp('打开这个软件'), isNull);
      expect(extractOpenRequestApp('打开一个应用'), isNull);
      expect(extractOpenRequestApp('帮我做这道题'), isNull);
      expect(extractOpenRequestApp('在设置里切换模型'), isNull);
      expect(extractOpenRequestApp(''), isNull);
    });

    test('用户口语简称（高德/WPS）也能放行打开对应应用，不再误拦成「用户没要求」', () {
      String? jump(String userText, String label, String pkg) => evaluateAppJump(
            targetPkg: pkg,
            targetLabel: label,
            userText: userText,
            recentExternalPkgs: const {},
            lastExternalPkg: '',
            lastExternalLabel: '',
            selfRequestedByUser: false,
          );
      expect(jump('打开高德', '高德地图', 'com.autonavi.minimap'), isNull);
      expect(jump('打开WPS', 'WPS Office', 'cn.wps.moffice_eng'), isNull);
      expect(jump('打开B站', '哔哩哔哩', 'tv.danmaku.bili'), isNull);
      expect(jump('打开设置', '设置', 'com.android.settings'), isNull);
      // 用户没提过的应用仍拦截
      expect(jump('打开高德', 'QQ', 'com.tencent.mobileqq'), isNotNull);
      expect(jump('帮我做这道题', '高德地图', 'com.autonavi.minimap'), isNotNull);
    });
  });
}
