import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Mono uppercase label with a short accent rule, as on rayleigh-lin.top.
class Kicker extends StatelessWidget {
  const Kicker(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 24, height: 1, color: c.accent),
      const SizedBox(width: 8),
      Text(
        text.toUpperCase(),
        style: TStyle.mono(context, size: 11, color: c.brand).copyWith(letterSpacing: 1.5, fontWeight: FontWeight.w500),
      ),
    ]);
  }
}

/// Liquid-glass surface: blurred backdrop, translucent fill, dark edge, bright top highlight.
class Glass extends StatelessWidget {
  const Glass({
    super.key,
    required this.child,
    this.radius = 22,
    this.padding = EdgeInsets.zero,
    this.strong = false,
    this.blur = 24,
    this.shadow = true,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final bool strong;
  final double blur;
  final bool shadow;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final r = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: shadow ? [BoxShadow(color: c.shadow, blurRadius: 30, offset: const Offset(0, 10))] : null,
      ),
      child: ClipRRect(
        borderRadius: r,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: strong ? c.glassStrong : c.glassFill,
              borderRadius: r,
              border: Border.all(color: c.glassEdge),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: const Alignment(0, -0.6),
                colors: [c.glassHighlight.withValues(alpha: c.glassHighlight.a * 0.35), Colors.transparent],
              ),
            ),
            child: Padding(padding: padding, child: child),
          ),
        ),
      ),
    );
  }
}

/// Soft colour behind glass, like the Figma "Ambient" blobs.
class Ambient extends StatelessWidget {
  const Ambient({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    Widget blob(Color col, double size, double opacity) => ImageFiltered(
      imageFilter: ui.ImageFilter.blur(sigmaX: 90, sigmaY: 90, tileMode: TileMode.decal),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(shape: BoxShape.circle, color: col.withValues(alpha: opacity)),
      ),
    );
    return ColoredBox(
      color: c.page,
      child: Stack(children: [
        Positioned(left: -140, top: -120, child: IgnorePointer(child: blob(c.accent, 420, 0.16))),
        Positioned(left: -140, bottom: -160, child: IgnorePointer(child: blob(c.violet, 380, 0.12))),
        Positioned.fill(child: child),
      ]),
    );
  }
}

class AppCard extends StatelessWidget {
  const AppCard({super.key, required this.child, this.padding = const EdgeInsets.all(20), this.color, this.onTap});
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final r = BorderRadius.circular(16);
    return Container(
      decoration: BoxDecoration(
        color: color ?? c.canvas,
        borderRadius: r,
        border: Border.all(color: c.border),
        boxShadow: [
          BoxShadow(color: c.shadow, blurRadius: 2, offset: const Offset(0, 1)),
          BoxShadow(color: c.shadow, blurRadius: 16, offset: const Offset(0, 4)),
        ],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: r,
          onTap: onTap,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

enum BtnKind { primary, secondary, ghost, record, danger }

/// Capsule button in the four Figma variants.
class Btn extends StatelessWidget {
  const Btn(this.label, {super.key, this.icon, this.onPressed, this.kind = BtnKind.secondary, this.busy = false, this.dense = false});
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final BtnKind kind;
  final bool busy;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final (bg, fg, edge) = switch (kind) {
      BtnKind.primary => (c.brand, c.onBrand, Colors.transparent),
      BtnKind.record => (c.record, Colors.white, Colors.transparent),
      BtnKind.secondary => (c.glassStrong, c.text1, c.glassEdge),
      BtnKind.ghost => (Colors.transparent, c.text2, Colors.transparent),
      BtnKind.danger => (Colors.transparent, c.record, c.record.withValues(alpha: 0.4)),
    };
    final disabled = onPressed == null || busy;
    final r = BorderRadius.circular(999);
    return Opacity(
      opacity: onPressed == null && !busy ? 0.45 : 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: r,
          border: Border.all(color: edge),
          boxShadow: kind == BtnKind.primary || kind == BtnKind.record
              ? [BoxShadow(color: bg.withValues(alpha: 0.25), blurRadius: 12, offset: const Offset(0, 4))]
              : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: r,
            onTap: disabled ? null : onPressed,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: dense ? 12 : 16, vertical: dense ? 6 : 9),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (busy)
                  SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: fg))
                else if (icon != null)
                  Icon(icon, size: 17, color: fg),
                if (busy || icon != null) const SizedBox(width: 6),
                Text(label, style: TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.w600, height: 1.2)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class CircleIconBtn extends StatelessWidget {
  const CircleIconBtn(this.icon, {super.key, this.onPressed, this.tooltip, this.size = 40, this.color});
  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final w = Glass(
      radius: size,
      strong: true,
      shadow: false,
      blur: 12,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox(width: size, height: size, child: Icon(icon, size: size * 0.48, color: color ?? context.c.text1)),
      ),
    );
    return tooltip == null ? w : Tooltip(message: tooltip!, child: w);
  }
}

enum Tone { neutral, blue, green, amber, red }

