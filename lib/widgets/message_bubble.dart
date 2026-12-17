import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../models.dart';
import '../theme.dart';
import 'motion.dart';

/// True when the first strong character of [text] is right-to-left.
///
/// Covers Hebrew, Arabic, Persian and related scripts; digits, punctuation,
/// whitespace and symbols are neutral and skipped.
bool isRtlText(String text) {
  for (final rune in text.runes) {
    if (_isNeutralRune(rune)) continue;
    if (_isRtlRune(rune)) return true;
    if (_isLtrRune(rune)) return false;
  }
  return false;
}

/// Characters without a direction of their own: whitespace, digits,
/// punctuation, marks, symbols and emoji.
bool _isNeutralRune(int rune) =>
    rune <= 0x40 || // controls, whitespace, digits, ASCII punctuation
    (rune >= 0x5B && rune <= 0x60) ||
    (rune >= 0x7B && rune <= 0xBF) || // ASCII punctuation tail, NBSP, symbols
    (rune >= 0x2000 && rune <= 0x206F) || // punctuation, spaces, bidi marks
    (rune >= 0x20A0 && rune <= 0x20CF) || // currency
    (rune >= 0x3000 && rune <= 0x303F) || // CJK punctuation
    (rune >= 0x0600 && rune <= 0x0605) || // Arabic number signs
    (rune >= 0x060C && rune <= 0x061F) || // Arabic punctuation and marks
    (rune >= 0x0660 && rune <= 0x0669) || // Arabic-Indic digits
    (rune >= 0x06F0 && rune <= 0x06F9) || // Extended Arabic-Indic digits
    (rune >= 0x1F000 && rune <= 0x1FAFF) || // emoji and symbols
    rune == 0xFEFF;

bool _isRtlRune(int rune) =>
    (rune >= 0x0590 && rune <= 0x08FF) || // Hebrew, Arabic, Syriac, Thaana, NKo
    (rune >= 0xFB1D && rune <= 0xFDFF) || // Hebrew/Arabic presentation forms A
    (rune >= 0xFE70 && rune <= 0xFEFF) || // Arabic presentation forms B
    (rune >= 0x10800 && rune <= 0x10FFF) || // supplementary RTL scripts
    (rune >= 0x1E800 && rune <= 0x1EFFF); // Mende Kikakui, Adlam

/// Strong left-to-right letters of the common LTR scripts. Anything outside
/// these ranges (digits, punctuation, whitespace, emoji) is neutral.
bool _isLtrRune(int rune) =>
    (rune >= 0x0041 && rune <= 0x005A) || // Latin
    (rune >= 0x0061 && rune <= 0x007A) ||
    (rune >= 0x00C0 && rune <= 0x02AF) || // Latin extended, IPA
    (rune >= 0x0370 && rune <= 0x058F) || // Greek, Cyrillic, Armenian
    (rune >= 0x0900 && rune <= 0x1FFF) || // Indic, SE Asian, Georgian, Ethiopic
    (rune >= 0x2C00 && rune <= 0x2DFF) || // Coptic, Georgian, Tifinagh
    (rune >= 0x3040 && rune <= 0x30FF) || // Kana
    (rune >= 0x3400 && rune <= 0xA4CF) || // CJK, Yi
    (rune >= 0xA640 && rune <= 0xA7FF) || // Cyrillic/Latin extended
    (rune >= 0xAC00 && rune <= 0xD7AF) || // Hangul
    (rune >= 0xF900 && rune <= 0xFAFF) || // CJK compatibility
    (rune >= 0xFF21 && rune <= 0xFF3A) || // fullwidth Latin
    (rune >= 0xFF41 && rune <= 0xFF5A) ||
    (rune >= 0xFF66 && rune <= 0xFF9D); // halfwidth kana

/// Chat bubble: a 16px radius except the 4px corner nearest the speaker
/// side, mirrored for RTL text.
BorderRadius _bubbleRadius({required bool outgoing, required bool rtl}) {
  const round = Radius.circular(16);
  const tight = Radius.circular(4);
  final tightOnRight = rtl ? !outgoing : outgoing;
  return BorderRadius.only(
    topLeft: round,
    topRight: round,
    bottomLeft: tightOnRight ? round : tight,
    bottomRight: tightOnRight ? tight : round,
  );
}

