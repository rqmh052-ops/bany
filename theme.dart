import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'github_service.dart';
import 'logo.dart';

// ───────── الألوان والأنماط (نفس هوية بيان) ─────────
class C {
  static const bg = Color(0xFF090D14);
  static const surface = Color(0xFF0F1624);
  static const border = Color(0xFF1E2A40);
  static const text = Color(0xFFE8EEF8);
  static const muted = Color(0xFF8FA0BC);
  static const dim = Color(0xFF6F829E);
  static const accent = Color(0xFF4D8BFF);
  static const onAccent = Color(0xFF04112B);
  static const console = Color(0xFF060A11);
  static const error = Color(0xFFFF6B6B);
  static const ok = Color(0xFF5BD68A);
  static const warn = Color(0xFFFFB86B);
  static const cyan = Color(0xFF6FD3E8);
  static const accentEdge = Color(0xFF7AA7FF);
  static const outline = Color(0xFF34435E);
  static const borderHi = Color(0xFF2A3A58);
}

const mono = TextStyle(
  fontFamily: 'monospace',
  fontSize: 13.5,
  height: 1.5,
  color: C.text,
);

const List<BoxShadow> kCardShadow = <BoxShadow>[
  BoxShadow(color: Color(0x4D000000), blurRadius: 14, offset: Offset(0, 5)),
];

BoxDecoration boxDeco(Color color, {bool raised = false}) => BoxDecoration(
      color: color,
      gradient: raised
          ? LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[Color.lerp(color, Colors.white, .045)!, color],
            )
          : null,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: raised ? C.borderHi : C.border),
      boxShadow: raised ? kCardShadow : null,
    );

final OutlineInputBorder ob = OutlineInputBorder(
  borderRadius: BorderRadius.circular(10),
  borderSide: const BorderSide(color: C.border),
);
final OutlineInputBorder obFocus =
    ob.copyWith(borderSide: const BorderSide(color: C.accent));

// هوية التطبيق الجديدة
const String kAppTitle = 'bynBuild';
const String kDrawerBrand = 'bynBuild';
const String kStudioName = 'Bayan Studios';

// روابط وقنوات Bynux وبيان تبقى حرفياً كما هي دون أي تغيير
const String kSupportEmail = 'aaro3498@gmail.com';
const String kSupportPhone = '01096883474';
const String kSupportWhatsAppUrl = 'https://wa.me/201096883474';
const String youtubeUrl = 'https://youtube.com/channel/UC4Ox1C-_DWCbIeiWJ_6rV9Q';
const String telegramUrl = 'https://t.me/Bayan_x777';
const String appChannelUrl = 'https://t.me/Bynux_777';

final Uint8List logoBytes = base64Decode(kLogoBase64);
final Uint8List appLogoBytes = base64Decode(kAppLogoBase64); // شعار Bayan Studios
final Uint8List bynLogoBytes = base64Decode(kBynBuildLogoBase64); // أيقونة bynBuild
final Uint8List flagArBytes = base64Decode(kFlagArBase64);
final Uint8List flagEnBytes = base64Decode(kFlagEnBase64);

// تبديل اللغة وهمي حالياً (يحفظ الاختيار فقط ولا يترجم شيئاً)
final ValueNotifier<String> appLang = ValueNotifier<String>('ar');

Future<void> setAppLanguage(String code) async {
  final next = code == 'en' ? 'en' : 'ar';
  if (appLang.value == next) return;
  appLang.value = next;
  await NativeBridge.saveLang(next);
}

// ───────── تنسيقات مساعدة ─────────
String formatBytes(int? bytes) {
  if (bytes == null || bytes < 0) return '';
  if (bytes < 1024) return '$bytes بايت';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} ك.ب';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} م.ب';
}

String formatRelativeTime(DateTime? dt) {
  if (dt == null) return '';
  final diff = DateTime.now().difference(dt.toLocal());
  if (diff.inSeconds < 60) return 'الآن';
  if (diff.inMinutes < 60) return 'قبل ${diff.inMinutes} دقيقة';
  if (diff.inHours < 24) return 'قبل ${diff.inHours} ساعة';
  if (diff.inDays < 30) return 'قبل ${diff.inDays} يوم';
  final months = diff.inDays ~/ 30;
  if (months < 12) return 'قبل $months شهر';
  return 'قبل ${diff.inDays ~/ 365} سنة';
}

