import 'package:flutter/material.dart';

import 'app_card.dart';

/// 高危操作共用的执行阶段。
///
/// 六个功能页原来各自定义 `_Step` / `TicketStep` / `MusicRiskStep`，值完全一样
/// （功能票用 `chargeTicket` 表示「发包」，语义上就是 [upload]）。
enum RiskStep { idle, fetchData, upload, logout, complete, failed }

/// 执行进度卡：按顺序展示各阶段，前/当前/后三种状态。
///
/// 说明文字 [message] 用错误色高亮；[error] 用于额外展示底层异常文本。
class StepProgressCard extends StatelessWidget {
  final RiskStep step;
  final String message;
  final String? error;

  /// 要展示的 (阶段, 文案) 列表，按执行顺序给出。不含 [RiskStep.idle] / [RiskStep.failed]。
  final List<(RiskStep, String)> steps;

  /// [step] 为 [RiskStep.failed] 时，红叉打在哪一行。
  ///
  /// 缺省（`null`）保持旧渲染：不额外标红叉，进度按「发包阶段」回退。页面上有
  /// 更早的校验阶段时（功能票的会话校验），传 `riskLastStage` 让红叉落在真正
  /// 失败的那一步。
  final RiskStep? failedStage;

  const StepProgressCard({
    super.key,
    required this.step,
    required this.steps,
    this.message = '',
    this.error,
    this.failedStage,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isFailed = step == RiskStep.failed;
    final isDone = step == RiskStep.complete;

    return AppCard(
      borderColor: isFailed
          ? theme.colorScheme.error.withValues(alpha: 0.5)
          : isDone
              ? Colors.green.withValues(alpha: 0.5)
              : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (stage, label) in steps) _row(theme, stage, label),
          if (message.isNotEmpty) ...[
            const SizedBox(height: 12),
            _banner(
              theme,
              message,
              background: isFailed
                  ? theme.colorScheme.errorContainer
                  : isDone
                      ? Colors.green.withValues(alpha: 0.1)
                      : theme.colorScheme.surfaceContainerHighest,
              foreground: isFailed
                  ? theme.colorScheme.onErrorContainer
                  : theme.colorScheme.onSurface,
            ),
          ],
          if (error != null) ...[
            const SizedBox(height: 12),
            _banner(
              theme,
              error!,
              background: theme.colorScheme.errorContainer,
              foreground: theme.colorScheme.onErrorContainer,
            ),
          ],
        ],
      ),
    );
  }

  Widget _banner(
    ThemeData theme,
    String text, {
    required Color background,
    required Color foreground,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          fontFamily: 'monospace',
          color: foreground,
        ),
      ),
    );
  }

  Widget _row(ThemeData theme, RiskStep stage, String label) {
    // failed 时默认只回退到发包阶段（那是最常见的失败点）；页面上有更早的
    // 校验阶段时由 [failedStage] 指定，让进度条停在真正挂掉的那一行。
    final current =
        step == RiskStep.failed ? (failedStage ?? RiskStep.upload) : step;
    const order = [
      RiskStep.fetchData,
      RiskStep.upload,
      RiskStep.logout,
      RiskStep.complete,
    ];
    // 只有页面明确给了 [failedStage] 才画红叉；没给时保持旧渲染（不打叉），
    // 免得六个页面的进度卡外观在本次改动里一起变。
    final failed =
        step == RiskStep.failed && failedStage != null && stage == failedStage;
    // `current` 已经是失败落点，排在它后面的阶段自然不会被算成「已完成」。
    final done = order.indexOf(current) > order.indexOf(stage);
    final active = step == stage;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(
            failed
                ? Icons.error
                : done
                    ? Icons.check_circle
                    : active
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
            size: 18,
            color: failed
                ? theme.colorScheme.error
                : done
                    ? Colors.green
                    : active
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(label, style: theme.textTheme.bodySmall)),
        ],
      ),
    );
  }
}
