import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/ocr_receipt.dart';

void main() {
  group('纯文本模型的 OCR 文字回执', () {
    test('全屏截图：逐行给出文字与行中心坐标，并提示可直接 tap', () {
      final raw = jsonEncode({
        'ok': true,
        'text': '听力\n1. 选择题',
        'lines': [
          {'t': '听力', 'x': 540, 'y': 120},
          {'t': '1. 选择题', 'x': 300, 'y': 460},
        ],
        'chars': 10,
        'truncated': false,
      });
      final out = formatOcrReceipt(raw);
      expect(out, contains('〔本机 OCR 文字（2 行'));
      expect(out, contains('可直接 tap (x,y)'));
      expect(out, contains('1. (540,120) 听力'));
      expect(out, contains('2. (300,460) 1. 选择题'));
      expect(ocrHasText(raw), isTrue);
    });

    test('裁剪截图：坐标加上裁剪偏移 (x,y)，说明换算关系', () {
      final raw = jsonEncode({
        'ok': true,
        'lines': [
          {'t': '出牌', 'x': 120, 'y': 80},
        ],
      });
      final out = formatOcrReceipt(raw, ox: 0, oy: 500);
      expect(out, contains('已加裁剪偏移 (0,500)'));
      expect(out, contains('1. (120,580) 出牌'));
    });

    test('识别不到文字：明确告知而不是空串', () {
      final raw = jsonEncode({'ok': true, 'lines': [], 'text': ''});
      final out = formatOcrReceipt(raw);
      expect(out, contains('OCR 未识别到文字'));
      expect(ocrHasText(raw), isFalse);
    });

    test('OCR 失败 / 非法 JSON：给出可读的不可用提示，不抛异常', () {
      expect(formatOcrReceipt(jsonEncode({'ok': false, 'error': '图片不存在'})),
          contains('〔OCR 不可用〕图片不存在'));
      expect(formatOcrReceipt('not json'), contains('〔OCR 不可用〕'));
      expect(ocrHasText('not json'), isFalse);
    });

    test('结构化 OCR 错误不直接展示其内部字段', () {
      final out = formatOcrReceipt(jsonEncode({
        'ok': false,
        'error': {'message': 'synthetic-internal-detail'},
      }));

      expect(out, contains('〔OCR 不可用〕本机文字识别不可用'));
      expect(out, isNot(contains('synthetic-internal-detail')));
    });

    test('截断标记会写进回执；空行/脏数据被跳过', () {
      final raw = jsonEncode({
        'ok': true,
        'lines': [
          {'t': '  ', 'x': 1, 'y': 1},
          {'t': '第一行', 'x': 10, 'y': 20},
          'garbage',
        ],
        'truncated': true,
      });
      final out = formatOcrReceipt(raw);
      expect(out, contains('（1 行'));
      expect(out, contains('已截断'));
      expect(out, contains('1. (10,20) 第一行'));
    });
  });
}