// ───────── انتقالات الشاشات ─────────
class _DirCurve extends Animatable<double> {
  const _DirCurve(this.forward, this.reverse);
  final Curve forward, reverse;

  @override
  double transform(double t) => forward.transform(t);

  @override
  double evaluate(Animation<double> animation) =>
      (animation.status == AnimationStatus.reverse ? reverse : forward)
          .transform(animation.value);
}

const _pageCurve = _DirCurve(Curves.easeOutCubic, Curves.easeInOutCubic);

Route<T> smooth<T>(Widget page) => PageRouteBuilder<T>(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 360),
      reverseTransitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (_, __, ___) => page,
      transitionsBuilder: (_, a, sa, child) {
        final enter = a.drive(_pageCurve);
        final cover = sa.drive(_pageCurve);
        return SlideTransition(
          position: cover.drive(
            Tween<Offset>(begin: Offset.zero, end: const Offset(0.07, 0)),
          ),
          textDirection: TextDirection.ltr,
          child: Stack(fit: StackFit.passthrough, children: <Widget>[
            FadeTransition(
              opacity: enter,
              child: SlideTransition(
                position: enter.drive(
                  Tween<Offset>(
                    begin: const Offset(-0.16, 0),
                    end: Offset.zero,
                  ),
                ),
                textDirection: TextDirection.ltr,
                child: child,
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: FadeTransition(
                  opacity: cover.drive(Tween<double>(begin: 0, end: 0.3)),
                  child: const ColoredBox(color: Color(0xFF000000)),
                ),
              ),
            ),
          ]),
        );
      },
    );

Widget arContextMenu(BuildContext context, EditableTextState editable) {
  final items = <ContextMenuButtonItem>[];
  for (final item in editable.contextMenuButtonItems) {
    String? label;
    switch (item.type) {
      case ContextMenuButtonType.copy:
        label = 'نسخ';
        break;
      case ContextMenuButtonType.cut:
        label = 'قص';
        break;
      case ContextMenuButtonType.paste:
        label = 'لصق';
        break;
      case ContextMenuButtonType.selectAll:
        label = 'تحديد الكل';
        break;
      case ContextMenuButtonType.delete:
        label = 'حذف';
        break;
      default:
        label = null;
    }
    items.add(label == null ? item : item.copyWith(label: label));
  }
  return AdaptiveTextSelectionToolbar.buttonItems(
    anchors: editable.contextMenuAnchors,
    buttonItems: items,
  );
}

// ───────── المكونات المشتركة ─────────
class Header extends StatelessWidget {
  const Header({
    super.key,
    required this.title,
    this.back = false,
    this.ltrTitle = false,
    this.onMenu,
    this.onBack,
    this.actions = const <Widget>[],
  });

  final String title;
  final bool back;
  final bool ltrTitle;
  final VoidCallback? onMenu, onBack;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Container(
        height: 64,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: C.border)),
        ),
        child: Row(children: <Widget>[
          if (back)
            PressFx(
              scale: .88,
              child: IconButton(
                tooltip: 'رجوع',
                color: C.text,
                onPressed: onBack ?? () => Navigator.maybePop(context),
                icon: const Icon(Icons.arrow_back),
              ),
            ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: back ? 4 : 12),
              child: Text(
                title,
                textAlign: TextAlign.right,
                textDirection: ltrTitle ? TextDirection.ltr : null,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
          ...actions,
          if (onMenu != null)
            PressFx(
              scale: .88,
              child: IconButton(
                tooltip: 'القائمة',
                color: C.text,
                onPressed: onMenu,
                icon: const Icon(Icons.more_vert),
              ),
            ),
        ]),
      );
}

class PressFx extends StatefulWidget {
  const PressFx({
    super.key,
    required this.child,
    this.enabled = true,
    this.scale = 0.97,
  });

  final Widget child;
  final bool enabled;
  final double scale;

  @override
  State<PressFx> createState() => _PressFxState();
}

class _PressFxState extends State<PressFx> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v && mounted) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (_) => _set(true),
        onPointerUp: (_) => _set(false),
        onPointerCancel: (_) => _set(false),
        child: AnimatedScale(
          scale: _down && widget.enabled ? widget.scale : 1.0,
          duration: const Duration(milliseconds: 90),
          curve: Curves.easeOut,
          child: widget.child,
        ),
      );
}

