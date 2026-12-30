import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'account.dart';
import 'appearance.dart';

class LoginView extends StatefulWidget {
  const LoginView({super.key, required this.username, required this.password, required this.busy,
    required this.message, required this.remember, required this.onRemember, required this.onLogin,
    this.onRenew, this.step});
  final TextEditingController username, password;
  final bool busy, remember;
  final String? message;
  final ValueChanged<bool> onRemember;
  final VoidCallback onLogin;
  final VoidCallback? onRenew;
  final LoginStep? step;
  @override
  State<LoginView> createState() => _LoginViewState();
}

class _LoginViewState extends State<LoginView> {
  bool _hidden = true;

  @override
  void didUpdateWidget(LoginView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.busy) _hidden = true;
  }

  Widget _field({required bool password}) {
    final scheme = Theme.of(context).colorScheme;
    final iconColor = scheme.brightness == Brightness.dark ? const Color(0xffafbcd6) : const Color(0xff5b6478);
    return SizedBox(height: 48, child: TextField(
      key: ValueKey(password ? 'password' : 'username'),
      controller: password ? widget.password : widget.username,
      enabled: !widget.busy, obscureText: password && _hidden,
      autocorrect: false, enableSuggestions: false,
      textInputAction: password ? TextInputAction.done : TextInputAction.next,
      textDirection: TextDirection.ltr, textAlign: TextAlign.right, textAlignVertical: TextAlignVertical.center,
      style: const TextStyle(fontSize: 14),
      onSubmitted: !password || widget.busy ? null : (_) => widget.onLogin(),
      decoration: InputDecoration(
        hintText: password ? '••••••••' : 'نام کاربری خود را وارد کنید',
        hintTextDirection: TextDirection.rtl,
        hintStyle: TextStyle(color: scheme.outline, fontSize: 14),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        prefixIconConstraints: const BoxConstraints.tightFor(width: 40),
        prefixIcon: Icon(password ? Icons.lock_outline_rounded : Icons.person_outline_rounded,
            color: iconColor, size: 18),
        suffixIcon: !password ? null : IconButton(
          tooltip: _hidden ? 'نمایش رمز عبور' : 'پنهان کردن رمز عبور',
          icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 17, color: iconColor),
          onPressed: widget.busy ? null : () => setState(() => _hidden = !_hidden)),
      ),
    ));
  }

  Widget _form(BuildContext context, BoxConstraints size) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final fieldLabel = TextStyle(fontSize: 12.5, height: 1.44,
        color: dark ? const Color(0xffbfcbe0) : const Color(0xff5b6478));
    final reserved = 403 + (widget.message != null ? 40 : 0) + (widget.onRenew != null ? 40 : 0);
    final badgeSize = (size.maxHeight - reserved).clamp(112.0, 220.0).toDouble();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(32, 26, 32, 16),
      child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 356),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Center(child: Container(
            width: badgeSize, height: badgeSize, alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(badgeSize * 58 / 220),
              border: Border.all(color: dark ? const Color(0xff46597e) : const Color(0xffc9dbfb)),
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                colors: dark ? const [Color(0xff26324b), Color(0xff222d44)]
                    : const [Color(0xffeff5ff), Color(0xffe6f0fe)]),
              boxShadow: const [BoxShadow(color: Color(0x401e3a8a), offset: Offset(0, 15), blurRadius: 32)],
            ),
            child: Image.asset('branding/AppIcon.png', width: badgeSize * 154 / 220,
                height: badgeSize * 208 / 220, excludeFromSemantics: true),
          )),
          const SizedBox(height: 28),
          const Text('IRSPEEDY', textAlign: TextAlign.center, textDirection: TextDirection.ltr,
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, height: 1.4)),
          const SizedBox(height: 4),
          Text('دسترسی امن و پرسرعت به اینترنت', textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, height: 1.54, color: scheme.onSurfaceVariant)),
          const SizedBox(height: 14),
          Text('نام کاربری', style: fieldLabel),
          const SizedBox(height: 6),
          _field(password: false),
          const SizedBox(height: 14),
          Text('رمز عبور', style: fieldLabel),
          const SizedBox(height: 6),
          _field(password: true),
          if (widget.message != null) Semantics(liveRegion: true, child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(widget.message!, textAlign: TextAlign.center,
                style: TextStyle(color: scheme.error, fontSize: 12)),
          )),
          if (widget.onRenew != null)
            TextButton(onPressed: widget.busy ? null : widget.onRenew, child: const Text('تمدید اشتراک')),
          const SizedBox(height: 14),
          WindowsActionButton(key: const ValueKey('login'), label: 'ورود',
              onPressed: widget.busy ? null : widget.onLogin),
          const SizedBox(height: 8),
          Align(alignment: AlignmentDirectional.centerStart, child: MergeSemantics(child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: widget.busy ? null : () => widget.onRemember(!widget.remember),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Checkbox(value: widget.remember, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: widget.busy ? null : (value) => widget.onRemember(value ?? false)),
              Text('مرا به خاطر بسپار', style: fieldLabel.copyWith(fontSize: 11)),
            ]),
          ))),
        ]),
      )),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(body: WindowBackground(
    child: Column(children: [
      const WindowHeader(login: true),
      Expanded(child: widget.busy && widget.step != null
        ? _LoginProgress(key: const ValueKey('loginProgress'), step: widget.step!)
        : LayoutBuilder(builder: _form)),
    ]),
  ));
}

