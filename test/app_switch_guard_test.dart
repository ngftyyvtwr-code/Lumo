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
  });
}
