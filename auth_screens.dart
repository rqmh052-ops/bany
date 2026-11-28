import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'github_service.dart';
import 'home_screen.dart';
import 'theme.dart';

// ───────── بوابة التحقق من الجلسة ─────────
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> with WidgetsBindingObserver {
  bool _checking = true;
  bool _needsRetry = false; // يوجد توكن محفوظ لكن لا اتصال ولا بيانات محلية
  String? _token;
  GithubUser? _user;
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ConnectionMonitor.instance.restored.addListener(_onRestored);
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    ConnectionMonitor.instance.restored.removeListener(_onRestored);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        !ConnectionMonitor.instance.online.value) {
      unawaited(ConnectionMonitor.instance.probeNow());
    }
  }

  void _onRestored() {
    if (_needsRetry && mounted) unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    _retryTimer?.cancel();
    if (mounted) {
      setState(() {
        _checking = true;
        _needsRetry = false;
      });
    }
    String? saved;
    try {
      saved = await NativeBridge.getToken();
    } catch (_) {}
    if (saved != null && saved.isNotEmpty) {
      try {
        final user = await GithubService.instance.getCurrentUser(saved);
        unawaited(LocalCache.write('user', user.toJson()));
        if (!mounted) return;
        setState(() {
          _token = saved;
          _user = user;
          _checking = false;
        });
        return;
      } on UnauthorizedException {
        await NativeBridge.deleteToken();
        await LocalCache.clearAll();
      } catch (_) {
        // لا اتصال: ندخل ببيانات الحساب المحفوظة محلياً بدل إظهار شاشة الدخول
        final cached = await LocalCache.read('user');
        if (!mounted) return;
        if (cached is Map<String, dynamic>) {
          setState(() {
            _token = saved;
            _user = GithubUser.fromJson(cached);
            _checking = false;
          });
          return;
        }
        setState(() {
          _token = null;
          _user = null;
          _checking = false;
          _needsRetry = true;
        });
        _retryTimer = Timer(const Duration(seconds: 6), () {
          if (mounted && _needsRetry) unawaited(_bootstrap());
        });
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      _token = null;
      _user = null;
      _checking = false;
    });
  }

  void _onSignedIn(String token, GithubUser user) {
    unawaited(LocalCache.write('user', user.toJson()));
    setState(() {
      _token = token;
      _user = user;
    });
  }

  Future<void> _onSignedOut() async {
    await NativeBridge.deleteToken();
    await LocalCache.clearAll();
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
    if (_needsRetry) {
      return Scaffold(
        body: SafeArea(
          child: Column(children: <Widget>[
            const ConnectionBanner(),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Image.memory(appLogoBytes,
                          width: 90, height: 90, fit: BoxFit.contain),
                      const SizedBox(height: 18),
                      const Text(
                        'تعذر الاتصال بالإنترنت',
                        style: TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'أنت مسجّل الدخول، سنكمل تلقائياً عند عودة الاتصال.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 13.5, color: C.muted, height: 1.5),
                      ),
                      const SizedBox(height: 20),
                      OButton(
                        label: 'إعادة المحاولة',
                        icon: Icons.refresh_rounded,
                        height: 46,
                        onPressed: _bootstrap,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ]),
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

// ───────── شاشة تسجيل الدخول (كود واحد ثابت طوال الصلاحية) ─────────
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.onSignedIn});
  final void Function(String token, GithubUser user) onSignedIn;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> with WidgetsBindingObserver {
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  bool _initializing = true;
  bool _requesting = false;
  DeviceCodeInfo? _device;
  int _pollInterval = 5;
  bool _polling = false;
  bool _pollInFlight = false;
  bool _expired = false;
  int _remainingSeconds = 0;

  String? _statusMsg;
  String? _errorMsg;
  Timer? _countdownTimer;
  Timer? _pollTimer;
  int _sessionGen = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restoreSavedFlow());
  }

  @override
  void dispose() {
    _sessionGen++;
    _stopTimers();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _stopTimers() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final dev = _device;
      if (dev != null && _polling) {
        _syncRemaining();
        if (!_expired && !_pollInFlight) {
          _pollTimer?.cancel();
          unawaited(_pollOnce(_sessionGen));
        }
      }
    }
  }

  Future<void> _restoreSavedFlow() async {
    final saved = await NativeBridge.getDeviceFlow();
    if (!mounted) return;
    if (saved != null && !saved.isExpired) {
      final gen = ++_sessionGen;
      setState(() {
        _initializing = false;
        _device = saved;
        _pollInterval = saved.interval < 5 ? 5 : saved.interval;
        _polling = true;
        _expired = false;
        _errorMsg = null;
        _statusMsg = 'بانتظار تأكيد الدخول من GitHub...';
      });
      _startCountdown();
      _scheduleNextPoll(gen, immediate: true);
      return;
    }
    if (saved != null && saved.isExpired) {
      await NativeBridge.clearDeviceFlow();
    }
    if (!mounted) return;
    setState(() => _initializing = false);
  }

  void _syncRemaining() {
    final dev = _device;
    if (dev == null) return;
    final leftMs = dev.expiresAtMs - DateTime.now().millisecondsSinceEpoch;
    final leftSec = leftMs <= 0 ? 0 : (leftMs / 1000).ceil();
    if (leftSec <= 0) {
      _handleExpired();
    } else if (mounted && _remainingSeconds != leftSec) {
      setState(() => _remainingSeconds = leftSec);
    }
  }

  void _startCountdown() {
    _countdownTimer?.cancel();
    _syncRemaining();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _syncRemaining();
    });
  }

  void _handleExpired() {
    _stopTimers();
    unawaited(NativeBridge.clearDeviceFlow());
    if (!mounted) return;
    setState(() {
      _polling = false;
      _expired = true;
      _remainingSeconds = 0;
      _statusMsg = null;
      _errorMsg = 'انتهت صلاحية الرمز، اضغط «تجديد الكود» للمتابعة';
    });
  }

  void _scheduleNextPoll(int gen, {bool immediate = false}) {
    _pollTimer?.cancel();
    if (!_polling || _expired || gen != _sessionGen) return;
    final delay = immediate ? Duration.zero : Duration(seconds: _pollInterval);
    _pollTimer = Timer(delay, () {
      if (!mounted || gen != _sessionGen || !_polling || _expired) return;
      unawaited(_pollOnce(gen));
    });
  }

  Future<void> _requestNewCode() async {
    final gen = ++_sessionGen;
    _stopTimers();
    await NativeBridge.clearDeviceFlow();
    if (!mounted || gen != _sessionGen) return;
    setState(() {
      _requesting = true;
      _errorMsg = null;
      _statusMsg = null;
      _device = null;
      _polling = false;
      _expired = false;
      _remainingSeconds = 0;
    });
    try {
      final info = await GithubService.instance.requestDeviceCode();
      await NativeBridge.saveDeviceFlow(info);
      if (!mounted || gen != _sessionGen) return;
      setState(() {
        _requesting = false;
        _device = info;
        _pollInterval = info.interval < 5 ? 5 : info.interval;
        _polling = true;
        _expired = false;
        _statusMsg = 'بانتظار تأكيد الدخول من GitHub...';
      });
      _startCountdown();
      _scheduleNextPoll(gen);
    } catch (e) {
      if (!mounted || gen != _sessionGen) return;
      setState(() {
        _requesting = false;
        _errorMsg = e.toString();
      });
    }
  }

  Future<void> _pollOnce(int gen) async {
    final dev = _device;
    if (dev == null || !_polling || _pollInFlight || gen != _sessionGen) return;
    if (dev.isExpired) {
      _handleExpired();
      return;
    }
    _pollInFlight = true;
    try {
      final res = await GithubService.instance.pollDeviceToken(dev.deviceCode);
      if (!mounted || gen != _sessionGen) return;
      switch (res.status) {
        case DevicePollStatus.authorized:
          _stopTimers();
          final token = res.accessToken!;
          setState(() => _statusMsg = 'جارٍ جلب بيانات الحساب...');
          await NativeBridge.saveToken(token);
          await NativeBridge.clearDeviceFlow();
          final user = await GithubService.instance.getCurrentUser(token);
          if (!mounted || gen != _sessionGen) return;
          _polling = false;
          widget.onSignedIn(token, user);
          return;
        case DevicePollStatus.pending:
          if (_errorMsg != null) setState(() => _errorMsg = null);
          _scheduleNextPoll(gen);
          return;
        case DevicePollStatus.slowDown:
          final nextInt = res.newInterval ?? (_pollInterval + 5);
          _pollInterval = nextInt < 5 ? 5 : nextInt;
          final updated = DeviceCodeInfo(
            deviceCode: dev.deviceCode,
            userCode: dev.userCode,
            verificationUri: dev.verificationUri,
            interval: _pollInterval,
            expiresAtMs: dev.expiresAtMs,
          );
          _device = updated;
          unawaited(NativeBridge.saveDeviceFlow(updated));
          _scheduleNextPoll(gen);
          return;
        case DevicePollStatus.expired:
          _handleExpired();
          return;
        case DevicePollStatus.denied:
          _stopTimers();
          await NativeBridge.clearDeviceFlow();
          if (!mounted || gen != _sessionGen) return;
          setState(() {
            _polling = false;
            _expired = true;
            _statusMsg = null;
            _errorMsg = res.errorMessage ?? 'تم رفض صلاحية الدخول من GitHub';
          });
          return;
        case DevicePollStatus.error:
          // خطأ مؤقت بالشبكة: نكمل الاستطلاع بعد الفاصل الزمني بدون مسح الكود
          if (!mounted || gen != _sessionGen) return;
          setState(() => _errorMsg = res.errorMessage);
          _scheduleNextPoll(gen);
          return;
      }
    } catch (e) {
      if (!mounted || gen != _sessionGen) return;
      setState(() => _errorMsg = e.toString());
      _scheduleNextPoll(gen);
    } finally {
      _pollInFlight = false;
    }
  }

  String _formatCountdown(int totalSec) {
    final m = (totalSec ~/ 60).toString().padLeft(2, '0');
    final s = (totalSec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _openGithubAndCopy() async {
    final dev = _device;
    if (dev == null) return;
    await Clipboard.setData(ClipboardData(text: dev.userCode));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم نسخ الكود تلقائياً وجارٍ فتح GitHub')),
      );
    }
    await launchUrl(
      Uri.parse(dev.verificationUri),
      mode: LaunchMode.externalApplication,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        key: _scaffoldKey,
        endDrawer: const AppDrawer(),
        body: SafeArea(
          child: Column(
            children: <Widget>[
              Header(
                title: kAppTitle,
                onMenu: () => _scaffoldKey.currentState?.openEndDrawer(),
              ),
              const ConnectionBanner(),
              Expanded(
                child: _initializing
                    ? const Center(
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: C.accent),
                      )
                    : SingleChildScrollView(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            const SizedBox(height: 16),
                            Container(
                              padding: const EdgeInsets.all(20),
                              decoration: boxDeco(C.surface, raised: true),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  Center(
                                    child: Image.memory(
                                      appLogoBytes,
                                      width: 104,
                                      height: 104,
                                      fit: BoxFit.contain,
                                      filterQuality: FilterQuality.high,
                                      gaplessPlayback: true,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  const Text(
                                    kStudioName,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 21,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  const Text(
                                    'سجّل الدخول بحسابك في GitHub لرفع مشاريعك ومتابعة البناء مباشرة من هاتفك.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      color: C.muted,
                                      height: 1.5,
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                  if (_device == null)
                                    PButton(
                                      label: _requesting
                                          ? 'جارٍ الاتصال...'
                                          : 'تسجيل الدخول بجيت هاب',
                                      icon: Icons.login_rounded,
                                      onPressed:
                                          _requesting ? null : _requestNewCode,
                                    ),
                                  if (_device != null) ...<Widget>[
                                    const Text(
                                      'أدخل هذا الكود في صفحة GitHub:',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                          fontSize: 13, color: C.muted),
                                    ),
                                    const SizedBox(height: 12),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 18, horizontal: 14),
                                      decoration: boxDeco(C.console),
                                      child: SelectableText(
                                        _device!.userCode,
                                        textAlign: TextAlign.center,
                                        textDirection: TextDirection.ltr,
                                        contextMenuBuilder: arContextMenu,
                                        style: mono.copyWith(
                                          fontSize: 28,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 3,
                                          color: _expired ? C.dim : C.accent,
                                        ),
                                      ),
                                    ),
                                    if (!_expired) ...<Widget>[
                                      const SizedBox(height: 10),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: <Widget>[
                                          const Icon(Icons.timer_outlined,
                                              size: 16, color: C.muted),
                                          const SizedBox(width: 6),
                                          Text(
                                            'صالح لمدة: ${_formatCountdown(_remainingSeconds)}',
                                            style: const TextStyle(
                                              fontSize: 12.5,
                                              color: C.muted,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 14),
                                      Row(children: <Widget>[
                                        Expanded(
                                          child: OButton(
                                            label: 'نسخ',
                                            icon: Icons.copy_rounded,
                                            height: 46,
                                            onPressed: () {
                                              Clipboard.setData(ClipboardData(
                                                  text: _device!.userCode));
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                const SnackBar(
                                                    content:
                                                        Text('تم نسخ الكود')),
                                              );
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
                                            onPressed: _openGithubAndCopy,
                                          ),
                                        ),
                                      ]),
                                    ],
                                    if (_polling && _statusMsg != null) ...<Widget>[
                                      const SizedBox(height: 16),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: <Widget>[
                                          const SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: C.accent,
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Flexible(
                                            child: Text(
                                              _statusMsg!,
                                              style: const TextStyle(
                                                fontSize: 13,
                                                color: C.muted,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                    if (_expired) ...<Widget>[
                                      const SizedBox(height: 14),
                                      PButton(
                                        label: _requesting
                                            ? 'جارٍ التجديد...'
                                            : 'تجديد الكود',
                                        icon: Icons.refresh_rounded,
                                        height: 46,
                                        fontSize: 15,
                                        onPressed: _requesting
                                            ? null
                                            : _requestNewCode,
                                      ),
                                    ],
                                  ],
                                  if (_errorMsg != null) ...<Widget>[
                                    const SizedBox(height: 16),
                                    ErrorBanner(message: _errorMsg!),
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
