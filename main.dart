import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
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
    fontFamily: 'monospace', fontSize: 13.5, height: 1.5, color: C.text);

const _shadow = <BoxShadow>[
  BoxShadow(color: Color(0x4D000000), blurRadius: 14, offset: Offset(0, 5)),
];

BoxDecoration _box(Color color, {bool raised = false}) => BoxDecoration(
    color: color,
    gradient: raised
        ? LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color.lerp(color, Colors.white, .045)!, color])
        : null,
    borderRadius: BorderRadius.circular(14),
    border: Border.all(color: raised ? C.borderHi : C.border),
    boxShadow: raised ? _shadow : null);

final _ob = OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: const BorderSide(color: C.border));
final _obFocus =
    _ob.copyWith(borderSide: const BorderSide(color: C.accent));

const String kAppTitle = 'رافع سورس إلى GitHub';
const String kDrawerBrand = 'Bynux';

const youtubeUrl = 'https://youtube.com/channel/UC4Ox1C-_DWCbIeiWJ_6rV9Q';
const telegramUrl = 'https://t.me/Bayan_x777';
const appChannelUrl = 'https://t.me/Bynux_777';
final _logo = base64Decode(kLogoBase64);
final _appLogo = base64Decode(kAppLogoBase64);
final _flagAr = base64Decode(kFlagArBase64);
final _flagEn = base64Decode(kFlagEnBase64);

// تبديل اللغة وهمي حالياً (يحفظ الاختيار فقط ولا يترجم شيئاً)
final ValueNotifier<String> appLang = ValueNotifier<String>('ar');

Future<void> setAppLanguage(String code) async {
  final next = code == 'en' ? 'en' : 'ar';
  if (appLang.value == next) return;
  appLang.value = next;
  await NativeBridge.saveLang(next);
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
              Tween<Offset>(begin: Offset.zero, end: const Offset(0.07, 0))),
          textDirection: TextDirection.ltr,
          child: Stack(fit: StackFit.passthrough, children: [
            FadeTransition(
              opacity: enter,
              child: SlideTransition(
                position: enter.drive(Tween<Offset>(
                    begin: const Offset(-0.16, 0), end: Offset.zero)),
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

// ───────── مكونات بيان المشتركة ─────────
class Header extends StatelessWidget {
  const Header({
    super.key,
    required this.title,
    this.back = false,
    this.onMenu,
    this.onBack,
    this.actions = const [],
  });

  final String title;
  final bool back;
  final VoidCallback? onMenu, onBack;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Container(
        height: 64,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: C.border))),
        child: Row(children: [
          if (back)
            PressFx(
              scale: .88,
              child: IconButton(
                  tooltip: 'رجوع',
                  color: C.text,
                  onPressed: onBack ?? () => Navigator.pop(context),
                  icon: const Icon(Icons.arrow_back)),
            ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: back ? 4 : 12),
              child: Text(
                title,
                textAlign: TextAlign.right,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 20, fontWeight: FontWeight.w800),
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
                  icon: const Icon(Icons.more_vert)),
            ),
        ]),
      );
}

class PressFx extends StatefulWidget {
  const PressFx(
      {super.key, required this.child, this.enabled = true, this.scale = 0.97});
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
                  colors: [Color(0xFF6B9EFF), C.accent])
              : null,
          color: on ? null : C.accent.withValues(alpha: .35),
          boxShadow: on
              ? [
                  BoxShadow(
                      color: C.accent.withValues(alpha: .30),
                      blurRadius: 16,
                      offset: const Offset(0, 6))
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
                color: on ? C.accentEdge : C.accentEdge.withValues(alpha: .25)),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radius)),
            textStyle:
                TextStyle(fontSize: fontSize, fontWeight: FontWeight.w800),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[Icon(icon, size: 20), const SizedBox(width: 8)],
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
                borderRadius: BorderRadius.circular(radius)),
            textStyle:
                TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600),
          ),
          child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: fontSize + 4),
                  SizedBox(width: fontSize >= 16 ? 8 : 6),
                ],
                Text(label),
              ]),
        ),
      ),
    );
  }
}

