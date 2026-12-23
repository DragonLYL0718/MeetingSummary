import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import 'theme.dart';

/// Only the notice needs to rebuild as the next attempt approaches.
class RetryNotice extends StatefulWidget {
  const RetryNotice({super.key, required this.reason, required this.retryAt, required this.number});
  final String reason;
  final DateTime retryAt;
  final int number;

  @override
  State<RetryNotice> createState() => _RetryNoticeState();
}

class _RetryNoticeState extends State<RetryNotice> {
  late final Timer timer;

  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = math.max(0, (widget.retryAt.difference(DateTime.now()).inMilliseconds / 1000).ceil());
    return Container(
      decoration: BoxDecoration(color: context.c.amberSoft, borderRadius: BorderRadius.circular(10)),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Wrap(spacing: 6, children: [
        Text(widget.reason, style: TStyle.body(context), maxLines: 3, overflow: TextOverflow.ellipsis),
        Text(tr('Retry {0} in {1} s', [widget.number, seconds]), style: TStyle.bodyStrong(context)),
      ]),
    );
  }
}
