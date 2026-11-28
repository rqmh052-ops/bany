import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'config.dart';
import 'github_service.dart';
import 'project_screen.dart';
import 'projects_screen.dart';
import 'theme.dart';

// ───────── الشاشة الرئيسية (رفع مشروع جديد فقط) ─────────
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
  final _projectNameCtrl = TextEditingController();

  String? _zipPath;
  String? _zipName;
  int? _zipSize;
  String? _tempCopiedZip;

  bool _isPrivate = true;
  bool _uploading = false;
  double _progress = 0;
  String _progressLabel = '';
  String? _errorMsg;
  bool _cancelRequested = false;

  @override
  void dispose() {
    if (_uploading) unawaited(NativeBridge.setKeepScreenOn(false));
    _projectNameCtrl.dispose();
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

  Future<void> _confirmLogout() async {
    final ok = await confirmDialog(
      context,
      title: 'تسجيل الخروج',
      message:
          'هل تريد تسجيل الخروج من حسابك؟ ستحتاج إلى تسجيل الدخول مجدداً عبر GitHub للمتابعة.',
      confirmLabel: 'تسجيل الخروج',
      danger: true,
    );
    if (ok && mounted) await widget.onLogout();
  }

  Future<void> _confirmLeaveWhileUploading() async {
    final ok = await confirmDialog(
      context,
      title: 'الرفع جارٍ',
      message: 'يوجد رفع قيد التنفيذ. الخروج الآن قد يقطع الرفع. هل تريد الخروج؟',
      confirmLabel: 'خروج',
      cancelLabel: 'البقاء',
      danger: true,
    );
    if (ok) await SystemNavigator.pop();
  }

  Future<void> _handleUnauthorized() async {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('انتهت صلاحية الجلسة، سجّل الدخول مجدداً')),
    );
    await widget.onLogout();
  }

  void _openProjects() {
    Navigator.push<void>(
      context,
      smooth(ProjectsScreen(
        token: widget.token,
        onUnauthorized: _handleUnauthorized,
      )),
    );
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
          '${Directory.systemTemp.path}/picked_${DateTime.now().millisecondsSinceEpoch}.zip',
        );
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
    } catch (_) {
      if (!mounted) return;
      setState(() => _errorMsg = 'تعذر اختيار الملف، حاول مجدداً');
    }
  }

  Future<void> _startUpload() async {
    if (_zipPath == null || _zipPath!.isEmpty) {
      setState(() => _errorMsg = 'يرجى اختيار ملف ZIP أولاً');
      return;
    }
    final nameErr = validateProjectName(_projectNameCtrl.text);
    if (nameErr != null) {
      setState(() => _errorMsg = nameErr);
      return;
    }

    _cancelRequested = false;
    unawaited(NativeBridge.setKeepScreenOn(true));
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
        newProjectName: _projectNameCtrl.text.trim(),
        isPrivate: _isPrivate,
        shouldCancel: () => _cancelRequested,
        onProgress: (p, label) {
          if (!mounted) return;
          setState(() {
            _progress = p;
            _progressLabel = label;
          });
        },
      );
      unawaited(NativeBridge.setKeepScreenOn(false));
      if (!mounted) return;
      setState(() => _uploading = false);
      await Navigator.push<void>(
        context,
        smooth(ProjectScreen(
          token: widget.token,
          repo: result.repo,
          buildOnly: true,
          initialCommitSha: result.commitSha,
          hasUploadedWorkflow: result.hasUploadedWorkflow,
          uploadedCount: result.uploadedCount,
          skippedLarge: result.skippedLarge,
          onUnauthorized: _handleUnauthorized,
        )),
      );
    } on UnauthorizedException {
      unawaited(NativeBridge.setKeepScreenOn(false));
      if (mounted) setState(() => _uploading = false);
      await _handleUnauthorized();
    } on UploadCancelledException {
      unawaited(NativeBridge.setKeepScreenOn(false));
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _errorMsg = 'تم إلغاء الرفع. إذا أُنشئ المستودع فقد يبقى فارغاً على GitHub.';
      });
    } catch (e) {
      unawaited(NativeBridge.setKeepScreenOn(false));
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _errorMsg = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_uploading,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) unawaited(_confirmLeaveWhileUploading());
        },
        child: _buildScaffold(context),
      );

  Widget _buildScaffold(BuildContext context) => Scaffold(
        key: _scaffoldKey,
        endDrawer: AppDrawer(
          current: DrawerSection.home,
          onHome: () {},
          onProjects: _openProjects,
        ),
        body: SafeArea(
          child: Column(
            children: <Widget>[
              Header(
                title: kAppTitle,
                onMenu: () => _scaffoldKey.currentState?.openEndDrawer(),
              ),
              const ConnectionBanner(),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      // بطاقة الحساب
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: boxDeco(C.surface, raised: true),
                        child: Row(children: <Widget>[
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
                              children: <Widget>[
                                Text(
                                  widget.user.name.isNotEmpty
                                      ? widget.user.name
                                      : widget.user.login,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                  ),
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
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            onPressed: _uploading ? null : _confirmLogout,
                          ),
                        ]),
                      ),
                      const SizedBox(height: 14),

                      // بطاقة اختيار ملف ZIP
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: boxDeco(C.surface, raised: true),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            const Text(
                              'ملف السورس (ZIP)',
                              style: TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 10),
                            OButton(
                              label: _zipName == null
                                  ? 'اختيار ملف ZIP'
                                  : 'تغيير ملف ZIP',
                              icon: Icons.folder_zip_outlined,
                              height: 46,
                              onPressed: _uploading ? null : _pickZip,
                            ),
                            if (_zipName != null) ...<Widget>[
                              const SizedBox(height: 10),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 10),
                                decoration: boxDeco(C.bg),
                                child: Row(children: <Widget>[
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
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  if (_zipSize != null && _zipSize! > 0) ...<Widget>[
                                    const SizedBox(width: 8),
                                    Text(
                                      formatBytes(_zipSize),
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

                      // بطاقة إعدادات المستودع الجديد
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: boxDeco(C.surface, raised: true),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            const Text(
                              'اسم المستودع',
                              style: TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _projectNameCtrl,
                              enabled: !_uploading,
                              textDirection: TextDirection.ltr,
                              contextMenuBuilder: arContextMenu,
                              decoration: InputDecoration(
                                hintText: 'أدخل اسم المشروع بالإنجليزية',
                                hintStyle: const TextStyle(
                                    color: C.dim, fontSize: 14),
                                filled: true,
                                fillColor: C.bg,
                                border: ob,
                                enabledBorder: ob,
                                focusedBorder: obFocus,
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 14, vertical: 14),
                              ),
                            ),
                            const SizedBox(height: 12),
                            SegChoice(
                              firstLabel: 'خاص',
                              secondLabel: 'عام',
                              firstSelected: _isPrivate,
                              enabled: !_uploading,
                              onChanged: (priv) =>
                                  setState(() => _isPrivate = priv),
                            ),
                          ],
                        ),
                      ),

                      if (_uploading) ...<Widget>[
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: boxDeco(C.surface),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              Row(children: <Widget>[
                                Expanded(
                                  child: Text(
                                    _progressLabel,
                                    style: const TextStyle(
                                        fontSize: 13.5, color: C.text),
                                  ),
                                ),
                                Text(
                                  '${(_progress * 100).round()}%',
                                  textDirection: TextDirection.ltr,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: C.accent,
                                    fontWeight: FontWeight.w700,
                                  ),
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
                              const SizedBox(height: 10),
                              OButton(
                                label: _cancelRequested
                                    ? 'جارٍ الإلغاء...'
                                    : 'إلغاء الرفع',
                                icon: Icons.close_rounded,
                                danger: true,
                                height: 38,
                                fontSize: 13,
                                onPressed: _cancelRequested
                                    ? null
                                    : () => setState(
                                        () => _cancelRequested = true),
                              ),
                            ],
                          ),
                        ),
                      ],

                      if (_errorMsg != null) ...<Widget>[
                        const SizedBox(height: 14),
                        ErrorBanner(message: _errorMsg!),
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