// ───────── القائمة الجانبية (مطابقة حرفياً لبيان بالعناصر المطلوبة فقط) ─────────
class AppDrawer extends StatelessWidget {
  const AppDrawer({super.key});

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
              children: [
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
                            ? [
                                BoxShadow(
                                  color: C.accent.withValues(alpha: .35),
                                  blurRadius: 8,
                                )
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
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: Row(
              children: [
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
            decoration: _box(C.bg),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _langRow(
                  code: 'ar',
                  flagBytes: _flagAr,
                  label: 'العربية',
                  selected: current != 'en',
                ),
                Container(height: 1, color: C.border),
                _langRow(
                  code: 'en',
                  flagBytes: _flagEn,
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
                  children: [
                    _languagePanel(current),
                    const SizedBox(height: 20),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: _box(C.bg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(children: [
                            ClipOval(
                              child: Image.memory(_appLogo,
                                  width: 52,
                                  height: 52,
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true),
                            ),
                            const SizedBox(width: 12),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(kDrawerBrand,
                                      style: TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.w600)),
                                  SizedBox(height: 2),
                                  Text('قناة التحديثات',
                                      style: TextStyle(
                                          fontSize: 12, color: C.muted)),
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
                                mode: LaunchMode.externalApplication),
                          ),
                        ],
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(4, 24, 4, 8),
                      child: Text('حول التطبيق',
                          style: TextStyle(fontSize: 13, color: C.muted)),
                    ),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: _box(C.bg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(children: [
                            ClipOval(
                              child: Image.memory(_logo,
                                  width: 52,
                                  height: 52,
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true),
                            ),
                            const SizedBox(width: 12),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('بيان',
                                      style: TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.w600)),
                                  SizedBox(height: 2),
                                  Text('شروحات تقنية مبسطة',
                                      style: TextStyle(
                                          fontSize: 12, color: C.muted)),
                                ],
                              ),
                            ),
                          ]),
                          const SizedBox(height: 14),
                          Row(children: [
                            _link(Icons.smart_display_outlined, 'يوتيوب',
                                youtubeUrl),
                            const SizedBox(width: 8),
                            _link(Icons.send_outlined, 'تليجرام', telegramUrl),
                          ]),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}

// ───────── نقطة البداية ─────────
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: C.bg,
    systemNavigationBarIconBrightness: Brightness.light,
  ));
  appLang.value = await NativeBridge.getLang();
  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: kAppTitle,
        theme: ThemeData(
          fontFamily: 'Tajawal',
          brightness: Brightness.dark,
          scaffoldBackgroundColor: C.bg,
          canvasColor: C.surface,
          colorScheme: const ColorScheme.dark(
              primary: C.accent, onPrimary: C.onAccent, surface: C.surface),
          snackBarTheme: SnackBarThemeData(
            backgroundColor: C.surface,
            contentTextStyle: const TextStyle(color: C.text),
            actionTextColor: C.accent,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: const BorderSide(color: C.border)),
          ),
        ),
        builder: (context, child) => Directionality(
          textDirection: TextDirection.rtl,
          child: child!,
        ),
        home: const AuthGate(),
      );
}

// ───────── بوابة التحقق من الجلسة ─────────
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  bool _checking = true;
  String? _token;
  GithubUser? _user;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    try {
      final saved = await NativeBridge.getToken();
      if (saved != null && saved.isNotEmpty) {
        final user = await GithubService.instance.getCurrentUser(saved);
        if (!mounted) return;
        setState(() {
          _token = saved;
          _user = user;
          _checking = false;
        });
        return;
      }
    } on UnauthorizedException {
      await NativeBridge.deleteToken();
    } catch (_) {
      // في حال انقطاع الشبكة أثناء الإقلاع نبقى في شاشة الدخول
    }
    if (!mounted) return;
    setState(() {
      _token = null;
      _user = null;
      _checking = false;
    });
  }

  void _onSignedIn(String token, GithubUser user) {
    setState(() {
      _token = token;
      _user = user;
    });
  }

  Future<void> _onSignedOut() async {
    await NativeBridge.deleteToken();
    if (!mounted) return;
    setState(() {
      _token = null;
      _user = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(strokeWidth: 2.4, color: C.accent),
        ),
      );
    }
    if (_token != null && _user != null) {
      return HomeScreen(
        token: _token!,
        user: _user!,
        onLogout: _onSignedOut,
      );
    }
    return LoginScreen(onSignedIn: _onSignedIn);
  }
}