class PButton extends StatelessWidget {
  const PButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.height = 52,
    this.radius = 12,
    this.fontSize = 16,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final double height, radius, fontSize;

  @override
  Widget build(BuildContext context) {
    final on = onPressed != null;
    return PressFx(
      enabled: on,
      child: Container(
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          gradient: on
              ? const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[Color(0xFF6B9EFF), C.accent],
                )
              : null,
          color: on ? null : C.accent.withValues(alpha: .35),
          boxShadow: on
              ? <BoxShadow>[
                  BoxShadow(
                    color: C.accent.withValues(alpha: .30),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ]
              : null,
        ),
        child: FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: Colors.transparent,
            disabledBackgroundColor: Colors.transparent,
            shadowColor: Colors.transparent,
            foregroundColor: C.onAccent,
            disabledForegroundColor: C.onAccent,
            side: BorderSide(
              color: on ? C.accentEdge : C.accentEdge.withValues(alpha: .25),
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radius),
            ),
            textStyle:
                TextStyle(fontSize: fontSize, fontWeight: FontWeight.w800),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
            if (icon != null) ...<Widget>[
              Icon(icon, size: 20),
              const SizedBox(width: 8),
            ],
            Text(label),
          ]),
        ),
      ),
    );
  }
}

class OButton extends StatelessWidget {
  const OButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.accent = true,
    this.danger = false,
    this.height = 40,
    this.radius = 10,
    this.fontSize = 14,
    this.minWidth,
    this.padding,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool accent;
  final bool danger;
  final double height, radius, fontSize;
  final double? minWidth;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final on = onPressed != null;
    final line = danger ? C.error : (accent ? C.accent : C.outline);
    final fg = danger ? C.error : (accent ? C.accent : C.text);
    return PressFx(
      enabled: on,
      child: SizedBox(
        height: height,
        child: OutlinedButton(
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(
            foregroundColor: fg,
            disabledForegroundColor: C.dim,
            backgroundColor: line.withValues(alpha: on ? .08 : .03),
            side: BorderSide(color: on ? line : line.withValues(alpha: .4)),
            padding: padding,
            minimumSize: minWidth == null ? null : Size(minWidth!, height),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radius),
            ),
            textStyle:
                TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(icon, size: fontSize + 4),
                SizedBox(width: fontSize >= 16 ? 8 : 6),
              ],
              Text(label),
            ],
          ),
        ),
      ),
    );
  }
}

/// شريط تبديل خيارين (مثل خاص/عام)
class SegChoice extends StatelessWidget {
  const SegChoice({
    super.key,
    required this.firstLabel,
    required this.secondLabel,
    required this.firstSelected,
    required this.onChanged,
    this.enabled = true,
  });

