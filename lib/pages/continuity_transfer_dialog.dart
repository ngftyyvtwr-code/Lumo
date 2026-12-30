import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../continuity_lan.dart';

/// Keeps the receiving socket or search tied to a user-visible dialog.
Future<T?> runNearbyTransfer<T>(
  BuildContext context, {
  required ContinuityLan lan,
  required bool receiving,
  required Future<T> Function() start,
  VoidCallback? onManual,
}) async {
  try {
    return await showDialog<T>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _Progress<T>(
          lan: lan, receiving: receiving, start: start, onManual: onManual),
    );
  } finally {
    await lan.close();
  }
}

class _Progress<T> extends StatefulWidget {
  final ContinuityLan lan;
  final bool receiving;
  final Future<T> Function() start;
  final VoidCallback? onManual;
  const _Progress(
      {required this.lan,
      required this.receiving,
      required this.start,
      this.onManual});

  @override
  State<_Progress<T>> createState() => _ProgressState<T>();
}

class _ProgressState<T> extends State<_Progress<T>>
    with WidgetsBindingObserver {
  String? _failure;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      final value = await widget.start();
      _finish(value);
    } catch (error) {
      if (!mounted || _done) return;
      setState(() {
        _failure = switch (error) {
          TimeoutException() => '未能在时限内收到完整回复。请让两台设备保持亮屏，重新开启接收。',
          FormatException() => '未能验证配对信息或检查点。请核对两台设备的时间和配对状态。',
          _ => '两台设备未能完成直连。请连接同一 Wi-Fi，并确认设备之间可以互相访问。',
        };
      });
    }
  }

  void _finish([T? value]) {
    if (_done || !mounted) return;
    _done = true;
    unawaited(widget.lan.close());
    if (ModalRoute.of(context)?.isCurrent == true)
      Navigator.of(context).pop(value);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _finish();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(widget.lan.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final peer = widget.lan.peerId;
    final label = peer.substring(peer.length - 6);
    final failure = _failure;
    return AlertDialog(
      scrollable: true,
      title: Text(failure != null
          ? '未能完成传输'
          : widget.receiving
              ? '等待设备 $label 发送'
              : '正在寻找设备 $label'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        if (failure == null) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 16)
        ],
        Text(failure ??
            (widget.receiving
                ? '请在另一台设备打开检查点，选择通过 Wi-Fi 发送。接收窗口最多开放 60 秒，离开页面即停止。'
                : '请确认两台设备连接同一 Wi-Fi，并在对方的可信设备列表点“接收检查点”。')),
      ]),
      actions: [
        TextButton(
            onPressed: () => _finish(),
            child: Text(failure != null ? '关闭' : '取消')),
        if (failure != null && widget.onManual != null)
          FilledButton(
            onPressed: () {
              if (_done || ModalRoute.of(context)?.isCurrent != true) return;
              widget.onManual!();
              _finish();
            },
            child: Text(widget.receiving ? '改用手动导入' : '改为复制密文'),
          ),
      ],
    );
  }
}
