import 'dart:collection';

/// Process-local metadata. Never store supplied batch IDs, arguments or output.
class ActionRecord {
  final int batch, step, ms;
  final DateTime time;
  final String action, code;
  ActionRecord(this.batch, this.step, this.ms, String verb, String result)
      : time = DateTime.now(),
        action = known.contains(verb) ? verb : 'other',
        code = result == 'authorized'
            ? '已授权'
            : RegExp(r'^E[0-9]{2}$').hasMatch(result)
                ? result
                : 'unknown';
  static const known = {
    'tap',
    'press',
    'swipe',
    'scroll',
    'type',
    'key',
    'open',
    'shot',
    'screenshot',
    'remember',
    'skill',
    'call',
    'wait',
    'noop',
    'done',
    'ask',
    'ddz',
    'tool'
  };
  String get label => '任务 $batch · 第 $step 步 · $action · $code · $ms ms';
}

class ActionHistory {
  final _records = ListQueue<ActionRecord>();
  int _sequence = 0;
  int nextBatch() => ++_sequence;
  List<ActionRecord> get records => _records.toList(growable: false);
  void clear() => _records.clear();
  void add(ActionRecord record) {
    _records.addFirst(record);
    if (_records.length > 200) _records.removeLast();
  }
}

final actionHistory = ActionHistory();