  final String firstLabel;
  final String secondLabel;
  final bool firstSelected;
  final ValueChanged<bool> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Container(
        decoration: boxDeco(C.bg),
        clipBehavior: Clip.antiAlias,
        child: Row(children: <Widget>[
          Expanded(
            child: Material(
              color: firstSelected
                  ? C.accent.withValues(alpha: .16)
                  : Colors.transparent,
              child: InkWell(
                onTap: enabled ? () => onChanged(true) : null,
                child: SizedBox(
                  height: 44,
                  child: Center(
                    child: Text(
                      firstLabel,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight:
                            firstSelected ? FontWeight.w800 : FontWeight.w600,
                        color: firstSelected ? C.accent : C.muted,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Container(width: 1, height: 44, color: C.border),
          Expanded(
            child: Material(
              color: !firstSelected
                  ? C.accent.withValues(alpha: .16)
                  : Colors.transparent,
              child: InkWell(
                onTap: enabled ? () => onChanged(false) : null,
                child: SizedBox(
                  height: 44,
                  child: Center(
                    child: Text(
                      secondLabel,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight:
                            !firstSelected ? FontWeight.w800 : FontWeight.w600,
                        color: !firstSelected ? C.accent : C.muted,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ]),
      );
}

/// شريط التبديل بين تبويبي شاشة المشروع (الملفات | البناء) بتصميم "لصق النص | اختيار ملف"
class ProjectTabSwitcher extends StatelessWidget {
  const ProjectTabSwitcher({
    super.key,
    required this.index,
    required this.onChanged,
  });

  final int index;
  final ValueChanged<int> onChanged;

  Widget _tab(String label, int i) {
    final active = index == i;
    return Expanded(
      child: GestureDetector(
        onTap: () => onChanged(i),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          height: 40,
          decoration: BoxDecoration(
            color: active ? C.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: active ? FontWeight.w800 : FontWeight.w600,
              color: active ? C.onAccent : C.muted,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: C.surface,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: C.border),
        ),
        child: Row(children: <Widget>[
          _tab('الملفات', 0),
          const SizedBox(width: 4),
          _tab('البناء', 1),
        ]),
      );
}

/// صندوق خطأ موحد بالعربية
class ErrorBanner extends StatelessWidget {
  const ErrorBanner({super.key, required this.message});
  final String message;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: C.error.withValues(alpha: .10),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: C.error.withValues(alpha: .45)),
        ),
        child: SelectableText(
          message,
          contextMenuBuilder: arContextMenu,
          style: const TextStyle(fontSize: 13, color: C.error, height: 1.45),
        ),
      );
}

// ───────── شريط حالة الاتصال (يختفي تلقائياً عند عودة الشبكة) ─────────
class ConnectionBanner extends StatelessWidget {
  const ConnectionBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final m = ConnectionMonitor.instance;
    return ValueListenableBuilder<bool>(
      valueListenable: m.online,
      builder: (_, online, __) => ValueListenableBuilder<bool>(
        valueListenable: m.justRestored,
        builder: (_, restored, __) {
          final show = !online || restored;
          final color = online ? C.ok : C.warn;
          return AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            alignment: Alignment.topCenter,
            child: !show
                ? const SizedBox(width: double.infinity)
                : Container(
                    width: double.infinity,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    color: color.withValues(alpha: .12),
                    child: Row(children: <Widget>[
                      if (online)
                        Icon(Icons.check_circle_rounded, size: 16, color: color)
                      else
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: color),
                        ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          online
                              ? 'عاد الاتصال بالإنترنت'
                              : 'لا يوجد اتصال بالإنترنت، نعيد المحاولة تلقائياً...',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: color,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (!online)
                        InkWell(
                          onTap: m.probeNow,
                          borderRadius: BorderRadius.circular(6),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            child: Text(
                              'إعادة المحاولة',
                              style: TextStyle(
                                fontSize: 12,
                                color: color,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                    ]),
                  ),
          );
        },
      ),
    );
  }
}

/// نافذة تأكيد موحّدة. ترجع true عند الموافقة.
Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'تأكيد',
  String cancelLabel = 'إلغاء',
  bool danger = false,
}) async {
  final res = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: C.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: C.borderHi),
      ),
      title: Text(title,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
      content: Text(message,
          style: const TextStyle(fontSize: 14, color: C.muted, height: 1.5)),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(cancelLabel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: TextButton.styleFrom(
              foregroundColor: danger ? C.error : C.accent),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return res == true;
}

enum DrawerSection { home, projects }

// ───────── القائمة الجانبية ─────────
class AppDrawer extends StatelessWidget {
  const AppDrawer({
    super.key,
    this.current = DrawerSection.home,
    this.onHome,
    this.onProjects,
  });

  final DrawerSection current;
  final VoidCallback? onHome;
  final VoidCallback? onProjects;

  Widget _link(IconData icon, String label, String url) => Expanded(
        child: OButton(
          label: label,
          icon: icon,
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          onPressed: () =>
              launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
        ),
      );

  Widget _navItem(
    IconData icon,
    String label,
    VoidCallback onTap, {
    required bool active,
  }) =>
      Material(
        color: active ? C.accent.withValues(alpha: .14) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            height: 48,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: active ? C.accent.withValues(alpha: .45) : Colors.transparent,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: <Widget>[
                Icon(icon, color: active ? C.accent : C.muted, size: 21),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: active ? C.accent : C.text,
                      fontSize: 15,
                      fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                ),
                if (active)
                  const Icon(Icons.circle, color: C.accent, size: 8),
              ]),
            ),
          ),
        ),
      );

  Widget _langRow({
    required String code,
    required Uint8List flagBytes,
    required String label,
    required bool selected,
  }) =>
      Material(
        color: selected ? C.accent.withValues(alpha: .15) : Colors.transparent,
        child: InkWell(
          onTap: () => setAppLanguage(code),
          child: SizedBox(
            height: 44,
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 54,
                  child: Center(
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: selected ? C.accent : C.borderHi,
                          width: selected ? 1.8 : 1.0,
                        ),
                        boxShadow: selected
                            ? <BoxShadow>[
                                BoxShadow(
                                  color: C.accent.withValues(alpha: .35),
                                  blurRadius: 8,
                                ),
                              ]
                            : null,
                      ),
                      child: ClipOval(
                        child: Image.memory(
                          flagBytes,
                          width: 28,
                          height: 28,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                        ),
                      ),
                    ),
                  ),
                ),
                Container(
                  width: 1,
                  height: 44,
                  color: selected ? C.accent.withValues(alpha: .35) : C.border,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: selected ? C.accent : C.text,
                      fontSize: 14.5,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                ),
                if (selected)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12),
                    child: Icon(
                      Icons.check_circle_rounded,
                      color: C.accent,
                      size: 18,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );

  Widget _languagePanel(String current) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const Padding(
            padding: EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: Row(
              children: <Widget>[
                Icon(Icons.language_outlined, color: C.muted, size: 20),
                SizedBox(width: 12),
                Text(
                  'اللغة',
                  style: TextStyle(
                    color: C.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          Container(
            decoration: boxDeco(C.bg),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _langRow(
                  code: 'ar',
                  flagBytes: flagArBytes,
                  label: 'العربية',
                  selected: current != 'en',
                ),
                Container(height: 1, color: C.border),
                _langRow(
                  code: 'en',
                  flagBytes: flagEnBytes,
                  label: 'English',
                  selected: current == 'en',
                ),
              ],
            ),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
        valueListenable: appLang,
        builder: (context, current, _) => Drawer(
          width: 300,
          backgroundColor: C.surface,
          shape: const RoundedRectangleBorder(),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 28, 16, 16),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(4, 0, 4, 14),
                      child: Text(
                        kDrawerBrand,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    if (onHome != null || onProjects != null) ...<Widget>[
                      if (onHome != null)
                        _navItem(
                          Icons.home_rounded,
                          'القائمة الرئيسية',
                          () {
                            Navigator.pop(context);
                            if (current != DrawerSection.home) onHome!();
                          },
                          active: current == DrawerSection.home,
                        ),
                      if (onHome != null && onProjects != null)
                        const SizedBox(height: 6),
                      if (onProjects != null)
                        _navItem(
                          Icons.folder_outlined,
                          'مشاريعي',
                          () {
                            Navigator.pop(context);
                            if (current != DrawerSection.projects) {
                              onProjects!();
                            }
                          },
                          active: current == DrawerSection.projects,
                        ),
                      const SizedBox(height: 14),
                    ],
                    _languagePanel(current),
                    const SizedBox(height: 20),
                    // بطاقة قناة التحديثات (الاسم والصورة محدّثان، والرابط كما هو)
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: boxDeco(C.bg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Row(children: <Widget>[
                            Image.memory(
                              appLogoBytes,
                              width: 56,
                              height: 56,
                              fit: BoxFit.contain,
                              filterQuality: FilterQuality.high,
                              gaplessPlayback: true,
                            ),
                            const SizedBox(width: 12),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    kStudioName,
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  SizedBox(height: 2),
                                  Text(
                                    'قناة التحديثات',
                                    style:
                                        TextStyle(fontSize: 12, color: C.muted),
                                  ),
                                ],
                              ),
                            ),
                          ]),
                          const SizedBox(height: 14),
                          OButton(
                            label: 'تليجرام',
                            icon: Icons.send_outlined,
                            height: 44,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            onPressed: () => launchUrl(
                              Uri.parse(appChannelUrl),
                              mode: LaunchMode.externalApplication,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(4, 24, 4, 8),
                      child: Text(
                        'حول التطبيق',
                        style: TextStyle(fontSize: 13, color: C.muted),
                      ),
                    ),
                    // بطاقة حول التطبيق تبقى كما هي حرفياً دون تغيير
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: boxDeco(C.bg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Row(children: <Widget>[
                            ClipOval(
                              child: Image.memory(
                                logoBytes,
                                width: 52,
                                height: 52,
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                              ),
                            ),
                            const SizedBox(width: 12),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    'بيان',
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  SizedBox(height: 2),
                                  Text(
                                    'شروحات تقنية مبسطة',
                                    style:
                                        TextStyle(fontSize: 12, color: C.muted),
                                  ),
                                ],
                              ),
                            ),
                          ]),
                          const SizedBox(height: 14),
                          Row(children: <Widget>[
                            _link(
                              Icons.smart_display_outlined,
                              'يوتيوب',
                              youtubeUrl,
                            ),
                            const SizedBox(width: 8),
                            _link(
                              Icons.send_outlined,
                              'تليجرام',
                              telegramUrl,
                            ),
                          ]),
                        ],
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(4, 20, 4, 8),
                      child: Text(
                        'التواصل',
                        style: TextStyle(
                          fontSize: 13,
                          color: C.muted,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    _contactRow(
                      context,
                      leading: const Icon(Icons.email_outlined,
                          color: C.accent, size: 21),
                      title: 'البريد الإلكتروني',
                      value: kSupportEmail,
                      color: C.accent,
                      onTap: () => _open(
                        context,
                        Uri(scheme: 'mailto', path: kSupportEmail),
                        'تعذّر فتح تطبيق البريد',
                      ),
                    ),
                    const SizedBox(height: 8),
                    _contactRow(
                      context,
                      leading: const WhatsAppIcon(size: 22),
                      title: 'واتساب',
                      value: kSupportPhone,
                      color: const Color(0xFF25D366),
                      onTap: () => _open(
                        context,
                        Uri.parse(kSupportWhatsAppUrl),
                        'تعذّر فتح محادثة واتساب',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

  static Future<void> _open(BuildContext context, Uri uri, String err) async {
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      }
    }
  }

  Widget _contactRow(
    BuildContext context, {
    required Widget leading,
    required String title,
    required String value,
    required Color color,
    required VoidCallback onTap,
  }) =>
      Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(13),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: boxDeco(C.bg),
            child: Row(children: <Widget>[
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: leading,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(title,
                        style: const TextStyle(color: C.muted, fontSize: 12)),
                    const SizedBox(height: 2),
                    Text(
                      value,
                      textDirection: TextDirection.ltr,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: color,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.open_in_new_rounded, color: C.dim, size: 17),
            ]),
          ),
        ),
      );
}

// ───────── أيقونة واتساب (مرسومة برمجياً بدون صور) ─────────
class WhatsAppIcon extends StatelessWidget {
  const WhatsAppIcon({
    super.key,
    this.size = 22,
    this.color = const Color(0xFF25D366),
  });
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _WhatsAppPainter(color)),
      );
}