class _LoginProgress extends StatefulWidget {
  const _LoginProgress({super.key, required this.step});
  final LoginStep step;
  @override
  State<_LoginProgress> createState() => _LoginProgressState();
}

class _LoginProgressState extends State<_LoginProgress> with SingleTickerProviderStateMixin {
  late final AnimationController _orbit = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 3600));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _orbit.stop();
    } else if (!_orbit.isAnimating) {
      _orbit.repeat();
    }
  }

  @override
  void dispose() {
    _orbit.dispose();
    super.dispose();
  }

  static const _steps = ['تأیید حساب', 'بررسی اشتراک', 'دریافت سرورها'];

  Widget _marker(LoginStep step, ColorScheme scheme) {
    final done = step.index < widget.step.index;
    final active = step == widget.step;
    const green = Color(0xff22b37a);
    return SizedBox(width: 78, child: Column(children: [
      Container(
        width: 28, height: 28, alignment: Alignment.center,
        decoration: BoxDecoration(
          color: done ? green : scheme.surface, shape: BoxShape.circle,
          border: Border.all(color: done ? green : active ? scheme.primary : scheme.outlineVariant, width: 1.5)),
        child: done ? const Icon(Icons.check_rounded, size: 17, color: Colors.white)
          : active ? SizedBox.square(dimension: 15, child: CircularProgressIndicator(
              value: MediaQuery.disableAnimationsOf(context) ? 0.25 : null,
              strokeWidth: 2, backgroundColor: scheme.outlineVariant))
          : Icon(Icons.circle, size: 6, color: scheme.outline),
      ),
      const SizedBox(height: 6),
      Text(_steps[step.index], textAlign: TextAlign.center, style: TextStyle(fontSize: 11,
          fontWeight: active ? FontWeight.w700 : FontWeight.w400,
          color: active ? scheme.primary : scheme.onSurfaceVariant)),
    ]));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    return Center(child: SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        SizedBox.square(dimension: 310, child: CustomPaint(
          painter: _LoginOrbit(_orbit, dark),
          child: Center(child: Container(
            width: 196, height: 196, alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                colors: dark ? const [Color(0xff20293c), Color(0xff24344e)]
                  : const [Colors.white, Color(0xffeff5ff)]),
              border: Border.all(color: dark ? const Color(0xff46597e) : const Color(0xffc9dbfb)),
              boxShadow: const [BoxShadow(color: Color(0x4d1e3a8a), offset: Offset(0, 12), blurRadius: 30)],
            ),
            child: Image.asset('branding/AppIcon.png', width: 134, height: 180, excludeFromSemantics: true),
          )),
        )),
        const SizedBox(height: 26),
        const Text('در حال ورود به حساب…', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        Text('اطلاعات ورود بررسی و لیست سرورها آماده می‌شود', textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
        const SizedBox(height: 26),
        Semantics(liveRegion: true, label: _steps[widget.step.index], excludeSemantics: true,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final step in LoginStep.values) ...[
                if (step.index > 0)
                  Container(width: 34, height: 2, margin: const EdgeInsets.only(top: 13),
                      color: step.index < widget.step.index ? const Color(0xff22b37a) : scheme.outlineVariant),
                _marker(step, scheme),
              ],
            ],
          )),
      ]),
    ));
  }
}

class _LoginOrbit extends CustomPainter {
  _LoginOrbit(this.animation, this.dark) : super(repaint: animation);
  final Animation<double> animation;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final angle = animation.value * math.pi * 2;
    final pen = Paint()..style = PaintingStyle.stroke..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, 139, pen..strokeWidth = 4
        ..color = dark ? const Color(0xff314569) : const Color(0xffe1e9fa));
    canvas.drawCircle(center, 111, pen..strokeWidth = 3
        ..color = dark ? const Color(0xff202a3c) : const Color(0xffeef1f8));
    pen..strokeWidth = 1.5..color = dark ? const Color(0xff46597e) : const Color(0xffc9dbfb);
    final orbit = Rect.fromCircle(center: center, radius: 125);
    for (var i = 0; i < 72; i++) {
      canvas.drawArc(orbit, math.pi * i / 36 - angle, 0.016, false, pen);
    }
    final laser = center + Offset.fromDirection(angle * 2, 139);
    canvas.drawCircle(laser, 8, Paint()..color = const Color(0x882f6bff)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));
    canvas.drawCircle(laser, 3.5, Paint()..color = const Color(0xff2f6bff));
    final tail = Rect.fromCircle(center: center, radius: 111);
    canvas.drawArc(tail, -angle, 0.88, false, pen..strokeWidth = 3..color = const Color(0x5960a5fa));
    canvas.drawArc(tail, -angle + 0.5, 0.38, false, pen..strokeWidth = 3.5..color = const Color(0xcc60a5fa));
    final light = Paint()..color = Colors.white;
    canvas.drawCircle(laser, 1.5, light);
    canvas.drawCircle(center + Offset.fromDirection(-angle + 0.88, 111), 2.5, light);
  }

  @override
  bool shouldRepaint(_LoginOrbit oldDelegate) => oldDelegate.dark != dark || oldDelegate.animation != animation;
}