class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.accent,
    this.animate = true,
  });

  final ChatMessage message;
  final Color accent;

  /// Runs the one-shot entrance animation. Older bubbles pass false so
  /// scrolling them back into view does not replay it.
  final bool animate;

  @override
  Widget build(BuildContext context) {
    if (message.isError) {
      return RepaintBoundary(child: _ErrorLine(message: message));
    }
    if (message.isSteer) {
      return RepaintBoundary(child: _SteerBubble(message: message));
    }

    final theme = Theme.of(context);
    final name = message.agentName ?? 'System';
    final trimmed = name.trim();
    final initial = trimmed.isEmpty ? '?' : trimmed[0].toUpperCase();
    final rtl = isRtlText(message.text);
    final thought = message.innerThought?.trim();
    // Display-only net: a model may echo its private history marker.
    final displayText = sanitizeThoughtLeaks(message.text);
    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CircleAvatar(
          radius: 16,
          backgroundColor: accent.withValues(alpha: 0.25),
          child: Text(
            initial,
            style: theme.textTheme.labelMedium?.copyWith(color: accent),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      name,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: accent,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _formatTime(message.at),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              if (thought != null && thought.isNotEmpty) ...[
                _InnerThought(
                  key: ValueKey<String>('${message.at}|$thought'),
                  thought: thought,
                ),
                const SizedBox(height: 2),
              ],
              // Plain tinted surface: no blur or shader per bubble, so
              // scrolling stays cheap.
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.incomingBubble(theme.brightness),
                  borderRadius: _bubbleRadius(outgoing: false, rtl: rtl),
                  // Fills sit close to the backdrop's luminance: keep an edge.
                  border: Border.all(
                    color: theme.colorScheme.outlineVariant
                        .withValues(alpha: 0.6),
                  ),
                ),
                child: MarkdownBody(
                  data: displayText,
                  selectable: true,
                  imageBuilder: _inlineImageOnly,
                  styleSheet: _markdownStyleSheet(theme, rtl: rtl),
                ),
              ),
            ],
          ),
        ),
      ],
    );
    final bubble = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: rtl
          ? Directionality(textDirection: TextDirection.rtl, child: content)
          : content,
    );
    // One-shot entrance for the newest bubble only. The wrapper stays in the
    // tree when animate flips off: swapping it for the bare bubble would
    // remount the subtree and collapse an expanded inner thought.
    return RepaintBoundary(
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: animate ? 0 : 1, end: 1),
        duration: animate
            ? motionDuration(context, const Duration(milliseconds: 250))
            : Duration.zero,
        curve: Curves.easeOutCubic,
        builder: (context, t, child) => Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, 8 * (1 - t)),
            child: child,
          ),
        ),
        child: bubble,
      ),
    );
  }

  String _formatTime(DateTime at) =>
      '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
}

/// Model output is untrusted: render inline data images only, never fetch
/// network images or read local files from a response.
Widget _inlineImageOnly(Uri uri, String? title, String? alt) {
  final data = uri.data;
  if (data != null && data.mimeType.startsWith('image/')) {
    final Uint8List bytes;
    try {
      bytes = data.contentAsBytes();
    } on FormatException {
      // Truncated base64 or bad escapes: degrade to alt text, not a crash.
      return Text(alt ?? '');
    }
    // shortcut: fixed decode width caps memory for bubble-sized images
    return Image.memory(
      bytes,
      cacheWidth: 600,
      errorBuilder: (context, error, stackTrace) => Text(alt ?? ''),
    );
  }
  return Text(alt ?? '');
}

