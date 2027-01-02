import 'dart:async';

import 'package:flutter/material.dart';

/// Shows the branded splash for a moment, then builds the app.
/// The app is built only after the splash, so playback cannot start behind it.
class SplashGate extends StatefulWidget {
  const SplashGate({super.key, required this.builder, this.duration = const Duration(milliseconds: 2000)});

  final WidgetBuilder builder;
  final Duration duration;

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate> {
  bool _done = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.duration, () {
      if (mounted) setState(() => _done = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 600),
      switchInCurve: Curves.easeOut,
      child: _done
          ? KeyedSubtree(key: const ValueKey('app'), child: widget.builder(context))
          : const _SplashView(key: ValueKey('splash')),
    );
  }
}

class _SplashView extends StatelessWidget {
  const _SplashView({super.key});

  static const _background = Color(0xFF16143A);
  static const _accent = Color(0xFF8B7CF6);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _background,
      body: Stack(
        // Expand to the whole screen; a loose Stack shrinks to the glow circle
        // and pushes the content into the top-left corner.
        fit: StackFit.expand,
        alignment: Alignment.center,
        children: [
          // A soft light behind the logo.
          Container(
            width: 420,
            height: 420,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [_accent.withValues(alpha: 0.28), _accent.withValues(alpha: 0)],
              ),
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.6, end: 1),
                duration: const Duration(milliseconds: 900),
                curve: Curves.easeOutBack,
                builder: (_, scale, child) => Opacity(
                  opacity: ((scale - 0.6) / 0.4).clamp(0.0, 1.0),
                  child: Transform.scale(scale: scale, child: child),
                ),
                child: Image.asset('assets/splash_logo.png', width: 190, height: 190),
              ),
              const SizedBox(height: 28),
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 1000),
                curve: Curves.easeOut,
                builder: (_, t, child) => Opacity(
                  opacity: t,
                  child: Transform.translate(offset: Offset(0, (1 - t) * 12), child: child),
                ),
                child: const Text(
                  'Live TV Remote',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Watch live channels',
                style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 16),
              ),
            ],
          ),
          const Positioned(
            left: 0,
            right: 0,
            bottom: 56,
            child: Center(
              child: SizedBox(
                width: 160,
                child: LinearProgressIndicator(
                  minHeight: 3,
                  color: _accent,
                  backgroundColor: Color(0x33FFFFFF),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