// ───────── شاشة تسجيل الدخول (Device Flow) ─────────
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.onSignedIn});
  final void Function(String token, GithubUser user) onSignedIn;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _requesting = false;
  DeviceCodeInfo? _device;
  int _pollInterval = 5;
  bool _polling = false;
  String? _statusMsg;
  String? _errorMsg;
  int _sessionGen = 0;

  @override
  void dispose() {
    _sessionGen++;
    super.dispose();
  }

  Future<void> _startDeviceFlow() async {
    final gen = ++_sessionGen;
    setState(() {
      _requesting = true;
      _errorMsg = null;
      _statusMsg = null;
      _device = null;
      _polling = false;
    });
    try {
      final info = await GithubService.instance.requestDeviceCode();
      if (!mounted || gen != _sessionGen) return;
      setState(() {
        _requesting = false;
        _device = info;
        _pollInterval = info.interval < 5 ? 5 : info.interval;
        _polling = true;
        _statusMsg = 'بانتظار تأكيد الدخول من GitHub...';
      });
      unawaited(_pollLoop(gen, info.deviceCode));
    } catch (e) {
      if (!mounted || gen != _sessionGen) return;
      setState(() {
        _requesting = false;
        _errorMsg = e.toString();
      });
    }
  }

  Future<void> _pollLoop(int gen, String deviceCode) async {
    while (mounted && gen == _sessionGen && _polling) {
      await Future<void>.delayed(Duration(seconds: _pollInterval));
      if (!mounted || gen != _sessionGen || !_polling) return;
      try {
        final res = await GithubService.instance.pollDeviceToken(deviceCode);
        if (!mounted || gen != _sessionGen) return;
        switch (res.status) {
          case DevicePollStatus.authorized:
            final token = res.accessToken!;
            setState(() => _statusMsg = 'جارٍ جلب بيانات الحساب...');
            await NativeBridge.saveToken(token);
            final user = await GithubService.instance.getCurrentUser(token);
            if (!mounted || gen != _sessionGen) return;
            _polling = false;
            widget.onSignedIn(token, user);
            return;
          case DevicePollStatus.pending:
            continue;
          case DevicePollStatus.slowDown:
            _pollInterval = res.newInterval ?? (_pollInterval + 5);
            continue;
          case DevicePollStatus.expired:
          case DevicePollStatus.denied:
          case DevicePollStatus.error:
            setState(() {
              _polling = false;
              _statusMsg = null;
              _errorMsg = res.errorMessage ?? 'فشل تسجيل الدخول';
            });
            return;
        }
      } catch (e) {
        if (!mounted || gen != _sessionGen) return;
        setState(() {
          _polling = false;
          _statusMsg = null;
          _errorMsg = e.toString();
        });
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        key: _scaffoldKey,
        endDrawer: const AppDrawer(),
        body: SafeArea(
          child: Column(
            children: [
              Header(
                title: kAppTitle,
                onMenu: () => _scaffoldKey.currentState?.openEndDrawer(),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(20),
                        decoration: _box(C.surface, raised: true),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Center(
                              child: ClipOval(
                                child: Image.memory(
                                  _appLogo,
                                  width: 68,
                                  height: 68,
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            const Text(
                              kAppTitle,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 20, fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'سجّل الدخول بحسابك في GitHub لرفع ملفات السورس مباشرة من هاتفك.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 13.5, color: C.muted, height: 1.5),
                            ),
                            const SizedBox(height: 20),
                            if (_device == null)
                              PButton(
                                label: _requesting
                                    ? 'جارٍ الاتصال...'
                                    : 'تسجيل الدخول بجيت هاب',
                                icon: Icons.login_rounded,
                                onPressed:
                                    _requesting ? null : _startDeviceFlow,
                              ),
                            if (_device != null) ...[
                              const Text(
                                'انسخ هذا الرمز وأدخله في صفحة GitHub:',
                                textAlign: TextAlign.center,
                                style:
                                    TextStyle(fontSize: 13, color: C.muted),
                              ),
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    vertical: 18, horizontal: 14),
                                decoration: _box(C.console),
                                child: SelectableText(
                                  _device!.userCode,
                                  textAlign: TextAlign.center,
                                  textDirection: TextDirection.ltr,
                                  contextMenuBuilder: arContextMenu,
                                  style: mono.copyWith(
                                    fontSize: 28,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 3,
                                    color: C.accent,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 14),
                              Row(children: [
                                Expanded(
                                  child: OButton(
                                    label: 'نسخ',
                                    icon: Icons.copy_rounded,
                                    height: 46,
                                    onPressed: () {
                                      Clipboard.setData(ClipboardData(
                                          text: _device!.userCode));
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(const SnackBar(
                                              content: Text('تم نسخ الرمز')));
                                    },
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: PButton(
                                    label: 'فتح GitHub',
                                    icon: Icons.open_in_new_rounded,
                                    height: 46,
                                    fontSize: 14.5,
                                    onPressed: () => launchUrl(
                                      Uri.parse(_device!.verificationUri),
                                      mode: LaunchMode.externalApplication,
                                    ),
                                  ),
                                ),
                              ]),
                              if (_polling && _statusMsg != null) ...[
                                const SizedBox(height: 16),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2, color: C.accent),
                                    ),
                                    const SizedBox(width: 10),
                                    Flexible(
                                      child: Text(_statusMsg!,
                                          style: const TextStyle(
                                              fontSize: 13, color: C.muted)),
                                    ),
                                  ],
                                ),
                              ],
                              if (!_polling) ...[
                                const SizedBox(height: 14),
                                OButton(
                                  label: 'إعادة المحاولة',
                                  icon: Icons.refresh_rounded,
                                  height: 44,
                                  onPressed: _startDeviceFlow,
                                ),
                              ],
                            ],
                            if (_errorMsg != null) ...[
                              const SizedBox(height: 16),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: C.error.withValues(alpha: .10),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                      color: C.error.withValues(alpha: .45)),
                                ),
                                child: Text(
                                  _errorMsg!,
                                  style: const TextStyle(
                                      fontSize: 13,
                                      color: C.error,
                                      height: 1.45),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
}

// ───────── الشاشة الرئيسية (رفع السورس) ─────────
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.token,
    required this.user,
    required this.onLogout,
  });

  final String token;
  final GithubUser user;
  final Future<void> Function() onLogout;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _repoNameCtrl = TextEditingController();

  String? _zipPath;
  String? _zipName;
  int? _zipSize;
  String? _tempCopiedZip;

  bool _useExistingRepo = false;
  bool _isPrivate = true;

  List<GithubRepo> _repos = const <GithubRepo>[];
  bool _loadingRepos = false;
  GithubRepo? _selectedRepo;

  bool _uploading = false;
  double _progress = 0;
  String _progressLabel = '';
  String? _errorMsg;

  @override
  void initState() {
    super.initState();
    unawaited(_loadRepos());
  }

  @override
  void dispose() {
    _repoNameCtrl.dispose();
    _cleanupTempZip();
    super.dispose();
  }

  void _cleanupTempZip() {
    final p = _tempCopiedZip;
    if (p != null) {
      try {
        final f = File(p);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
      _tempCopiedZip = null;
    }
  }

  Future<void> _handleUnauthorized() async {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('انتهت صلاحية الجلسة، سجّل الدخول مجدداً')),
    );
    await widget.onLogout();
  }

  Future<void> _loadRepos() async {
    setState(() => _loadingRepos = true);
    try {
      final list = await GithubService.instance.listUserRepos(widget.token);
      if (!mounted) return;
      setState(() {
        _repos = list;
        _loadingRepos = false;
        if (_selectedRepo != null) {
          final match = list.where((r) => r.fullName == _selectedRepo!.fullName);
          _selectedRepo = match.isNotEmpty ? match.first : null;
        }
      });
    } on UnauthorizedException {
      await _handleUnauthorized();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingRepos = false;
        _errorMsg = e.toString();
      });
    }
  }

  Future<void> _pickZip() async {
    setState(() => _errorMsg = null);
    try {
      final PlatformFile? f = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const <String>['zip'],
      );
      if (f == null) return;
      if (!f.name.toLowerCase().endsWith('.zip')) {
        setState(() => _errorMsg = 'يرجى اختيار ملف بامتداد .zip فقط');
        return;
      }
      _cleanupTempZip();
      String? resolvedPath = f.path;
      int? size = f.lengthSync() ?? await f.length();
      if (resolvedPath == null || resolvedPath.isEmpty) {
        final bytes = await f.readAsBytes();
        final tmp = File(
            '${Directory.systemTemp.path}/picked_${DateTime.now().millisecondsSinceEpoch}.zip');
        await tmp.writeAsBytes(bytes, flush: true);
        resolvedPath = tmp.path;
        size = bytes.length;
        _tempCopiedZip = resolvedPath;
      }
      if (!mounted) return;
      setState(() {
        _zipPath = resolvedPath;
        _zipName = f.name;
        _zipSize = size;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMsg = 'تعذر اختيار الملف: $e');
    }
  }

  String _fmtSize(int? bytes) {
    if (bytes == null || bytes <= 0) return '';
    if (bytes < 1024) return '$bytes بايت';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} ك.ب';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} م.ب';
  }

  Future<void> _pickRepoDialog() async {
    if (_repos.isEmpty && !_loadingRepos) {
      await _loadRepos();
    }
    if (!mounted) return;
    final picked = await showDialog<GithubRepo>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: C.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: C.borderHi),
        ),
        title: const Text('اختر ريبو موجود',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        content: SizedBox(
          width: double.maxFinite,
          height: 360,
          child: _repos.isEmpty
              ? const Center(
                  child: Text('لا توجد ريبوهات متاحة',
                      style: TextStyle(color: C.muted)))
              : ListView.separated(
                  itemCount: _repos.length,
                  separatorBuilder: (_, __) =>
                      Container(height: 1, color: C.border),
                  itemBuilder: (_, i) {
                    final r = _repos[i];
                    final sel = _selectedRepo?.fullName == r.fullName;
                    return InkWell(
                      onTap: () => Navigator.pop(ctx, r),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            vertical: 12, horizontal: 6),
                        child: Row(children: [
                          Icon(
                            r.isPrivate
                                ? Icons.lock_outline_rounded
                                : Icons.public_rounded,
                            size: 18,
                            color: sel ? C.accent : C.muted,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  r.fullName,
                                  textDirection: TextDirection.ltr,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight:
                                        sel ? FontWeight.w800 : FontWeight.w600,
                                    color: sel ? C.accent : C.text,
                                  ),
                                ),
                                Text(
                                  'الفرع: ${r.defaultBranch}',
                                  style: const TextStyle(
                                      fontSize: 11.5, color: C.dim),
                                ),
                              ],
                            ),
                          ),
                          if (sel)
                            const Icon(Icons.check_circle_rounded,
                                color: C.accent, size: 18),
                        ]),
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedRepo = picked;
        _errorMsg = null;
      });
    }
  }

  Future<void> _startUpload() async {
    if (_zipPath == null || _zipPath!.isEmpty) {
      setState(() => _errorMsg = 'يرجى اختيار ملف ZIP أولاً');
      return;
    }
    if (_useExistingRepo) {
      if (_selectedRepo == null) {
        setState(() => _errorMsg = 'يرجى اختيار ريبو من القائمة');
        return;
      }
    } else {
      if (_repoNameCtrl.text.trim().isEmpty) {
        setState(() => _errorMsg = 'يرجى إدخال اسم الريبو الجديد');
        return;
      }
    }

    setState(() {
      _uploading = true;
      _progress = 0.02;
      _progressLabel = 'جارٍ تجهيز الرفع...';
      _errorMsg = null;
    });

    try {
      final result = await GithubService.instance.uploadZip(
        token: widget.token,
        zipPath: _zipPath!,
        existingRepo: _useExistingRepo ? _selectedRepo : null,
        newRepoName: _useExistingRepo ? null : _repoNameCtrl.text.trim(),
        isPrivate: _isPrivate,
        onProgress: (p, label) {
          if (!mounted) return;
          setState(() {
            _progress = p;
            _progressLabel = label;
          });
        },
      );
      if (!mounted) return;
      setState(() => _uploading = false);
      unawaited(_loadRepos());
      await Navigator.push<void>(
        context,
        smooth(BuildResultScreen(
          token: widget.token,
          result: result,
          onUnauthorized: _handleUnauthorized,
        )),
      );
    } on UnauthorizedException {
      if (mounted) setState(() => _uploading = false);
      await _handleUnauthorized();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _errorMsg = e.toString();
      });
    }
  }

  Widget _segChoice({
    required String leftLabel,
    required String rightLabel,
    required bool leftSelected,
    required ValueChanged<bool> onChanged,
  }) =>
      Container(
        decoration: _box(C.bg),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Expanded(
              child: Material(
                color: leftSelected
                    ? C.accent.withValues(alpha: .16)
                    : Colors.transparent,
                child: InkWell(
                  onTap: _uploading ? null : () => onChanged(true),
                  child: SizedBox(
                    height: 44,
                    child: Center(
                      child: Text(
                        leftLabel,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight:
                              leftSelected ? FontWeight.w800 : FontWeight.w600,
                          color: leftSelected ? C.accent : C.muted,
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
                color: !leftSelected
                    ? C.accent.withValues(alpha: .16)
                    : Colors.transparent,
                child: InkWell(
                  onTap: _uploading ? null : () => onChanged(false),
                  child: SizedBox(
                    height: 44,
                    child: Center(
                      child: Text(
                        rightLabel,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight:
                              !leftSelected ? FontWeight.w800 : FontWeight.w600,
                          color: !leftSelected ? C.accent : C.muted,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        key: _scaffoldKey,
        endDrawer: const AppDrawer(),
        body: SafeArea(
          child: Column(
            children: [
              Header(
                title: kAppTitle,
                onMenu: () => _scaffoldKey.currentState?.openEndDrawer(),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // بطاقة حساب GitHub
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: _box(C.surface, raised: true),
                        child: Row(children: [
                          ClipOval(
                            child: widget.user.avatarUrl.isNotEmpty
                                ? Image.network(
                                    widget.user.avatarUrl,
                                    width: 46,
                                    height: 46,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => Container(
                                      width: 46,
                                      height: 46,
                                      color: C.bg,
                                      child: const Icon(Icons.person_rounded,
                                          color: C.muted),
                                    ),
                                  )
                                : Container(
                                    width: 46,
                                    height: 46,
                                    color: C.bg,
                                    child: const Icon(Icons.person_rounded,
                                        color: C.muted),
                                  ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.user.name.isNotEmpty
                                      ? widget.user.name
                                      : widget.user.login,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800),
                                ),
                                Text(
                                  '@${widget.user.login}',
                                  textDirection: TextDirection.ltr,
                                  style: const TextStyle(
                                      fontSize: 12.5, color: C.muted),
                                ),
                              ],
                            ),
                          ),
                          OButton(
                            label: 'تسجيل خروج',
                            icon: Icons.logout_rounded,
                            accent: false,
                            height: 38,
                            fontSize: 13,
                            padding:
                                const EdgeInsets.symmetric(horizontal: 10),
                            onPressed:
                                _uploading ? null : () => widget.onLogout(),
                          ),
                        ]),
                      ),
                      const SizedBox(height: 14),

                      // بطاقة اختيار ملف ZIP
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: _box(C.surface, raised: true),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text('ملف السورس (ZIP)',
                                style: TextStyle(
                                    fontSize: 15, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 10),
                            OButton(
                              label: _zipName == null
                                  ? 'اختيار ملف ZIP'
                                  : 'تغيير ملف ZIP',
                              icon: Icons.folder_zip_outlined,
                              height: 46,
                              onPressed: _uploading ? null : _pickZip,
                            ),
                            if (_zipName != null) ...[
                              const SizedBox(height: 10),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 10),
                                decoration: _box(C.bg),
                                child: Row(children: [
                                  const Icon(Icons.archive_outlined,
                                      color: C.accent, size: 20),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      _zipName!,
                                      textDirection: TextDirection.ltr,
                                      textAlign: TextAlign.right,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  if (_zipSize != null && _zipSize! > 0) ...[
                                    const SizedBox(width: 8),
                                    Text(
                                      _fmtSize(_zipSize),
                                      style: const TextStyle(
                                          fontSize: 12, color: C.muted),
                                    ),
                                  ],
                                ]),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // بطاقة الريبو (جديد أو موجود)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: _box(C.surface, raised: true),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text('الوجهة على GitHub',
                                style: TextStyle(
                                    fontSize: 15, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 10),
                            _segChoice(
                              leftLabel: 'ريبو جديد',
                              rightLabel: 'ريبو موجود',
                              leftSelected: !_useExistingRepo,
                              onChanged: (isNew) {
                                setState(() {
                                  _useExistingRepo = !isNew;
                                  _errorMsg = null;
                                });
                              },
                            ),
                            const SizedBox(height: 12),
                            if (!_useExistingRepo) ...[
                              TextField(
                                controller: _repoNameCtrl,
                                enabled: !_uploading,
                                textDirection: TextDirection.ltr,
                                contextMenuBuilder: arContextMenu,
                                decoration: InputDecoration(
                                  hintText: 'اسم الريبو',
                                  hintStyle:
                                      const TextStyle(color: C.dim, fontSize: 14),
                                  filled: true,
                                  fillColor: C.bg,
                                  border: _ob,
                                  enabledBorder: _ob,
                                  focusedBorder: _obFocus,
                                  contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 14, vertical: 14),
                                ),
                              ),
                              const SizedBox(height: 12),
                              _segChoice(
                                leftLabel: 'خاص',
                                rightLabel: 'عام',
                                leftSelected: _isPrivate,
                                onChanged: (priv) =>
                                    setState(() => _isPrivate = priv),
                              ),
                            ] else ...[
                              Row(children: [
                                Expanded(
                                  child: InkWell(
                                    onTap: _uploading ? null : _pickRepoDialog,
                                    borderRadius: BorderRadius.circular(10),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 12, vertical: 13),
                                      decoration: _box(C.bg),
                                      child: Row(children: [
                                        Icon(
                                          _selectedRepo?.isPrivate == true
                                              ? Icons.lock_outline_rounded
                                              : Icons.book_outlined,
                                          size: 18,
                                          color: _selectedRepo != null
                                              ? C.accent
                                              : C.muted,
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            _selectedRepo?.fullName ??
                                                (_loadingRepos
                                                    ? 'جارٍ تحميل الريبوهات...'
                                                    : 'اختر ريبو من القائمة'),
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 14,
                                              color: _selectedRepo != null
                                                  ? C.text
                                                  : C.muted,
                                            ),
                                          ),
                                        ),
                                        const Icon(
                                            Icons.keyboard_arrow_down_rounded,
                                            color: C.muted),
                                      ]),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                SizedBox(
                                  height: 48,
                                  width: 48,
                                  child: OutlinedButton(
                                    onPressed: (_uploading || _loadingRepos)
                                        ? null
                                        : _loadRepos,
                                    style: OutlinedButton.styleFrom(
                                      padding: EdgeInsets.zero,
                                      side: const BorderSide(color: C.border),
                                      backgroundColor: C.bg,
                                      shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(10)),
                                    ),
                                    child: _loadingRepos
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                color: C.accent),
                                          )
                                        : const Icon(Icons.refresh_rounded,
                                            color: C.text, size: 20),
                                  ),
                                ),
                              ]),
                            ],
                          ],
                        ),
                      ),

                      // شريط التقدم أثناء الرفع
                      if (_uploading) ...[
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: _box(C.surface),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(children: [
                                Expanded(
                                  child: Text(_progressLabel,
                                      style: const TextStyle(
                                          fontSize: 13.5, color: C.text)),
                                ),
                                Text(
                                  '${(_progress * 100).round()}%',
                                  textDirection: TextDirection.ltr,
                                  style: const TextStyle(
                                      fontSize: 13,
                                      color: C.accent,
                                      fontWeight: FontWeight.w700),
                                ),
                              ]),
                              const SizedBox(height: 10),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: _progress.clamp(0.0, 1.0),
                                  minHeight: 6,
                                  backgroundColor: C.border,
                                  color: C.accent,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],

                      if (_errorMsg != null) ...[
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: C.error.withValues(alpha: .10),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                                color: C.error.withValues(alpha: .45)),
                          ),
                          child: SelectableText(
                            _errorMsg!,
                            contextMenuBuilder: arContextMenu,
                            style: const TextStyle(
                                fontSize: 13, color: C.error, height: 1.45),
                          ),
                        ),
                      ],

                      const SizedBox(height: 18),
                      PButton(
                        label: _uploading ? 'جارٍ الرفع...' : 'رفع',
                        icon: Icons.cloud_upload_outlined,
                        onPressed: _uploading ? null : _startUpload,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
}

// ───────── شاشة نتيجة البناء ─────────
class BuildResultScreen extends StatefulWidget {
  const BuildResultScreen({
    super.key,
    required this.token,
    required this.result,
    required this.onUnauthorized,
  });

  final String token;
  final UploadResult result;
  final Future<void> Function() onUnauthorized;

  @override
  State<BuildResultScreen> createState() => _BuildResultScreenState();
}

class _BuildResultScreenState extends State<BuildResultScreen> {
  bool _noWorkflow = false;
  bool _searchingRun = true;
  bool _busyAction = false;
  bool _deleted = false;

  WorkflowRunInfo? _run;
  FailedJobInfo? _failedJob;
  String? _errorMsg;
  int _pollGen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_startMonitoring());
  }

  @override
  void dispose() {
    _pollGen++;
    super.dispose();
  }

  Future<void> _on401() async {
    _pollGen++;
    if (mounted) Navigator.pop(context);
    await widget.onUnauthorized();
  }

  Future<void> _startMonitoring() async {
    final gen = ++_pollGen;
    setState(() {
      _noWorkflow = false;
      _searchingRun = true;
      _deleted = false;
      _run = null;
      _failedJob = null;
      _errorMsg = null;
    });

    try {
      // إذا لم يحتوِ الـ ZIP على ملف بناء ولم توجد أي workflows في الريبو، نعرض الرسالة مباشرة
      if (!widget.result.hasUploadedWorkflow) {
        final hasWf = await GithubService.instance.hasWorkflows(
          widget.token,
          widget.result.owner,
          widget.result.repo,
        );
        if (!mounted || gen != _pollGen) return;
        if (!hasWf) {
          setState(() {
            _searchingRun = false;
            _noWorkflow = true;
          });
          return;
        }
      }

      // أعد المحاولة كل 5 ثوانٍ لمدة 60 ثانية حتى تظهر التشغيلة
      WorkflowRunInfo? found;
      for (var i = 0; i < 12; i++) {
        if (!mounted || gen != _pollGen) return;
        found = await GithubService.instance.findRunForCommit(
          widget.token,
          widget.result.owner,
          widget.result.repo,
          widget.result.commitSha,
        );
        if (found != null) break;
        if (i < 11) {
          await Future<void>.delayed(const Duration(seconds: 5));
        }
      }
      if (!mounted || gen != _pollGen) return;

      if (found == null) {
        setState(() {
          _searchingRun = false;
          _noWorkflow = true;
        });
        return;
      }

      setState(() {
        _searchingRun = false;
        _run = found;
      });
      await _trackRun(gen, found);
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted || gen != _pollGen) return;
      setState(() {
        _searchingRun = false;
        _errorMsg = e.toString();
      });
    }
  }

  Future<void> _trackRun(int gen, WorkflowRunInfo initial) async {
    var current = initial;
    while (mounted && gen == _pollGen && !current.isCompleted) {
      await Future<void>.delayed(const Duration(seconds: 5));
      if (!mounted || gen != _pollGen) return;
      try {
        current = await GithubService.instance.getRun(
          widget.token,
          widget.result.owner,
          widget.result.repo,
          current.id,
        );
        if (!mounted || gen != _pollGen) return;
        setState(() => _run = current);
      } on UnauthorizedException {
        await _on401();
        return;
      } catch (e) {
        if (!mounted || gen != _pollGen) return;
        setState(() => _errorMsg = e.toString());
        return;
      }
    }
    if (!mounted || gen != _pollGen) return;
    if (current.isFailed) {
      await _loadFailedLogs(gen, current.id);
    }
  }

  Future<void> _loadFailedLogs(int gen, int runId) async {
    try {
      final info = await GithubService.instance.getFailedJobDetails(
        widget.token,
        widget.result.owner,
        widget.result.repo,
        runId,
      );
      if (!mounted || gen != _pollGen) return;
      setState(() => _failedJob = info);
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted || gen != _pollGen) return;
      setState(() => _errorMsg = e.toString());
    }
  }

  Future<void> _refreshBuild() async {
    if (_busyAction) return;
    if (_run == null) {
      await _startMonitoring();
      return;
    }
    final gen = ++_pollGen;
    setState(() {
      _busyAction = true;
      _errorMsg = null;
    });
    try {
      final updated = await GithubService.instance.getRun(
        widget.token,
        widget.result.owner,
        widget.result.repo,
        _run!.id,
      );
      if (!mounted || gen != _pollGen) return;
      setState(() {
        _run = updated;
        _busyAction = false;
        if (!updated.isFailed) _failedJob = null;
      });
      if (!updated.isCompleted) {
        unawaited(_trackRun(gen, updated));
      } else if (updated.isFailed) {
        await _loadFailedLogs(gen, updated.id);
      }
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted || gen != _pollGen) return;
      setState(() {
        _busyAction = false;
        _errorMsg = e.toString();
      });
    }
  }

  Future<void> _rerunBuild() async {
    final run = _run;
    if (_busyAction || run == null) return;
    final gen = ++_pollGen;
    setState(() {
      _busyAction = true;
      _errorMsg = null;
      _failedJob = null;
    });
    try {
      await GithubService.instance.rerunWorkflow(
        widget.token,
        widget.result.owner,
        widget.result.repo,
        run.id,
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      final updated = await GithubService.instance.getRun(
        widget.token,
        widget.result.owner,
        widget.result.repo,
        run.id,
      );
      if (!mounted || gen != _pollGen) return;
      setState(() {
        _run = updated;
        _busyAction = false;
      });
      unawaited(_trackRun(gen, updated));
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted || gen != _pollGen) return;
      setState(() {
        _busyAction = false;
        _errorMsg = e.toString();
      });
    }
  }

  Future<void> _deleteBuild() async {
    final run = _run;
    if (_busyAction || run == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: C.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: C.borderHi),
        ),
        title: const Text('تأكيد الحذف',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        content: const Text('هل تريد حذف هذه التشغيلة من GitHub Actions؟',
            style: TextStyle(fontSize: 14, color: C.muted)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: C.error),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    _pollGen++;
    setState(() {
      _busyAction = true;
      _errorMsg = null;
    });
    try {
      await GithubService.instance.deleteWorkflowRun(
        widget.token,
        widget.result.owner,
        widget.result.repo,
        run.id,
      );
      if (!mounted) return;
      setState(() {
        _busyAction = false;
        _deleted = true;
        _run = null;
        _failedJob = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حذف البناء بنجاح')),
      );
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busyAction = false;
        _errorMsg = e.toString();
      });
    }
  }

  ({String label, Color color, IconData icon, bool spinning}) _statusMeta() {
    if (_deleted) {
      return (
        label: 'تم حذف البناء',
        color: C.muted,
        icon: Icons.delete_outline_rounded,
        spinning: false,
      );
    }
    if (_searchingRun) {
      return (
        label: 'في الانتظار',
        color: C.warn,
        icon: Icons.schedule_rounded,
        spinning: true,
      );
    }
    final r = _run;
    if (r == null) {
      return (
        label: 'لا يوجد ملف بناء في المشروع',
        color: C.muted,
        icon: Icons.info_outline_rounded,
        spinning: false,
      );
    }
    if (r.isSuccess) {
      return (
        label: 'نجح',
        color: C.ok,
        icon: Icons.check_circle_rounded,
        spinning: false,
      );
    }
    if (r.isFailed) {
      return (
        label: 'فشل',
        color: C.error,
        icon: Icons.error_outline_rounded,
        spinning: false,
      );
    }
    if (r.status == 'in_progress') {
      return (
        label: 'قيد التشغيل',
        color: C.accent,
        icon: Icons.play_circle_outline_rounded,
        spinning: true,
      );
    }
    return (
      label: 'في الانتظار',
      color: C.warn,
      icon: Icons.schedule_rounded,
      spinning: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final meta = _statusMeta();
    final shortSha = widget.result.commitSha.length > 7
        ? widget.result.commitSha.substring(0, 7)
        : widget.result.commitSha;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const Header(title: 'نتيجة البناء', back: true),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // ملخص الرفع
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: _box(C.surface, raised: true),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${widget.result.owner}/${widget.result.repo}',
                            textDirection: TextDirection.ltr,
                            style: mono.copyWith(
                                fontSize: 15, fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'تم رفع ${widget.result.uploadedCount} ملف على الفرع ${widget.result.branch} ($shortSha)',
                            style:
                                const TextStyle(fontSize: 13, color: C.muted),
                          ),
                        ],
                      ),
                    ),

                    // الملفات المتجاهلة (> 100MB)
                    if (widget.result.skippedLarge.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: C.warn.withValues(alpha: .10),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: C.warn.withValues(alpha: .45)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'تم تجاهل الملفات الأكبر من 100MB:',
                              style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: C.warn),
                            ),
                            const SizedBox(height: 6),
                            for (final p in widget.result.skippedLarge)
                              Text(
                                '• $p',
                                textDirection: TextDirection.ltr,
                                style: const TextStyle(
                                    fontSize: 12, color: C.text),
                              ),
                          ],
                        ),
                      ),
                    ],

                    const SizedBox(height: 14),

                    // بطاقة حالة البناء
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: _box(C.surface, raised: true),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_noWorkflow)
                            const Row(
                              children: [
                                Icon(Icons.info_outline_rounded,
                                    color: C.muted, size: 22),
                                SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    'لا يوجد ملف بناء في المشروع',
                                    style: TextStyle(
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w700,
                                        color: C.text),
                                  ),
                                ),
                              ],
                            )
                          else ...[
                            Row(children: [
                              if (meta.spinning)
                                SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2.2, color: meta.color),
                                )
                              else
                                Icon(meta.icon, color: meta.color, size: 24),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  meta.label,
                                  style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w800,
                                    color: meta.color,
                                  ),
                                ),
                              ),
                            ]),
                            if (_searchingRun) ...[
                              const SizedBox(height: 8),
                              const Text(
                                'جارٍ البحث عن التشغيلة المرتبطة بالرفع...',
                                style:
                                    TextStyle(fontSize: 13, color: C.muted),
                              ),
                            ],
                            if (_run != null && _run!.isSuccess) ...[
                              const SizedBox(height: 12),
                              const Text(
                                'اكتمل البناء بنجاح على GitHub Actions.',
                                style: TextStyle(fontSize: 14, color: C.text),
                              ),
                              if (_run!.htmlUrl.isNotEmpty) ...[
                                const SizedBox(height: 12),
                                PButton(
                                  label: 'فتح رابط التشغيلة',
                                  icon: Icons.open_in_new_rounded,
                                  height: 46,
                                  fontSize: 14.5,
                                  onPressed: () => launchUrl(
                                    Uri.parse(_run!.htmlUrl),
                                    mode: LaunchMode.externalApplication,
                                  ),
                                ),
                              ],
                            ],
                            if (_run != null && _run!.isFailed) ...[
                              const SizedBox(height: 12),
                              if (_failedJob == null)
                                const Row(children: [
                                  SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2, color: C.error),
                                  ),
                                  SizedBox(width: 8),
                                  Text('جارٍ جلب تفاصيل الخطأ واللوج...',
                                      style: TextStyle(
                                          fontSize: 13, color: C.muted)),
                                ])
                              else ...[
                                Text(
                                  'الخطوة الفاشلة: ${_failedJob!.stepName}',
                                  style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: C.error),
                                ),
                                const SizedBox(height: 10),
                                Container(
                                  constraints:
                                      const BoxConstraints(maxHeight: 280),
                                  padding: const EdgeInsets.all(10),
                                  decoration: _box(C.console),
                                  child: SingleChildScrollView(
                                    child: SelectableText(
                                      _failedJob!.last40Lines,
                                      textDirection: TextDirection.ltr,
                                      contextMenuBuilder: arContextMenu,
                                      style: mono.copyWith(fontSize: 12),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                OButton(
                                  label: 'نسخ الخطأ',
                                  icon: Icons.copy_rounded,
                                  height: 42,
                                  onPressed: () {
                                    final text =
                                        'الخطوة الفاشلة: ${_failedJob!.stepName}\n\n${_failedJob!.last40Lines}';
                                    Clipboard.setData(
                                        ClipboardData(text: text));
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                          content: Text('تم نسخ الخطأ')),
                                    );
                                  },
                                ),
                              ],
                            ],
                          ],
                        ],
                      ),
                    ),

                    if (_errorMsg != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: C.error.withValues(alpha: .10),
                          borderRadius: BorderRadius.circular(10),
                          border:
                              Border.all(color: C.error.withValues(alpha: .45)),
                        ),
                        child: SelectableText(
                          _errorMsg!,
                          contextMenuBuilder: arContextMenu,
                          style: const TextStyle(
                              fontSize: 13, color: C.error, height: 1.45),
                        ),
                      ),
                    ],

                    const SizedBox(height: 16),

                    // ثلاثة أزرار فقط: تحديث البناء، صنع بناء جديد، حذف بناء
                    if (!_noWorkflow) ...[
                      OButton(
                        label: 'تحديث البناء',
                        icon: Icons.refresh_rounded,
                        height: 46,
                        onPressed: _busyAction ? null : _refreshBuild,
                      ),
                      const SizedBox(height: 10),
                      OButton(
                        label: 'صنع بناء جديد',
                        icon: Icons.replay_rounded,
                        height: 46,
                        onPressed:
                            (_busyAction || _run == null) ? null : _rerunBuild,
                      ),
                      const SizedBox(height: 10),
                      OButton(
                        label: 'حذف بناء',
                        icon: Icons.delete_outline_rounded,
                        danger: true,
                        height: 46,
                        onPressed:
                            (_busyAction || _run == null) ? null : _deleteBuild,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
