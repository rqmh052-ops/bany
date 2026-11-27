import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'config.dart';
import 'github_service.dart';
import 'theme.dart';

// ───────── تبويب البناء (إعادة تصميم كاملة) ─────────
class BuildTab extends StatefulWidget {
  const BuildTab({
    super.key,
    required this.token,
    required this.repo,
    required this.isVisible,
    this.initialCommitSha,
    this.hasUploadedWorkflow,
    this.uploadedCount,
    this.skippedLarge = const <String>[],
    required this.onUnauthorized,
  });

  final String token;
  final GithubRepo repo;
  final bool isVisible;
  final String? initialCommitSha;
  final bool? hasUploadedWorkflow;
  final int? uploadedCount;
  final List<String> skippedLarge;
  final Future<void> Function() onUnauthorized;

  @override
  State<BuildTab> createState() => BuildTabState();
}

class BuildTabState extends State<BuildTab> with WidgetsBindingObserver {
  bool _loading = true;
  bool _noWorkflow = false;
  bool _searchingCommitRun = false;
  bool _busyAction = false;
  bool _appResumed = true;

  List<WorkflowInfo> _workflows = const <WorkflowInfo>[];
  List<WorkflowRunInfo> _runs = const <WorkflowRunInfo>[];
  WorkflowRunInfo? _currentRun;
  List<WorkflowJobInfo> _jobs = const <WorkflowJobInfo>[];
  FailedLogSummary? _failedSummary;
  bool _loadingLog = false;

  // تنزيل APK
  bool _downloadingApk = false;
  double _downloadProgress = 0;
  SavedApkResult? _savedApk;

  // ملخص الرفع الأخير إن وجد
  int? _uploadedCount;
  List<String> _skippedLarge = const <String>[];

  String? _errorMsg;
  int _pollGen = 0;

