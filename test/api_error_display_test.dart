import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/error_display.dart';

void main() {
  test('nested object response message is not exposed', () {
    final error = ApiException.fromHttp(400, jsonEncode({
      'error': {'message': {'debug': 'dummy-private-field'}}
    }));
    expect(error.message, isNot(contains('dummy-private-field')));
    expect(error.statusCode, 400);
  });
  test('top-level object response message is not exposed', () {
    final error = ApiException.fromHttp(422, jsonEncode({
      'message': {'detail': 'dummy-private-field'}
    }));
    expect(error.message, isNot(contains('dummy-private-field')));
    expect(error.statusCode, 422);
  });
  test('list response message is not exposed', () {
    final error = ApiException.fromHttp(400, jsonEncode({
      'error': {'message': ['dummy-private-field']}
    }));
    expect(error.message, isNot(contains('dummy-private-field')));
  });
  test('numeric response message is not displayed as a description', () {
    final error = ApiException.fromHttp(422, '{"message":123456789}');
    expect(error.message, isNot(contains('123456789')));
  });
  test('valid nested diagnostic string remains visible', () {
    expect(ApiException.fromHttp(400,
      '{"error":{"message":"Invalid model name"}}').message,
      contains('Invalid model name'));
  });
  test('valid top-level diagnostic takes precedence over malformed nested data', () {
    final error = ApiException.fromHttp(400, jsonEncode({
      'error': {'message': {'debug': 'dummy-private-field'}},
      'message': 'Invalid model name'
    }));
    expect(error.message, isNot(contains('dummy-private-field')));
    expect(error.message, contains('Invalid model name'));
  });
}