/// Compact chat-bubble styling; headings are pulled down to text sizes.
MarkdownStyleSheet _markdownStyleSheet(ThemeData theme, {required bool rtl}) {
  final scheme = theme.colorScheme;
  final text = theme.textTheme;
  final baseSize = text.bodyMedium?.fontSize ?? 14;
  // Tint code blocks against the bubble so they stay visible.
  final codeBackground = Color.alphaBlend(
    scheme.onSurface.withValues(alpha: 0.06),
    scheme.surfaceContainerHighest,
  );
  final quoteBorder = BorderSide(color: scheme.outlineVariant, width: 3);
  return MarkdownStyleSheet.fromTheme(theme).copyWith(
    p: text.bodyMedium,
    pPadding: EdgeInsets.zero,
    h1: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
    h2: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
    h3: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
    h4: text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
    h5: text.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
    h6: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
    h1Padding: EdgeInsets.zero,
    h2Padding: EdgeInsets.zero,
    h3Padding: EdgeInsets.zero,
    h4Padding: EdgeInsets.zero,
    h5Padding: EdgeInsets.zero,
    h6Padding: EdgeInsets.zero,
    blockSpacing: 8,
    listIndent: 16,
    listBullet: text.bodyMedium,
    code: text.bodyMedium?.copyWith(
      fontFamily: 'monospace',
      fontFamilyFallback: const ['Consolas', 'Courier New'],
      fontSize: baseSize - 1,
      backgroundColor: codeBackground,
    ),
    codeblockPadding: const EdgeInsets.all(8),
    codeblockDecoration: BoxDecoration(
      color: codeBackground,
      borderRadius: BorderRadius.circular(8),
    ),
    a: text.bodyMedium?.copyWith(
      color: AppColors.accentText(theme.brightness),
      decoration: TextDecoration.underline,
    ),
    blockquote: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
    blockquotePadding:
        EdgeInsets.fromLTRB(rtl ? 4 : 8, 4, rtl ? 8 : 4, 4),
    blockquoteDecoration: BoxDecoration(
      border: Border(
        left: rtl ? BorderSide.none : quoteBorder,
        right: rtl ? quoteBorder : BorderSide.none,
      ),
    ),
  );
}

/// Collapsed thought chip above the reply; expands to an italic panel.
class _InnerThought extends StatefulWidget {
  const _InnerThought({super.key, required this.thought});

  final String thought;

  @override
  State<_InnerThought> createState() => _InnerThoughtState();
}

class _InnerThoughtState extends State<_InnerThought> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          key: const ValueKey('inner-thought-toggle'),
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _expanded ? Icons.expand_less : Icons.psychology_outlined,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(
                  'Inner thought',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: motionDuration(context, const Duration(milliseconds: 200)),
          alignment: AlignmentDirectional.topStart,
          child: _expanded
              ? Container(
                  key: const ValueKey('inner-thought-panel'),
                  margin: const EdgeInsets.only(top: 4),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color:
                        scheme.surfaceContainerHighest.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Directionality(
                    textDirection: isRtlText(widget.thought)
                        ? TextDirection.rtl
                        : TextDirection.ltr,
                    child: Text(
                      widget.thought,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontStyle: FontStyle.italic,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

/// Human steering directive: right-aligned, labelled, tinted like an
/// outgoing bubble.
class _SteerBubble extends StatelessWidget {
  const _SteerBubble({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rtl = isRtlText(message.text);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            'You',
            style: theme.textTheme.labelMedium?.copyWith(
              color: AppColors.accentText(theme.brightness),
              fontWeight: FontWeight.w600,
            ),
          ),
          if (message.targetedAgentName != null)
            Text(
              'Only @${message.targetedAgentName}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.outgoingBubble(theme.brightness),
              // The steer bubble stays pinned to the sender side, so the tail
              // stays there too whatever the text direction.
              borderRadius: _bubbleRadius(outgoing: true, rtl: false),
              border: Border.all(
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
              ),
            ),
            child: Directionality(
              textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
              child: SelectableText(
                message.text,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: AppColors.bubbleText(theme.brightness),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorLine extends StatelessWidget {
  const _ErrorLine({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.error_outline,
            size: 18,
            color: theme.colorScheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(
              message.text,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}