  bool get _canPoll => mounted && widget.isVisible && _appResumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _uploadedCount = widget.uploadedCount;
    _skippedLarge = widget.skippedLarge;
    if (widget.initialCommitSha != null && widget.initialCommitSha!.isNotEmpty) {
      unawaited(_startForCommit(
        widget.initialCommitSha!,
        hasUploadedWorkflow: widget.hasUploadedWorkflow,
      ));
    } else {
      unawaited(_loadLatest());
    }
  }

  @override
  void didUpdateWidget(covariant BuildTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isVisible && widget.isVisible) {
      _resumePollingIfActive();
    } else if (oldWidget.isVisible && !widget.isVisible) {
      _pollGen++;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _appResumed = true;
      _resumePollingIfActive();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _appResumed = false;
      _pollGen++;
    }
  }

  @override
  void dispose() {
    _pollGen++;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _resumePollingIfActive() {
    final r = _currentRun;
    if (_canPoll && r != null && r.isActive) {
      final gen = ++_pollGen;
      unawaited(_pollActiveRun(gen, r.id));
    }
  }

  /// استدعاء من شاشة المشروع بعد رفع ZIP فوق مشروع موجود
  void trackNewCommit(
    String commitSha, {
    bool? hasUploadedWorkflow,
    int? uploadedCount,
    List<String> skippedLarge = const <String>[],
  }) {
    setState(() {
      _uploadedCount = uploadedCount;
      _skippedLarge = skippedLarge;
      _savedApk = null;
    });
    unawaited(_startForCommit(
      commitSha,
      hasUploadedWorkflow: hasUploadedWorkflow,
    ));
  }

  Future<void> _on401() async {
    _pollGen++;
    if (mounted) Navigator.pop(context);
    await widget.onUnauthorized();
  }

  Future<void> _loadLatest() async {
    final gen = ++_pollGen;
    setState(() {
      _loading = true;
      _noWorkflow = false;
      _searchingCommitRun = false;
      _errorMsg = null;
      _failedSummary = null;
      _savedApk = null;
    });
    try {
      final wfs = await GithubService.instance.listWorkflows(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
      );
      if (!mounted || gen != _pollGen) return;
      if (wfs.isEmpty) {
        setState(() {
          _workflows = const <WorkflowInfo>[];
          _runs = const <WorkflowRunInfo>[];
          _currentRun = null;
          _jobs = const <WorkflowJobInfo>[];
          _noWorkflow = true;
          _loading = false;
        });
        return;
      }

      final runs = await GithubService.instance.listWorkflowRuns(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        branch: widget.repo.defaultBranch,
        perPage: 10,
      );
      if (!mounted || gen != _pollGen) return;
      final latest = runs.isNotEmpty ? runs.first : null;
      setState(() {
        _workflows = wfs;
        _runs = runs;
        _currentRun = latest;
        _loading = false;
      });
      if (latest != null) {
        await _syncRunDetails(gen, latest);
        if (latest.isActive && _canPoll) {
          unawaited(_pollActiveRun(gen, latest.id));
        }
      }
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted || gen != _pollGen) return;
      setState(() {
        _loading = false;
        _errorMsg = e.toString();
      });
    }
  }

  Future<void> _startForCommit(
    String commitSha, {
    bool? hasUploadedWorkflow,
  }) async {
    final gen = ++_pollGen;
    setState(() {
      _loading = false;
      _noWorkflow = false;
      _searchingCommitRun = true;
      _errorMsg = null;
      _currentRun = null;
      _jobs = const <WorkflowJobInfo>[];
      _failedSummary = null;
      _savedApk = null;
    });
    try {
      final wfs = await GithubService.instance.listWorkflows(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
      );
      if (!mounted || gen != _pollGen) return;
      _workflows = wfs;

      if (hasUploadedWorkflow != true && wfs.isEmpty) {
        setState(() {
          _searchingCommitRun = false;
          _noWorkflow = true;
        });
        return;
      }

      WorkflowRunInfo? found;
      for (var i = 0; i < 12; i++) {
        if (!mounted || gen != _pollGen) return;
        found = await GithubService.instance.findRunForCommit(
          widget.token,
          widget.repo.owner,
          widget.repo.name,
          commitSha,
        );
        if (found != null) break;
        if (i < 11) {
          await Future<void>.delayed(const Duration(seconds: 5));
        }
      }
      if (!mounted || gen != _pollGen) return;

      final runs = await GithubService.instance.listWorkflowRuns(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        branch: widget.repo.defaultBranch,
        perPage: 10,
      );
      final refreshedWfs = wfs.isEmpty
          ? await GithubService.instance.listWorkflows(
              widget.token,
              widget.repo.owner,
              widget.repo.name,
            )
          : wfs;
      if (!mounted || gen != _pollGen) return;

      if (found == null && refreshedWfs.isEmpty && runs.isEmpty) {
        setState(() {
          _searchingCommitRun = false;
          _noWorkflow = true;
        });
        return;
      }

      final active = found ?? (runs.isNotEmpty ? runs.first : null);
      setState(() {
        _workflows = refreshedWfs;
        _runs = runs;
        _currentRun = active;
        _searchingCommitRun = false;
      });
      if (active != null) {
        await _syncRunDetails(gen, active);
        if (active.isActive && _canPoll) {
          unawaited(_pollActiveRun(gen, active.id));
        }
      }
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted || gen != _pollGen) return;
      setState(() {
        _searchingCommitRun = false;
        _errorMsg = e.toString();
      });
    }
  }

  Future<void> _syncRunDetails(int gen, WorkflowRunInfo run) async {
    try {
      final jobs = await GithubService.instance.getRunJobs(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        run.id,
      );
      if (!mounted || gen != _pollGen) return;
      setState(() => _jobs = jobs);

      if (run.isFailed) {
        setState(() => _loadingLog = true);
        final summary = await GithubService.instance.getFailedLogSummary(
          widget.token,
          widget.repo.owner,
          widget.repo.name,
          run.id,
        );
        if (!mounted || gen != _pollGen) return;
        setState(() {
          _failedSummary = summary;
          _loadingLog = false;
        });
      }
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted || gen != _pollGen) return;
      setState(() {
        _loadingLog = false;
        _errorMsg = e.toString();
      });
    }
  }

  Future<void> _pollActiveRun(int gen, int runId) async {
    while (_canPoll && gen == _pollGen) {
      await Future<void>.delayed(const Duration(seconds: 5));
      if (!_canPoll || gen != _pollGen) return;
      try {
        final updated = await GithubService.instance.getRun(
          widget.token,
          widget.repo.owner,
          widget.repo.name,
          runId,
        );
        final jobs = await GithubService.instance.getRunJobs(
          widget.token,
          widget.repo.owner,
          widget.repo.name,
          runId,
        );
        if (!mounted || gen != _pollGen) return;
        final updatedRuns = _runs
            .map((r) => r.id == updated.id ? updated : r)
            .toList();
        setState(() {
          _currentRun = updated;
          _jobs = jobs;
          _runs = updatedRuns;
        });
        if (updated.isCompleted) {
          if (updated.isFailed) {
            await _syncRunDetails(gen, updated);
          }
          return;
        }
      } on UnauthorizedException {
        await _on401();
        return;
      } catch (e) {
        if (!mounted || gen != _pollGen) return;
        setState(() => _errorMsg = e.toString());
        return;
      }
    }
  }

  Future<void> _selectRun(WorkflowRunInfo run) async {
    final gen = ++_pollGen;
    setState(() {
      _currentRun = run;
      _jobs = const <WorkflowJobInfo>[];
      _failedSummary = null;
      _savedApk = null;
      _errorMsg = null;
    });
    await _syncRunDetails(gen, run);
    if (run.isActive && _canPoll) {
      unawaited(_pollActiveRun(gen, run.id));
    }
  }

  Future<void> _rerun() async {
    final run = _currentRun;
    if (_busyAction || run == null) return;
    final gen = ++_pollGen;
    setState(() {
      _busyAction = true;
      _errorMsg = null;
      _failedSummary = null;
      _savedApk = null;
    });
    try {
      await GithubService.instance.rerunWorkflow(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        run.id,
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      final updated = await GithubService.instance.getRun(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        run.id,
      );
      if (!mounted || gen != _pollGen) return;
      setState(() {
        _currentRun = updated;
        _busyAction = false;
      });
      if (_canPoll) unawaited(_pollActiveRun(gen, updated.id));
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

  Future<void> _cancelRun() async {
    final run = _currentRun;
    if (_busyAction || run == null || !run.isActive) return;
    setState(() {
      _busyAction = true;
      _errorMsg = null;
    });
    try {
      await GithubService.instance.cancelWorkflowRun(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        run.id,
      );
      if (!mounted) return;
      setState(() => _busyAction = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم إرسال أمر إيقاف البناء')),
      );
      await _loadLatest();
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

  Future<void> _deleteRun() async {
    final run = _currentRun;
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
        content: const Text('هل تريد حذف هذه التشغيلة من سجل البناء؟',
            style: TextStyle(fontSize: 14, color: C.muted)),
        actions: <Widget>[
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
        widget.repo.owner,
        widget.repo.name,
        run.id,
      );
      if (!mounted) return;
      setState(() => _busyAction = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حذف التشغيلة بنجاح')),
      );
      await _loadLatest();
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

  Future<void> _dispatchBuild() async {
    if (_busyAction || _workflows.isEmpty) return;
    final wf = _workflows.first;
    setState(() {
      _busyAction = true;
      _errorMsg = null;
    });
    try {
      await GithubService.instance.dispatchWorkflow(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        wf.id,
        widget.repo.defaultBranch,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم إرسال طلب بدء بناء جديد')),
      );
      await Future<void>.delayed(const Duration(seconds: 3));
      if (!mounted) return;
      setState(() => _busyAction = false);
      await _loadLatest();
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

  Future<void> _downloadApk() async {
    final run = _currentRun;
    if (_downloadingApk || run == null) return;
    setState(() {
      _downloadingApk = true;
      _downloadProgress = 0.05;
      _errorMsg = null;
    });

    String? tmpZip;
    try {
      final artifacts = await GithubService.instance.listRunArtifacts(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        run.id,
      );
      if (!mounted) return;
      if (artifacts.isEmpty) {
        setState(() {
          _downloadingApk = false;
          _errorMsg = 'لم يتم العثور على ملف تطبيق (Artifact) لهذه التشغيلة.';
        });
        return;
      }

      // تفضيل حزمة تحمل apk في اسمها إن وجدت
      ArtifactInfo chosen = artifacts.first;
      for (final a in artifacts) {
        if (a.name.toLowerCase().contains('apk')) {
          chosen = a;
          break;
        }
      }

      if (chosen.expired) {
        setState(() {
          _downloadingApk = false;
          _errorMsg =
              'انتهت صلاحية حزمة البناء (يحتفظ GitHub بها لمدة محدودة)، ابدأ بناءً جديداً للحصول على نسخة جديدة.';
        });
        return;
      }

      tmpZip = await GithubService.instance.downloadArtifactZip(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        chosen.id,
        onProgress: (p) {
          if (mounted) {
            setState(() => _downloadProgress = 0.1 + 0.75 * p);
          }
        },
      );
      if (!mounted) return;
      setState(() => _downloadProgress = 0.90);

      final saved = await NativeBridge.extractAndSaveApk(
        tmpZip,
        displayName(widget.repo.name),
      );
      if (!mounted) return;
      setState(() {
        _downloadingApk = false;
        _downloadProgress = 1.0;
        _savedApk = saved;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تم حفظ التطبيق في ${saved.displayPath}')),
      );
    } on UnauthorizedException {
      if (mounted) setState(() => _downloadingApk = false);
      await _on401();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloadingApk = false;
        _errorMsg = e.toString();
      });
    } finally {
      if (tmpZip != null) {
        try {
          final f = File(tmpZip);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
  }

  ({String label, Color color, IconData icon, bool spinning}) _runMeta(
      WorkflowRunInfo? r) {
    if (_searchingCommitRun) {
      return (
        label: 'في الانتظار',
        color: C.warn,
        icon: Icons.schedule_rounded,
        spinning: true,
      );
    }
    if (r == null) {
      return (
        label: 'لا توجد تشغيلات بعد',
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
    if (r.isCancelled) {
      return (
        label: 'أُلغي',
        color: C.muted,
        icon: Icons.cancel_outlined,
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

  Widget _stepRow(JobStepInfo s) {
    Widget leading;
    Color textColor = C.muted;
    if (s.status == 'in_progress') {
      leading = const SizedBox(
        width: 15,
        height: 15,
        child: CircularProgressIndicator(strokeWidth: 2, color: C.accent),
      );
      textColor = C.accent;
    } else if (s.status == 'completed' && s.conclusion == 'success') {
      leading = const Icon(Icons.check_circle_rounded, size: 16, color: C.ok);
      textColor = C.text;
    } else if (s.status == 'completed' && s.conclusion == 'failure') {
      leading = const Icon(Icons.error_outline_rounded, size: 16, color: C.error);
      textColor = C.error;
    } else if (s.status == 'completed' && s.conclusion == 'skipped') {
      leading = const Icon(Icons.remove_circle_outline_rounded,
          size: 16, color: C.dim);
      textColor = C.dim;
    } else {
      leading = const Icon(Icons.radio_button_unchecked_rounded,
          size: 15, color: C.dim);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: <Widget>[
        leading,
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            s.name,
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.right,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: textColor),
          ),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(strokeWidth: 2.4, color: C.accent),
      );
    }

    final meta = _runMeta(_currentRun);

    return RefreshIndicator(
      color: C.accent,
      backgroundColor: C.surface,
      onRefresh: _loadLatest,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          if (_uploadedCount != null) ...<Widget>[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: boxDeco(C.surface),
              child: Text(
                'تم رفع $_uploadedCount ملف إلى الفرع ${widget.repo.defaultBranch}',
                style: const TextStyle(fontSize: 13, color: C.ok),
              ),
            ),
            const SizedBox(height: 12),
          ],

          if (_skippedLarge.isNotEmpty) ...<Widget>[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: C.warn.withValues(alpha: .10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: C.warn.withValues(alpha: .45)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text(
                    'تم تجاهل الملفات الأكبر من 100 ميجابايت:',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: C.warn),
                  ),
                  const SizedBox(height: 6),
                  for (final p in _skippedLarge)
                    Text(
                      '• $p',
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(fontSize: 12, color: C.text),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],

          if (_noWorkflow)
            Container(
              padding: const EdgeInsets.all(18),
              decoration: boxDeco(C.surface, raised: true),
              child: const Row(children: <Widget>[
                Icon(Icons.info_outline_rounded, color: C.muted, size: 24),
                SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'لا يوجد ملف بناء في المشروع',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: C.text,
                    ),
                  ),
                ),
              ]),
            )
          else ...<Widget>[
            // 1) بطاقة الحالة
            Container(
              padding: const EdgeInsets.all(16),
              decoration: boxDeco(C.surface, raised: true),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(children: <Widget>[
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
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: meta.color,
                        ),
                      ),
                    ),
                    if (_currentRun?.createdAt != null)
                      Text(
                        formatRelativeTime(_currentRun!.createdAt),
                        style: const TextStyle(fontSize: 12, color: C.dim),
                      ),
                  ]),
                  if (_searchingCommitRun) ...<Widget>[
                    const SizedBox(height: 8),
                    const Text(
                      'جارٍ انتظار بدء البناء للتعديلات الأخيرة...',
                      style: TextStyle(fontSize: 13, color: C.muted),
                    ),
                  ],

                  // نجاح البناء: زر تنزيل التطبيق + مشاركة/فتح
                  if (_currentRun != null && _currentRun!.isSuccess) ...<Widget>[
                    const SizedBox(height: 14),
                    PButton(
                      label: _downloadingApk
                          ? 'جارٍ التنزيل (${(_downloadProgress * 100).round()}%)...'
                          : 'تنزيل التطبيق',
                      icon: Icons.download_rounded,
                      height: 48,
                      onPressed: _downloadingApk ? null : _downloadApk,
                    ),
                    if (_downloadingApk) ...<Widget>[
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: _downloadProgress.clamp(0.0, 1.0),
                          minHeight: 5,
                          backgroundColor: C.border,
                          color: C.ok,
                        ),
                      ),
                    ],
                    if (_savedApk != null) ...<Widget>[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: boxDeco(C.bg),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Text(
                              'تم الحفظ: ${_savedApk!.displayPath}',
                              textDirection: TextDirection.ltr,
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                  fontSize: 12.5, color: C.ok),
                            ),
                            const SizedBox(height: 10),
                            OButton(
                              label: 'مشاركة / فتح',
                              icon: Icons.share_outlined,
                              height: 42,
                              onPressed: () =>
                                  NativeBridge.shareApk(_savedApk!.uri),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],

                  // فشل البناء: الخطوة الفاشلة + سطور الخطأ المصفاة + نسخ + عرض اللوج كاملاً
                  if (_currentRun != null && _currentRun!.isFailed) ...<Widget>[
                    const SizedBox(height: 12),
                    if (_loadingLog || _failedSummary == null)
                      const Row(children: <Widget>[
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: C.error),
                        ),
                        SizedBox(width: 8),
                        Text('جارٍ تحليل سجل الخطأ...',
                            style: TextStyle(fontSize: 13, color: C.muted)),
                      ])
                    else ...<Widget>[
                      Text(
                        'الخطوة الفاشلة: ${_failedSummary!.stepName}',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: C.error,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Container(
                        constraints: const BoxConstraints(maxHeight: 240),
                        padding: const EdgeInsets.all(10),
                        decoration: boxDeco(C.console),
                        child: SingleChildScrollView(
                          child: SelectableText(
                            _failedSummary!.filteredError,
                            textDirection: TextDirection.ltr,
                            contextMenuBuilder: arContextMenu,
                            style: mono.copyWith(fontSize: 12),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(children: <Widget>[
                        Expanded(
                          child: OButton(
                            label: 'نسخ الخطأ',
                            icon: Icons.copy_rounded,
                            height: 42,
                            onPressed: () {
                              final txt =
                                  'الخطوة الفاشلة: ${_failedSummary!.stepName}\n\n${_failedSummary!.filteredError}';
                              Clipboard.setData(ClipboardData(text: txt));
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('تم نسخ الخطأ')),
                              );
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OButton(
                            label: 'عرض اللوج كاملاً',
                            icon: Icons.article_outlined,
                            accent: false,
                            height: 42,
                            onPressed: () => Navigator.push<void>(
                              context,
                              smooth(FullLogScreen(
                                title: _failedSummary!.stepName,
                                logText: _failedSummary!.fullLog,
                              )),
                            ),
                          ),
                        ),
                      ]),
                    ],
                  ],
                ],
              ),
            ),

            // 2) بطاقة الخطوات
            if (_jobs.isNotEmpty) ...<Widget>[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: boxDeco(C.surface, raised: true),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const Text(
                      'خطوات البناء',
                      style:
                          TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    for (final job in _jobs) ...<Widget>[
                      if (_jobs.length > 1)
                        Padding(
                          padding: const EdgeInsets.only(top: 6, bottom: 4),
                          child: Text(
                            job.name,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: C.cyan,
                            ),
                          ),
                        ),
                      for (final s in job.steps) _stepRow(s),
                    ],
                  ],
                ),
              ),
            ],

            if (_errorMsg != null) ...<Widget>[
              const SizedBox(height: 12),
              ErrorBanner(message: _errorMsg!),
            ],

            // 3) بطاقة الإجراءات
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: boxDeco(C.surface, raised: true),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  const Text(
                    'الإجراءات',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  Row(children: <Widget>[
                    Expanded(
                      child: OButton(
                        label: 'ابدأ بناء',
                        icon: Icons.play_arrow_rounded,
                        height: 44,
                        onPressed: (_busyAction || _workflows.isEmpty)
                            ? null
                            : _dispatchBuild,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OButton(
                        label: 'إعادة التشغيل',
                        icon: Icons.replay_rounded,
                        height: 44,
                        onPressed: (_busyAction || _currentRun == null)
                            ? null
                            : _rerun,
                      ),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: <Widget>[
                    if (_currentRun != null && _currentRun!.isActive) ...<Widget>[
                      Expanded(
                        child: OButton(
                          label: 'إيقاف',
                          icon: Icons.stop_circle_outlined,
                          danger: true,
                          height: 44,
                          onPressed: _busyAction ? null : _cancelRun,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: OButton(
                        label: 'حذف التشغيلة',
                        icon: Icons.delete_outline_rounded,
                        danger: true,
                        height: 44,
                        onPressed: (_busyAction || _currentRun == null)
                            ? null
                            : _deleteRun,
                      ),
                    ),
                  ]),
                  if (_currentRun != null &&
                      _currentRun!.htmlUrl.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    OButton(
                      label: 'فتح في GitHub',
                      icon: Icons.open_in_new_rounded,
                      accent: false,
                      height: 44,
                      onPressed: () => launchUrl(
                        Uri.parse(_currentRun!.htmlUrl),
                        mode: LaunchMode.externalApplication,
                      ),
                    ),
                  ],
                ],
              ),
            ),

            // 4) بطاقة سجل التشغيلات (آخر 10)
            if (_runs.isNotEmpty) ...<Widget>[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: boxDeco(C.surface, raised: true),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const Text(
                      'سجل التشغيلات',
                      style:
                          TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    for (var i = 0; i < _runs.length; i++) ...<Widget>[
                      if (i > 0) Container(height: 1, color: C.border),
                      Builder(builder: (_) {
                        final r = _runs[i];
                        final rm = _runMeta(r);
                        final selected = _currentRun?.id == r.id;
                        final sha = r.headSha.length > 7
                            ? r.headSha.substring(0, 7)
                            : r.headSha;
                        return InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => _selectRun(r),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                vertical: 10, horizontal: 8),
                            decoration: selected
                                ? BoxDecoration(
                                    color: C.accent.withValues(alpha: .10),
                                    borderRadius: BorderRadius.circular(8),
                                  )
                                : null,
                            child: Row(children: <Widget>[
                              Icon(rm.icon, size: 18, color: rm.color),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      '${rm.label} • $sha',
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: selected
                                            ? FontWeight.w800
                                            : FontWeight.w600,
                                        color: selected ? C.accent : C.text,
                                      ),
                                    ),
                                    if (r.createdAt != null)
                                      Text(
                                        formatRelativeTime(r.createdAt),
                                        style: const TextStyle(
                                            fontSize: 11.5, color: C.dim),
                                      ),
                                  ],
                                ),
                              ),
                              if (selected)
                                const Icon(Icons.check_circle_rounded,
                                    size: 16, color: C.accent),
                            ]),
                          ),
                        );
                      }),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

// ───────── شاشة عرض اللوج كاملاً ─────────
class FullLogScreen extends StatelessWidget {
  const FullLogScreen({
    super.key,
    required this.title,
    required this.logText,
  });

  final String title;
  final String logText;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Column(
            children: <Widget>[
              Header(
                title: 'سجل البناء الكامل',
                back: true,
                actions: <Widget>[
                  IconButton(
                    tooltip: 'نسخ الكل',
                    color: C.text,
                    icon: const Icon(Icons.copy_rounded, size: 20),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: logText));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('تم نسخ السجل بالكامل')),
                      );
                    },
                  ),
                ],
              ),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                color: C.surface,
                child: Text(
                  title,
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.right,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, color: C.error),
                ),
              ),
              Expanded(
                child: Container(
                  color: C.console,
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      logText,
                      textDirection: TextDirection.ltr,
                      contextMenuBuilder: arContextMenu,
                      style: mono.copyWith(fontSize: 11.5),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
}
