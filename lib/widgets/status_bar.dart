import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../simulation_engine.dart';
import 'motion.dart';

/// One compact status row. Dumb widget: all state comes from props.
class StatusBar extends StatelessWidget {
  const StatusBar({
    super.key,
    required this.status,
    this.agentName,
    this.seconds = 0,
    this.retryAttempt = 0,
    this.detail,
    this.totalSeconds = 0,
  });

  final EngineStatus status;
  final String? agentName;
  final int seconds;
  final int retryAttempt;
  final String? detail;

  /// Length of the countdown [seconds] counts down from, for the progress
  /// bar. Zero hides the bar.
  final int totalSeconds;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final agent = agentName ?? 'Agent';
    final String text;
    var busy = false;
    switch (status) {
      case EngineStatus.waiting:
        text = 'Next: $agent in ${seconds}s';
      case EngineStatus.calling:
        text = '$agent is thinking...';
        busy = true;
      case EngineStatus.retrying:
        text =
            '${detail ?? 'Retrying'} - retry in ${seconds}s (attempt $retryAttempt)';
        busy = true;
      case EngineStatus.paused:
        text = 'Paused';
      case EngineStatus.idle:
        text = 'Stopped';
    }
    final retrying = status == EngineStatus.retrying;
    final progress =
        totalSeconds > 0 ? (seconds / totalSeconds).clamp(0.0, 1.0) : null;

    Widget row = Row(
      children: [
        if (busy)
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        else
          Icon(
            switch (status) {
              EngineStatus.idle => Icons.stop_circle_outlined,
              EngineStatus.paused => Icons.pause_circle_outline,
              _ => Icons.schedule,
            },
            size: 16,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        const SizedBox(width: 8),
        Expanded(
          child: AnimatedSwitcher(
            duration: motionDuration(context, const Duration(milliseconds: 200)),
            child: Text(
              text,
              key: ValueKey<String>(text),
              style: theme.textTheme.bodySmall,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
    );

    // Entering retry: one finite pop, keyed so each attempt runs it once.
    if (retrying) {
      row = TweenAnimationBuilder<double>(
        key: ValueKey<int>(retryAttempt),
        tween: Tween<double>(begin: 0, end: 1),
        duration: motionDuration(context, const Duration(milliseconds: 400)),
        curve: Curves.easeOutCubic,
        builder: (context, t, child) => Transform.scale(
          scale: 1 + 0.02 * math.sin(math.pi * t),
          child: child,
        ),
        child: row,
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            row,
            if (progress != null) ...[
              const SizedBox(height: 6),
              TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0, end: progress),
                duration:
                    motionDuration(context, const Duration(milliseconds: 900)),
                curve: Curves.linear,
                builder: (context, value, _) => ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: value,
                    minHeight: 3,
                    backgroundColor: theme.colorScheme.surfaceContainerHighest,
                    color: retrying
                        ? theme.colorScheme.error
                        : theme.colorScheme.primary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