class Tag extends StatelessWidget {
  const Tag(this.text, {super.key, this.tone = Tone.neutral, this.icon});
  final String text;
  final Tone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final (bg, fg) = switch (tone) {
      Tone.neutral => (c.canvas, c.text2),
      Tone.blue => (c.blueSoft, c.brand),
      Tone.green => (c.greenSoft, c.green),
      Tone.amber => (c.amberSoft, c.amber),
      Tone.red => (c.recordSoft, c.record),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: tone == Tone.neutral ? Border.all(color: c.border) : null,
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 12, color: fg), const SizedBox(width: 4)],
        Text(text, style: TextStyle(fontSize: 12, height: 18 / 12, color: fg, fontWeight: FontWeight.w500)),
      ]),
    );
  }
}

/// Mono time reference chip, e.g. "08:09".
class TimeRef extends StatelessWidget {
  const TimeRef(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: c.blueSoft, borderRadius: BorderRadius.circular(6)),
      child: Text(text, style: TStyle.mono(context, size: 11, color: c.brand)),
    );
  }
}

/// Glass segmented control used for tabs.
class Segmented<T> extends StatelessWidget {
  const Segmented({super.key, required this.options, required this.value, required this.onChanged});
  final List<(T, String)> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return Glass(
      radius: 999,
      strong: true,
      shadow: false,
      blur: 12,
      padding: const EdgeInsets.all(3),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (final (v, label) in options)
          GestureDetector(
            onTap: () => onChanged(v),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: v == value ? c.canvas : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                boxShadow: v == value ? [BoxShadow(color: c.shadow, blurRadius: 6, offset: const Offset(0, 1))] : null,
              ),
              child: Text(label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: v == value ? FontWeight.w600 : FontWeight.w400,
                    color: v == value ? c.text1 : c.text2,
                  )),
            ),
          ),
      ]),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.count, this.trailing});
  final String title;
  final int? count;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(children: [
      Text(title, style: TStyle.heading(context)),
      if (count != null) ...[const SizedBox(width: 6), Text('$count', style: TStyle.caption(context))],
      const Spacer(),
      ?trailing,
    ]),
  );
}

class Dot extends StatelessWidget {
  const Dot(this.color, {super.key, this.size = 8});
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context) =>
      Container(width: size, height: size, decoration: BoxDecoration(color: color, shape: BoxShape.circle));
}

class EmptyHint extends StatelessWidget {
  const EmptyHint(this.text, {super.key, this.icon = Icons.inbox_outlined});
  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 32),
    child: Column(children: [
      Icon(icon, size: 28, color: context.c.text3),
      const SizedBox(height: 8),
      Text(text, textAlign: TextAlign.center, style: TStyle.caption(context)),
    ]),
  );
}

/// Bars for the recent input level.
class Waveform extends StatelessWidget {
  const Waveform(this.levels, {super.key, this.height = 36, this.active = true});
  final List<double> levels;
  final double height;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return SizedBox(
      height: height,
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        for (var i = 0; i < 48; i++)
          Builder(builder: (_) {
            final idx = levels.length - 48 + i;
            final v = idx >= 0 ? levels[idx] : 0.05;
            return Container(
              width: 3,
              margin: const EdgeInsets.symmetric(horizontal: 1.5),
              height: (height * (0.12 + 0.88 * v)).clamp(3, height),
              decoration: BoxDecoration(
                color: (active ? c.record : c.text3).withValues(alpha: idx >= 0 ? 0.9 : 0.25),
                borderRadius: BorderRadius.circular(2),
              ),
            );
          }),
      ]),
    );
  }
}

/// Big round record button from the Figma components.
class RecordButton extends StatelessWidget {
  const RecordButton({super.key, required this.onPressed, this.size = 64, this.recording = false});
  final VoidCallback? onPressed;
  final double size;
  final bool recording;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: recording ? c.canvas : c.record,
          border: recording ? Border.all(color: c.record, width: 3) : null,
          boxShadow: [BoxShadow(color: c.record.withValues(alpha: 0.35), blurRadius: 18, offset: const Offset(0, 6))],
        ),
        child: Center(
          child: recording
              ? Container(
                  width: size * 0.38,
                  height: size * 0.38,
                  decoration: BoxDecoration(color: c.record, borderRadius: BorderRadius.circular(6)),
                )
              : Icon(Icons.mic_none_rounded, color: Colors.white, size: size * 0.42),
        ),
      ),
    );
  }
}

void toast(BuildContext context, String msg) =>
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 3)));

/// Small labelled form row used on settings pages.
class FieldRow extends StatelessWidget {
  const FieldRow({super.key, required this.label, required this.child, this.hint});
  final String label;
  final String? hint;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: TStyle.bodyStrong(context)),
      const SizedBox(height: 6),
      child,
      if (hint != null) ...[const SizedBox(height: 6), Text(hint!, style: TStyle.caption(context))],
    ]),
  );
}

/// A coloured note box (amber warning, blue info).
class Note extends StatelessWidget {
  const Note(this.text, {super.key, this.tone = Tone.amber, this.icon = Icons.info_outline});
  final String text;
  final Tone tone;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final (bg, fg) = switch (tone) {
      Tone.amber => (c.amberSoft, c.amber),
      Tone.green => (c.greenSoft, c.green),
      Tone.red => (c.recordSoft, c.record),
      _ => (c.blueSoft, c.brand),
    };
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 16, color: fg),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: TStyle.caption(context).copyWith(color: c.text1))),
      ]),
    );
  }
}