class _WhatsAppPainter extends CustomPainter {
  const _WhatsAppPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final center = Offset(s * 0.52, s * 0.48);
    final radius = s * 0.40;

    final strokePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.095
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // فقاعة المحادثة الدائرية مع الذيل السفلي الأيسر
    final bubble = Path()
      ..addArc(
        Rect.fromCircle(center: center, radius: radius),
        2.62,
        5.50,
      )
      ..lineTo(s * 0.14, s * 0.88)
      ..lineTo(s * 0.25, s * 0.68);
    canvas.drawPath(bubble, strokePaint);

    // سماعة الهاتف داخل الفقاعة
    final phonePaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final phone = Path()
      ..moveTo(s * 0.39, s * 0.33)
      ..quadraticBezierTo(s * 0.35, s * 0.33, s * 0.34, s * 0.39)
      ..quadraticBezierTo(s * 0.33, s * 0.49, s * 0.44, s * 0.59)
      ..quadraticBezierTo(s * 0.54, s * 0.68, s * 0.64, s * 0.66)
      ..quadraticBezierTo(s * 0.70, s * 0.64, s * 0.70, s * 0.59)
      ..lineTo(s * 0.62, s * 0.54)
      ..lineTo(s * 0.57, s * 0.58)
      ..quadraticBezierTo(s * 0.49, s * 0.54, s * 0.45, s * 0.46)
      ..lineTo(s * 0.49, s * 0.41)
      ..close();
    canvas.drawPath(phone, phonePaint);
  }

  @override
  bool shouldRepaint(covariant _WhatsAppPainter oldDelegate) =>
      oldDelegate.color != color;
}
