import 'package:flutter/material.dart';

import 'brand.dart';
import 'local_store.dart';
import 'pages/product_services.dart';
import 'ui_kit.dart';

/// Small, honest translations of the shared prompts, not the whole business UI.
class BrandCopy {
  const BrandCopy(this.language);
  final PromptLanguage language;
  String text(String zh, String en) => language == PromptLanguage.en ? en : zh;
  String get add => text('添加灯具', 'Add a light');
  String get help => text('连接指南', 'Connection guide');
  String get home => text('返回灯具', 'Back to lights');
  String get close => text('关闭', 'Close');
}

/// One entrance, with subtle pointer feedback. There is no repeating ticker.
/// Reduced motion also removes hover and press movement, not just the entrance.
class BrandMotion extends StatefulWidget {
  const BrandMotion({super.key, required this.child});
  final Widget child;
  @override
  State<BrandMotion> createState() => _BrandMotionState();
}

class _BrandMotionState extends State<BrandMotion>
    with SingleTickerProviderStateMixin {
  late final _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 360),
  );
  bool _started = false;
  bool _hovered = false;
  bool _pressed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _entrance.value = 1;
      _started = true;
    } else if (!_started) {
      _started = true;
      _entrance.forward();
    }
  }

  @override
  void dispose() {
    _entrance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Listener(
        onPointerDown: (_) => setState(() => _pressed = true),
        onPointerUp: (_) => setState(() => _pressed = false),
        onPointerCancel: (_) => setState(() => _pressed = false),
        child: AnimatedScale(
          scale: reduce ? 1 : (_pressed ? 0.98 : (_hovered ? 1.02 : 1)),
          duration: reduce ? Duration.zero : const Duration(milliseconds: 140),
          child: AnimatedBuilder(
            animation: _entrance,
            child: widget.child,
            builder: (context, child) {
              final progress = reduce
                  ? 1.0
                  : Curves.easeOutCubic.transform(_entrance.value);
              return Opacity(
                opacity: progress,
                child: Transform.translate(
                  offset: Offset(0, 8 * (1 - progress)),
                  child: child,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Illustrated state with real next steps. Never implies device success.
class BrandMessage extends StatelessWidget {
  const BrandMessage({
    super.key,
    required this.title,
    required this.body,
    required this.asset,
    required this.primaryLabel,
    required this.onPrimary,
    this.secondaryLabel,
    this.onSecondary,
  });
  final String title;
  final String body;
  final String asset;
  final String primaryLabel;
  final VoidCallback? onPrimary;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    return Card(
      elevation: 0,
      color: cx.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: cx.cardBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BrandMotion(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: BrandIllustration(
                  asset: asset,
                  height: MediaQuery.textScalerOf(context).scale(14) > 18
                      ? 96
                      : 154,
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontSize: MediaQuery.textScalerOf(context).scale(14) > 18
                    ? 16
                    : 21,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              body,
              textAlign: TextAlign.center,
              style: TextStyle(color: cx.textSub, height: 1.65),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: onPrimary,
                child: Text(primaryLabel, textAlign: TextAlign.center),
              ),
            ),
            if (secondaryLabel != null) ...[
              const SizedBox(height: 6),
              TextButton(
                onPressed: onSecondary,
                child: Text(secondaryLabel!, textAlign: TextAlign.center),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Hidden discovery stays separate from BLE/OTA and all lighting commands.
class BrandDiscoveryButton extends StatefulWidget {
  const BrandDiscoveryButton({
    super.key,
    required this.store,
    required this.onExplore,
  });
  final AppStore store;
  final VoidCallback onExplore;
  @override
  State<BrandDiscoveryButton> createState() => _BrandDiscoveryButtonState();
}

class _BrandDiscoveryButtonState extends State<BrandDiscoveryButton> {
  DateTime? _lastTap;
  int _taps = 0;
  bool _showing = false;

  Future<void> _discover() async {
    if (_showing) return;
    final now = DateTime.now();
    if (_lastTap == null ||
        now.difference(_lastTap!) > const Duration(seconds: 3)) {
      _taps = 0;
    }
    _lastTap = now;
    if (++_taps < 5) return;
    _taps = 0;
    _showing = true;
    try {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AnimatedBuilder(
          animation: widget.store,
          builder: (context, _) {
            final copy = BrandCopy(widget.store.promptLanguage);
            return AlertDialog(
              scrollable: true,
              title: Text(copy.text('被你发现啦', 'You found me!')),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const BrandMotion(
                    child: BrandIllustration(
                      asset: AppBrand.mascot,
                      height: 152,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    copy.text(
                      '每一道好光，都从一点好奇开始。\n一起把下一次创作照亮吧。',
                      'Every lovely light starts with a little curiosity.\nLet’s light up your next idea.',
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(copy.close),
                ),
                FilledButton(
                  onPressed: () {
                    Navigator.pop(dialogContext);
                    widget.onExplore();
                  },
                  child: Text(copy.text('去布光', 'Explore scenes')),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      _showing = false;
    }
  }

  @override
  Widget build(BuildContext context) => BrandMotion(
    child: IconButton(
      key: const ValueKey('brand-discovery'),
      tooltip: BrandCopy(
        widget.store.promptLanguage,
      ).text('妙耀小彩蛋 · 连续点击五次', 'MEOWRE surprise · tap five times'),
      onPressed: _discover,
      icon: const BrandMark(),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
    ),
  );
}

class LostPage extends StatelessWidget {
  const LostPage({super.key, required this.store});
  final AppStore store;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: store,
    builder: (context, _) {
      final copy = BrandCopy(store.promptLanguage);
      return Scaffold(
        appBar: AppBar(title: const Text(AppBrand.wordmark)),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              BrandMessage(
                title: copy.text('页面迷路了', 'This page wandered off'),
                body: copy.text(
                  '这个入口暂时找不到了。先回到灯具，让灵感继续发光。',
                  'We can’t find this page. Head back to your lights and keep your ideas glowing.',
                ),
                asset: AppBrand.mascot,
                primaryLabel: copy.home,
                onPrimary: () => Navigator.of(
                  context,
                ).pushNamedAndRemoveUntil('/', (route) => false),
                secondaryLabel: copy.help,
                onSecondary: () =>
                    openProductService(context, ProductService.help, store),
              ),
            ],
          ),
        ),
      );
    },
  );
}
