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
  bool _refreshing = false;
  bool _noWorkflow = false;
  bool _searchingCommitRun = false;
  bool _busyAction = false;
  bool _appResumed = true;
  bool _cancelling = false;

  List<WorkflowInfo> _workflows = const <WorkflowInfo>[];
  List<WorkflowRunInfo> _runs = const <WorkflowRunInfo>[];
  WorkflowRunInfo? _currentRun;
  List<WorkflowJobInfo> _jobs = const <WorkflowJobInfo>[];
  FailedLogSummary? _failedSummary;
  bool _loadingLog = false;
  bool _logFailed = false;

  // تشغيلات حُذفت للتو (GitHub قد يستمر بإرجاعها لثوانٍ)
  final Set<int> _deletedIds = <int>{};

  // تنزيل APK
  bool _downloadingApk = false;
  double _downloadProgress = 0;
  SavedApkResult? _savedApk;
  ApkFileInfo? _apkFile;
  String _apkPhase = '';
  String? _installMsg;
  bool _installing = false;
  bool _awaitingInstallPerm = false;

  // ملخص الرفع الأخير إن وجد
  int? _uploadedCount;
  List<String> _skippedLarge = const <String>[];

  String? _errorMsg;
  String? _noteMsg;

  // جيل للتحميلات (يمنع تداخلها) وجيل منفصل للمتابعة الدورية
  int _loadGen = 0;
  int _pollGen = 0;
  Timer? _tick;

  bool get _canPoll => mounted && widget.isVisible && _appResumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ConnectionMonitor.instance.restored.addListener(_onConnectionRestored);
    NativeBridge.setInstallListener(_onInstallStatus);
    _uploadedCount = widget.uploadedCount;
    _skippedLarge = widget.skippedLarge;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.isVisible && (_currentRun?.isActive ?? false)) {
        setState(() {});
      }
    });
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
      if (_awaitingInstallPerm) unawaited(_continueInstallAfterPermission());
      if (!ConnectionMonitor.instance.online.value) {
        unawaited(ConnectionMonitor.instance.probeNow());
      }
      _resumePollingIfActive();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _appResumed = false;
      _pollGen++; // يوقف المتابعة الدورية فقط، ولا يلغي أي تحميل جارٍ
    }
  }

  @override
  void dispose() {
    _pollGen++;
    _loadGen++;
    _tick?.cancel();
    ConnectionMonitor.instance.restored.removeListener(_onConnectionRestored);
    NativeBridge.setInstallListener(null);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onConnectionRestored() {
    if (!mounted || _loading || _searchingCommitRun || _busyAction) return;
    // عاد الاتصال: نحدّث بهدوء ونستأنف المتابعة بدون إظهار أي خطأ قديم
    unawaited(_loadLatest(silent: true));
  }

  void _resumePollingIfActive() {
    final r = _currentRun;
    if (_canPoll && r != null && r.isActive && !_loading && !_searchingCommitRun) {
      _startPolling(r.id, immediate: true);
    }
  }

  void _startPolling(int runId, {bool immediate = false}) {
    if (!_canPoll) return;
    final gen = ++_pollGen;
    unawaited(_pollActiveRun(gen, runId, immediate: immediate));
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
      _apkFile = null;
      _installMsg = null;
    });
    unawaited(_startForCommit(
      commitSha,
      hasUploadedWorkflow: hasUploadedWorkflow,
    ));
  }

  Future<void> _on401() async {
    _pollGen++;
    _loadGen++;
    if (mounted) Navigator.pop(context);
    await widget.onUnauthorized();
  }

  bool _isNet(Object e) => e is GithubApiException && e.isNetwork;

  List<WorkflowRunInfo> _withoutDeleted(List<WorkflowRunInfo> runs) =>
      runs.where((r) => !_deletedIds.contains(r.id)).toList();

  /// تحميل آخر تشغيلات المشروع. silent = تحديث هادئ يُبقي المحتوى ظاهراً (بدون وميض).
  Future<void> _loadLatest({bool silent = false}) async {
    final lg = ++_loadGen;
    _pollGen++;
    final hasData = _currentRun != null || _runs.isNotEmpty;
    setState(() {
      _loading = !hasData;
      _refreshing = hasData;
      _noWorkflow = false;
      _searchingCommitRun = false;
      _errorMsg = null;
    });
    try {
      final wfs = await GithubService.instance.listWorkflows(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
      );
      if (!mounted || lg != _loadGen) return;
      if (wfs.isEmpty) {
        setState(() {
          _workflows = const <WorkflowInfo>[];
          _runs = const <WorkflowRunInfo>[];
          _currentRun = null;
          _jobs = const <WorkflowJobInfo>[];
          _noWorkflow = true;
          _loading = false;
          _refreshing = false;
        });
        return;
      }

      final fetched = await GithubService.instance.listWorkflowRuns(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        branch: widget.repo.defaultBranch,
        perPage: 10,
      );
      if (!mounted || lg != _loadGen) return;
      final runs = _withoutDeleted(fetched);
      final latest = runs.isNotEmpty ? runs.first : null;

      // نتابع الأحدث إن كان المستخدم عليه، وإلا نُبقي التشغيلة التي اختارها
      final prev = _currentRun;
      final prevId = prev?.id;
      var follow = true;
      if (prevId != null && _runs.isNotEmpty && _runs.first.id != prevId) {
        follow = !runs.any((r) => r.id == prevId);
      }
      WorkflowRunInfo? target = latest;
      if (!follow) {
        for (final r in runs) {
          if (r.id == prevId) {
            target = r;
            break;
          }
        }
      }
      final changedRun = target?.id != prevId;
      setState(() {
        _workflows = wfs;
        _runs = runs;
        _currentRun = target;
        _loading = false;
        _refreshing = false;
        if (changedRun) {
          _jobs = const <WorkflowJobInfo>[];
          _failedSummary = null;
          _logFailed = false;
          _savedApk = null;
      _apkFile = null;
      _installMsg = null;
          _cancelling = false;
        }
        if (target == null || target.isCompleted) _cancelling = false;
      });
      if (target != null) {
        await _syncRunDetails(target);
        if (target.isActive) _startPolling(target.id);
      }
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted || lg != _loadGen) return;
      setState(() {
        _loading = false;
        _refreshing = false;
        // مع وجود بيانات معروضة وانقطاع شبكة نكتفي بشريط الاتصال
        if (!(hasData && _isNet(e))) _errorMsg = e.toString();
      });
    }
  }

  Future<void> _startForCommit(
    String commitSha, {
    bool? hasUploadedWorkflow,
  }) async {
    final lg = ++_loadGen;
    _pollGen++;
    setState(() {
      _loading = false;
      _refreshing = false;
      _noWorkflow = false;
      _searchingCommitRun = true;
      _errorMsg = null;
      _noteMsg = null;
      _currentRun = null;
      _jobs = const <WorkflowJobInfo>[];
      _failedSummary = null;
      _logFailed = false;
      _savedApk = null;
      _apkFile = null;
      _installMsg = null;
      _cancelling = false;
    });
    try {
      final wfs = await GithubService.instance.listWorkflows(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
      );
      if (!mounted || lg != _loadGen) return;
      _workflows = wfs;

      if (hasUploadedWorkflow != true && wfs.isEmpty) {
        setState(() {
          _searchingCommitRun = false;
          _noWorkflow = true;
        });
        return;
      }

      WorkflowRunInfo? found;
      for (var i = 0; i < 15; i++) {
        if (!mounted || lg != _loadGen) return;
        try {
          found = await GithubService.instance.findRunForCommit(
            widget.token,
            widget.repo.owner,
            widget.repo.name,
            commitSha,
          );
        } on UnauthorizedException {
          rethrow;
        } catch (_) {
          // خطأ مؤقت أو انقطاع: نكمل المحاولة
        }
        if (found != null) break;
        if (i < 14) {
          await Future<void>.delayed(const Duration(seconds: 4));
        }
      }
      if (!mounted || lg != _loadGen) return;

      var runs = const <WorkflowRunInfo>[];
      try {
        runs = _withoutDeleted(await GithubService.instance.listWorkflowRuns(
          widget.token,
          widget.repo.owner,
          widget.repo.name,
          branch: widget.repo.defaultBranch,
          perPage: 10,
        ));
      } on UnauthorizedException {
        rethrow;
      } catch (_) {}
      var refreshedWfs = wfs;
      if (wfs.isEmpty) {
        try {
          refreshedWfs = await GithubService.instance.listWorkflows(
            widget.token,
            widget.repo.owner,
            widget.repo.name,
          );
        } on UnauthorizedException {
          rethrow;
        } catch (_) {}
      }
      if (!mounted || lg != _loadGen) return;

      if (found == null && refreshedWfs.isEmpty && runs.isEmpty) {
        setState(() {
          _searchingCommitRun = false;
          _noWorkflow = true;
        });
        return;
      }

      final run = found;
      setState(() {
        _workflows = refreshedWfs;
        _runs = runs;
        _currentRun = run;
        _searchingCommitRun = false;
        if (run == null) {
          // لا نعرض تشغيلة قديمة على أنها الجديدة
          _noteMsg =
              'لم يبدأ تشغيل جديد لهذا الرفع بعد. اسحب للتحديث أو اضغط «ابدأ بناء».';
        }
      });
      if (run != null) {
        await _syncRunDetails(run);
        if (run.isActive) _startPolling(run.id);
      }
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted || lg != _loadGen) return;
      setState(() {
        _searchingCommitRun = false;
        _errorMsg = e.toString();
      });
    }
  }

  Future<void> _syncRunDetails(WorkflowRunInfo run) async {
    try {
      final jobs = await GithubService.instance.getRunJobs(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        run.id,
      );
      if (!mounted || _currentRun?.id != run.id) return;
      setState(() => _jobs = jobs);

      if (run.isFailed) {
        setState(() {
          _loadingLog = true;
          _logFailed = false;
        });
        try {
          final summary = await GithubService.instance.getFailedLogSummary(
            widget.token,
            widget.repo.owner,
            widget.repo.name,
            run.id,
          );
          if (!mounted || _currentRun?.id != run.id) return;
          setState(() => _failedSummary = summary);
        } on UnauthorizedException {
          rethrow;
        } catch (_) {
          if (mounted && _currentRun?.id == run.id) {
            setState(() => _logFailed = true);
          }
        } finally {
          if (mounted && _loadingLog) setState(() => _loadingLog = false);
        }
      }
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingLog = false;
        if (!_isNet(e)) _errorMsg = e.toString();
      });
    }
  }

  Future<void> _pollActiveRun(int gen, int runId, {bool immediate = false}) async {
    var failures = 0;
    var first = immediate;
    while (_canPoll && gen == _pollGen) {
      if (!first) {
        final w = 4 << failures;
        await Future<void>.delayed(Duration(seconds: w > 30 ? 30 : w));
      }
      first = false;
      if (!_canPoll || gen != _pollGen) return;
      try {
        final res = await Future.wait<Object>(<Future<Object>>[
          GithubService.instance.getRun(
            widget.token,
            widget.repo.owner,
            widget.repo.name,
            runId,
          ),
          GithubService.instance.getRunJobs(
            widget.token,
            widget.repo.owner,
            widget.repo.name,
            runId,
          ),
        ]);
        if (!mounted || gen != _pollGen) return;
        failures = 0;
        final updated = res[0] as WorkflowRunInfo;
        final jobs = res[1] as List<WorkflowJobInfo>;
        final updatedRuns =
            _runs.map((r) => r.id == updated.id ? updated : r).toList();
        setState(() {
          _currentRun = updated;
          _jobs = jobs;
          _runs = updatedRuns;
          _errorMsg = null; // أي خطأ سابق في المتابعة انتهى بنجاح هذه المرة
          if (updated.isCompleted) _cancelling = false;
        });
        if (updated.isCompleted) {
          if (updated.isFailed) await _syncRunDetails(updated);
          return;
        }
      } on UnauthorizedException {
        await _on401();
        return;
      } on GithubApiException catch (e) {
        if (!mounted || gen != _pollGen) return;
        if (e.statusCode == 404) {
          // التشغيلة اختفت (حُذفت من مكان آخر)
          unawaited(_loadLatest(silent: true));
          return;
        }
        failures = failures < 3 ? failures + 1 : failures;
        // الانقطاع لا يوقف المتابعة؛ الأخطاء الأخرى المتكررة فقط
        if (!e.isNetwork) {
          _pollOtherFailures++;
          if (_pollOtherFailures >= 6) {
            _pollOtherFailures = 0;
            setState(() => _errorMsg = e.toString());
            return;
          }
        }
      } catch (_) {
        if (!mounted || gen != _pollGen) return;
        failures = failures < 3 ? failures + 1 : failures;
      }
    }
  }

  int _pollOtherFailures = 0;

  Future<void> _selectRun(WorkflowRunInfo run) async {
    final lg = ++_loadGen;
    _pollGen++;
    setState(() {
      if (_currentRun?.id != run.id) {
        _jobs = const <WorkflowJobInfo>[];
        _failedSummary = null;
        _logFailed = false;
        _savedApk = null;
      _apkFile = null;
      _installMsg = null;
        _cancelling = false;
      }
      _currentRun = run;
      _errorMsg = null;
      _noteMsg = null;
    });
    await _syncRunDetails(run);
    if (!mounted || lg != _loadGen) return;
    if (run.isActive) _startPolling(run.id);
  }

  Future<void> _rerun() async {
    final run = _currentRun;
    if (_busyAction || run == null || run.isActive) return;
    _pollGen++;
    setState(() {
      _busyAction = true;
      _errorMsg = null;
      _noteMsg = null;
      _failedSummary = null;
      _logFailed = false;
      _savedApk = null;
      _apkFile = null;
      _installMsg = null;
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
      if (!mounted) return;
      setState(() {
        _currentRun = updated;
        _runs = _runs.map((r) => r.id == updated.id ? updated : r).toList();
        _busyAction = false;
      });
      _startPolling(updated.id, immediate: true);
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

  Future<void> _cancelRun() async {
    final run = _currentRun;
    if (_busyAction || _cancelling || run == null || !run.isActive) return;
    final ok = await confirmDialog(
      context,
      title: 'إيقاف البناء',
      message: 'هل تريد إيقاف هذا البناء الآن؟',
      confirmLabel: 'إيقاف',
      danger: true,
    );
    if (!ok || !mounted) return;
    setState(() {
      _busyAction = true;
      _errorMsg = null;
      _noteMsg = null;
    });
    try {
      await GithubService.instance.cancelWorkflowRun(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        run.id,
      );
      if (!mounted) return;
      // نبقي الواجهة كما هي بحالة «جارٍ الإيقاف» ونتابع حتى الإنهاء الفعلي (بدون وميض)
      setState(() {
        _busyAction = false;
        _cancelling = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم إرسال أمر إيقاف البناء')),
      );
      _startPolling(run.id, immediate: true);
      unawaited(_forceCancelIfStuck(run.id));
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

  /// إن بقي الإيقاف معلّقاً أكثر من 45 ثانية نستخدم الإيقاف القسري.
  Future<void> _forceCancelIfStuck(int runId) async {
    await Future<void>.delayed(const Duration(seconds: 45));
    if (!mounted) return;
    final r = _currentRun;
    if (!_cancelling || r == null || r.id != runId || !r.isActive) return;
    try {
      await GithubService.instance.forceCancelWorkflowRun(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        runId,
      );
    } catch (_) {}
  }

  Future<void> _deleteRun() async {
    final run = _currentRun;
    if (_busyAction || run == null) return;
    if (run.isActive) {
      setState(() => _noteMsg = 'أوقف البناء أولاً، فلا يمكن حذف تشغيلة قيد العمل.');
      return;
    }
    final ok = await confirmDialog(
      context,
      title: 'تأكيد الحذف',
      message: 'هل تريد حذف هذه التشغيلة من سجل البناء؟',
      confirmLabel: 'حذف',
      danger: true,
    );
    if (!ok || !mounted) return;

    _pollGen++;
    setState(() {
      _busyAction = true;
      _errorMsg = null;
      _noteMsg = null;
    });
    try {
      await GithubService.instance.deleteWorkflowRun(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        run.id,
      );
    } on UnauthorizedException {
      await _on401();
      return;
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busyAction = false;
        _errorMsg = e.toString();
      });
      return;
    }
    if (!mounted) return;

    // تحديث فوري للواجهة بدون إعادة تحميل: نزيل التشغيلة ونعرض التي تليها
    _deletedIds.add(run.id);
    final remaining = _runs.where((r) => r.id != run.id).toList();
    final next = remaining.isNotEmpty ? remaining.first : null;
    setState(() {
      _busyAction = false;
      _runs = remaining;
      _currentRun = next;
      _jobs = const <WorkflowJobInfo>[];
      _failedSummary = null;
      _logFailed = false;
      _savedApk = null;
      _apkFile = null;
      _installMsg = null;
      _cancelling = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تم حذف التشغيلة بنجاح')),
    );
    if (next != null) {
      await _syncRunDetails(next);
      if (mounted && next.isActive) _startPolling(next.id);
    }
    // مزامنة هادئة لاحقاً لجلب تشغيلات أقدم تظهر بعد الحذف
    unawaited(Future<void>.delayed(const Duration(seconds: 3), () {
      if (mounted && !_busyAction) unawaited(_loadLatest(silent: true));
    }));
  }

  Future<void> _dispatchBuild() async {
    if (_busyAction || _workflows.isEmpty) return;
    final wf = _workflows.first;
    final known = _runs.map((r) => r.id).toSet();
    setState(() {
      _busyAction = true;
      _errorMsg = null;
      _noteMsg = null;
    });
    try {
      await GithubService.instance.dispatchWorkflow(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        wf.id,
        widget.repo.defaultBranch,
      );
    } on UnauthorizedException {
      await _on401();
      return;
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busyAction = false;
        _errorMsg = e.toString();
      });
      return;
    }
    if (!mounted) return;

    final lg = ++_loadGen;
    _pollGen++;
    setState(() {
      _busyAction = false;
      _searchingCommitRun = true;
      _currentRun = null;
      _jobs = const <WorkflowJobInfo>[];
      _failedSummary = null;
      _logFailed = false;
      _savedApk = null;
      _apkFile = null;
      _installMsg = null;
      _cancelling = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تم إرسال طلب بدء بناء جديد')),
    );

    // نبحث عن التشغيلة الجديدة فعلاً (غير الموجودة سابقاً) بدل الاكتفاء بانتظار ثابت
    WorkflowRunInfo? found;
    var latestRuns = const <WorkflowRunInfo>[];
    for (var i = 0; i < 15; i++) {
      await Future<void>.delayed(Duration(seconds: i == 0 ? 2 : 3));
      if (!mounted || lg != _loadGen) return;
      try {
        latestRuns = _withoutDeleted(
          await GithubService.instance.listWorkflowRuns(
            widget.token,
            widget.repo.owner,
            widget.repo.name,
            branch: widget.repo.defaultBranch,
            perPage: 10,
          ),
        );
        for (final r in latestRuns) {
          if (!known.contains(r.id)) {
            found = r;
            break;
          }
        }
      } on UnauthorizedException {
        await _on401();
        return;
      } catch (_) {}
      if (found != null) break;
    }
    if (!mounted || lg != _loadGen) return;

    final run = found;
    if (run == null) {
      setState(() {
        _searchingCommitRun = false;
        _noteMsg = 'لم يظهر تشغيل جديد بعد، اسحب للتحديث بعد قليل.';
      });
      unawaited(_loadLatest(silent: true));
      return;
    }
    setState(() {
      _searchingCommitRun = false;
      _currentRun = run;
      _runs = latestRuns;
    });
    await _syncRunDetails(run);
    if (mounted && run.isActive) _startPolling(run.id, immediate: true);
  }

  String _elapsed(DateTime? start) {
    if (start == null) return '';
    final d = DateTime.now().difference(start.toLocal());
    final sec = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = sec ~/ 3600;
    final m = ((sec % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  Future<void> _downloadApk() async {
    final run = _currentRun;
    if (_downloadingApk || _installing || run == null) return;
    setState(() {
      _downloadingApk = true;
      _downloadProgress = 0.03;
      _apkPhase = 'جارٍ التحضير';
      _errorMsg = null;
      _installMsg = null;
      _apkFile = null;
      _savedApk = null;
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

      // 1) تنزيل الحزمة المضغوطة من GitHub (الأخف حجماً)
      setState(() => _apkPhase = 'جارٍ تنزيل الحزمة المضغوطة');
      tmpZip = await GithubService.instance.downloadArtifactZip(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        chosen.id,
        onProgress: (p) {
          if (mounted) {
            setState(() => _downloadProgress = 0.05 + 0.75 * p);
          }
        },
      );
      if (!mounted) return;

      // 2) فك الضغط داخل التطبيق (في الخلفية على خيط منفصل)
      setState(() {
        _downloadProgress = 0.88;
        _apkPhase = 'جارٍ فك الضغط';
      });
      final apk = await NativeBridge.extractApkPrivate(
        tmpZip,
        displayName(widget.repo.name),
      );
      if (!mounted) return;
      setState(() {
        _downloadingApk = false;
        _downloadProgress = 1.0;
        _apkFile = apk;
      });

      // 3) تثبيت فوري
      await _installApk();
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

  Future<void> _installApk() async {
    final apk = _apkFile;
    if (apk == null || _installing) return;
    setState(() {
      _installing = true;
      _installMsg = 'جارٍ تجهيز التثبيت...';
      _errorMsg = null;
    });
    try {
      final r = await NativeBridge.installApk(apk.path);
      if (!mounted) return;
      if (r == 'needs_permission') {
        _awaitingInstallPerm = true;
        setState(() {
          _installing = false;
          _installMsg =
              'اسمح لـ bynBuild بتثبيت التطبيقات من صفحة الإعدادات التي فُتحت، ثم ارجع وسيكتمل التثبيت تلقائياً.';
        });
        return;
      }
      setState(() => _installMsg = 'جارٍ التثبيت...');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _installing = false;
        _installMsg = null;
        _errorMsg = e.toString();
      });
    }
  }

  Future<void> _continueInstallAfterPermission() async {
    final ok = await NativeBridge.canInstallApks();
    if (!mounted || !ok) return;
    _awaitingInstallPerm = false;
    await _installApk();
  }

  void _onInstallStatus(String status, String message) {
    if (!mounted) return;
    setState(() {
      switch (status) {
        case 'pending':
          _installMsg = 'أكّد التثبيت في نافذة النظام';
          break;
        case 'success':
          _installing = false;
          _installMsg = 'تم تثبيت التطبيق بنجاح';
          break;
        case 'cancelled':
          _installing = false;
          _installMsg = 'تم إلغاء التثبيت';
          break;
        default:
          _installing = false;
          _installMsg = null;
          _errorMsg = message.isEmpty ? 'فشل التثبيت' : 'فشل التثبيت: $message';
      }
    });
  }

  Future<void> _saveCopyToDownloads() async {
    final apk = _apkFile;
    if (apk == null) return;
    try {
      final saved = await NativeBridge.saveApkToDownloads(
        apk.path,
        displayName(widget.repo.name),
      );
      if (!mounted) return;
      setState(() => _savedApk = saved);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تم حفظ نسخة في ${saved.displayPath}')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMsg = e.toString());
    }
  }

  ({String label, Color color, IconData icon, bool spinning}) _runMeta(
      WorkflowRunInfo? r,
      {bool row = false}) {
    if (!row && _cancelling && r != null && r.isActive) {
      return (
        label: 'جارٍ الإيقاف...',
        color: C.warn,
        icon: Icons.stop_circle_outlined,
        spinning: true,
      );
    }
    if (!row && _searchingCommitRun) {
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
      onRefresh: () => _loadLatest(silent: true),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          if (_refreshing) ...<Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: const LinearProgressIndicator(
                minHeight: 2.5,
                backgroundColor: C.border,
                color: C.accent,
              ),
            ),
            const SizedBox(height: 10),
          ],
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
                        _currentRun!.isActive
                            ? 'المدة ${_elapsed(_currentRun!.createdAt)}'
                            : formatRelativeTime(_currentRun!.createdAt),
                        textDirection: TextDirection.ltr,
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

                  // نجاح البناء: تنزيل (مضغوط) ← فك ضغط داخل التطبيق ← تثبيت فوري
                  if (_currentRun != null && _currentRun!.isSuccess) ...<Widget>[
                    const SizedBox(height: 14),
                    PButton(
                      label: _downloadingApk
                          ? '$_apkPhase (${(_downloadProgress * 100).round()}%)'
                          : (_installing
                              ? 'جارٍ التثبيت...'
                              : 'تنزيل وتثبيت التطبيق'),
                      icon: Icons.install_mobile_rounded,
                      height: 48,
                      onPressed:
                          (_downloadingApk || _installing) ? null : _downloadApk,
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
                    if (_apkFile != null) ...<Widget>[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: boxDeco(C.bg),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Row(children: <Widget>[
                              Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: C.ok.withValues(alpha: .13),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Icon(Icons.android_rounded,
                                    size: 22, color: C.ok),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      _apkFile!.fileName,
                                      textDirection: TextDirection.ltr,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'APK • ${formatBytes(_apkFile!.size)} • جاهز للتثبيت',
                                      style: const TextStyle(
                                          fontSize: 12, color: C.muted),
                                    ),
                                  ],
                                ),
                              ),
                            ]),
                            if (_installMsg != null) ...<Widget>[
                              const SizedBox(height: 10),
                              Text(
                                _installMsg!,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  height: 1.45,
                                  color: _installMsg!.startsWith('تم تثبيت')
                                      ? C.ok
                                      : C.muted,
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            Row(children: <Widget>[
                              Expanded(
                                child: OButton(
                                  label: 'تثبيت',
                                  icon: Icons.install_mobile_rounded,
                                  height: 42,
                                  onPressed: _installing ? null : _installApk,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: OButton(
                                  label: 'حفظ نسخة',
                                  icon: Icons.download_rounded,
                                  height: 42,
                                  onPressed: _saveCopyToDownloads,
                                ),
                              ),
                            ]),
                            if (_savedApk != null) ...<Widget>[
                              const SizedBox(height: 8),
                              Text(
                                'تم الحفظ: ${_savedApk!.displayPath}',
                                textDirection: TextDirection.ltr,
                                textAlign: TextAlign.right,
                                style: const TextStyle(
                                    fontSize: 12, color: C.ok),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],

                  // فشل البناء: الخطوة الفاشلة + سطور الخطأ المصفاة + نسخ + عرض اللوج كاملاً
                  if (_currentRun != null && _currentRun!.isFailed) ...<Widget>[
                    const SizedBox(height: 12),
                    if (_logFailed && _failedSummary == null && !_loadingLog)
                      Row(children: <Widget>[
                        const Icon(Icons.error_outline_rounded,
                            size: 16, color: C.error),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text('تعذر تحميل سجل الخطأ',
                              style:
                                  TextStyle(fontSize: 13, color: C.muted)),
                        ),
                        TextButton(
                          onPressed: () => _syncRunDetails(_currentRun!),
                          child: const Text('إعادة المحاولة'),
                        ),
                      ])
                    else if (_loadingLog || _failedSummary == null)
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

            if (_noteMsg != null) ...<Widget>[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: C.warn.withValues(alpha: .10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: C.warn.withValues(alpha: .45)),
                ),
                child: Text(
                  _noteMsg!,
                  style: const TextStyle(
                      fontSize: 13, color: C.warn, height: 1.45),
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
                        onPressed: (_busyAction ||
                                _currentRun == null ||
                                _currentRun!.isActive)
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
                          label: _cancelling ? 'جارٍ الإيقاف...' : 'إيقاف',
                          icon: Icons.stop_circle_outlined,
                          danger: true,
                          height: 44,
                          onPressed:
                              (_busyAction || _cancelling) ? null : _cancelRun,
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
                        onPressed: (_busyAction ||
                                _currentRun == null ||
                                _currentRun!.isActive)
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
                        final rm = _runMeta(r, row: true);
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
