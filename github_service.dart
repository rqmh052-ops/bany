import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';

import 'config.dart';

// ───────── استثناءات GitHub ─────────
class UploadCancelledException implements Exception {
  const UploadCancelledException();
  @override
  String toString() => 'تم إلغاء الرفع';
}

class UnauthorizedException implements Exception {
  const UnauthorizedException();
  @override
  String toString() => 'انتهت صلاحية الجلسة، يرجى تسجيل الدخول مجدداً';
}

class GithubApiException implements Exception {
  const GithubApiException(
    this.statusCode,
    this.userMessage, {
    this.rawMessage = '',
    this.retryAfterSeconds,
  });

  final int statusCode;
  final String userMessage;
  final String rawMessage;
  final int? retryAfterSeconds;

  bool get isNetwork => statusCode == 0;

  bool get isTransient {
    if (statusCode == 429 || statusCode >= 500) return true;
    if (statusCode == 403) {
      final low = rawMessage.toLowerCase();
      return low.contains('rate limit') || low.contains('secondary rate');
    }
    return false;
  }

  @override
  String toString() => userMessage;
}

// ───────── مراقب الاتصال (يخفي التحذير تلقائياً عند عودة الشبكة) ─────────
class ConnectionMonitor {
  ConnectionMonitor._();
  static final ConnectionMonitor instance = ConnectionMonitor._();

  /// true = متصل أو غير معروف، false = انقطاع مؤكد
  final ValueNotifier<bool> online = ValueNotifier<bool>(true);

  /// يزداد في كل مرة يعود فيها الاتصال بعد انقطاع
  final ValueNotifier<int> restored = ValueNotifier<int>(0);

  /// true لثانيتين بعد عودة الاتصال لعرض رسالة «عاد الاتصال»
  final ValueNotifier<bool> justRestored = ValueNotifier<bool>(false);

  Timer? _probe;
  Timer? _hideTimer;
  bool _probing = false;

  void reportFailure() {
    if (online.value) {
      online.value = false;
      justRestored.value = false;
    }
    _probe ??= Timer.periodic(const Duration(seconds: 4), (_) => probeNow());
  }

  void reportSuccess() {
    if (!online.value) _markRestored();
  }

  void _markRestored() {
    _probe?.cancel();
    _probe = null;
    online.value = true;
    restored.value++;
    justRestored.value = true;
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 2), () {
      justRestored.value = false;
    });
  }

  /// فحص خفيف بالاتصال المباشر (لا يستهلك حد طلبات GitHub)
  Future<void> probeNow() async {
    if (_probing) return;
    _probing = true;
    try {
      final s = await Socket.connect(
        'api.github.com',
        443,
        timeout: const Duration(seconds: 4),
      );
      s.destroy();
      if (!online.value) _markRestored();
    } catch (_) {
      // ما زال الاتصال منقطعاً
    } finally {
      _probing = false;
    }
  }
}

// ───────── تخزين محلي خفيف (يعمل بدون سيرفر) ─────────
class LocalCache {
  static Future<dynamic> read(String key) async {
    try {
      final raw = await NativeBridge.cacheGet(key);
      if (raw == null || raw.isEmpty) return null;
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(String key, Object? value,
      {int maxBytes = 600 * 1024}) async {
    try {
      final raw = jsonEncode(value);
      if (raw.length > maxBytes) return;
      await NativeBridge.cachePut(key, raw);
    } catch (_) {}
  }

  static Future<void> clearAll() async {
    try {
      await NativeBridge.cacheClear();
    } catch (_) {}
  }
}

// ───────── النماذج ─────────
class DeviceCodeInfo {
  const DeviceCodeInfo({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.interval,
    required this.expiresAtMs,
  });

  final String deviceCode;
  final String userCode;
  final String verificationUri;
  final int interval;
  final int expiresAtMs;

  bool get isExpired => DateTime.now().millisecondsSinceEpoch >= expiresAtMs;
}

enum DevicePollStatus { authorized, pending, slowDown, expired, denied, error }

class DevicePollResult {
  const DevicePollResult({
    required this.status,
    this.accessToken,
    this.newInterval,
    this.errorMessage,
  });

  final DevicePollStatus status;
  final String? accessToken;
  final int? newInterval;
  final String? errorMessage;
}

class GithubUser {
  const GithubUser({
    required this.login,
    required this.name,
    required this.avatarUrl,
  });

  final String login;
  final String name;
  final String avatarUrl;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'login': login,
        'name': name,
        'avatarUrl': avatarUrl,
      };

  factory GithubUser.fromJson(Map<String, dynamic> m) => GithubUser(
        login: m['login']?.toString() ?? '',
        name: m['name']?.toString() ?? '',
        avatarUrl: m['avatarUrl']?.toString() ?? '',
      );
}

class GithubRepo {
  const GithubRepo({
    required this.owner,
    required this.name,
    required this.fullName,
    required this.isPrivate,
    required this.defaultBranch,
    this.topics = const <String>[],
    this.updatedAt,
  });

  final String owner;
  final String name;
  final String fullName;
  final bool isPrivate;
  final String defaultBranch;
  final List<String> topics;
  final DateTime? updatedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'owner': owner,
        'name': name,
        'fullName': fullName,
        'isPrivate': isPrivate,
        'defaultBranch': defaultBranch,
        'topics': topics,
        'updatedAt': updatedAt?.toIso8601String(),
      };

  factory GithubRepo.fromJson(Map<String, dynamic> m) => GithubRepo(
        owner: m['owner']?.toString() ?? '',
        name: m['name']?.toString() ?? '',
        fullName: m['fullName']?.toString() ?? '',
        isPrivate: m['isPrivate'] == true,
        defaultBranch: m['defaultBranch']?.toString() ?? 'main',
        topics: ((m['topics'] as List<dynamic>?) ?? const <dynamic>[])
            .map((e) => e.toString())
            .toList(),
        updatedAt: m['updatedAt'] == null
            ? null
            : DateTime.tryParse(m['updatedAt'].toString()),
      );
}

enum ProjectsFilterMode { all, appOnly }

/// طبقة تصفية المشاريع المفصولة لتسهيل استبدالها مستقبلاً بقاعدة بيانات محلية.
class ProjectsFilter {
  const ProjectsFilter();

  bool isAppProject(GithubRepo repo) {
    if (repo.name.toLowerCase().startsWith(kRepoPrefix.toLowerCase())) {
      return true;
    }
    for (final t in repo.topics) {
      if (t.toLowerCase() == kAppTopic) return true;
    }
    return false;
  }

  List<GithubRepo> apply(
    List<GithubRepo> repos, {
    required ProjectsFilterMode mode,
    String query = '',
  }) {
    final q = query.trim().toLowerCase();
    return repos.where((r) {
      if (mode == ProjectsFilterMode.appOnly && !isAppProject(r)) {
        return false;
      }
      if (q.isNotEmpty) {
        final shown = displayName(r.name).toLowerCase();
        if (!shown.contains(q)) return false;
      }
      return true;
    }).toList();
  }
}

class ExtractedFile {
  const ExtractedFile({
    required this.path,
    required this.absPath,
    required this.size,
  });

  final String path;
  final String absPath;
  final int size;
}

class ExtractedZip {
  const ExtractedZip({
    required this.outDir,
    required this.files,
    required this.skippedLarge,
  });

  final String outDir;
  final List<ExtractedFile> files;
  final List<String> skippedLarge;
}

class UploadResult {
  const UploadResult({
    required this.repo,
    required this.commitSha,
    required this.uploadedCount,
    required this.skippedLarge,
    required this.hasUploadedWorkflow,
  });

  final GithubRepo repo;
  final String commitSha;
  final int uploadedCount;
  final List<String> skippedLarge;
  final bool hasUploadedWorkflow;
}

/// مرجع لـ blob موجود لإعادة التسمية داخل commitChanges بدون إعادة رفع المحتوى.
class ExistingBlobRef {
  const ExistingBlobRef(this.sha);
  final String sha;
}

class RepoTreeEntry {
  const RepoTreeEntry({
    required this.path,
    required this.type,
    required this.sha,
    required this.size,
  });

  final String path;
  final String type; // 'blob' أو 'tree'
  final String sha;
  final int size;

  bool get isDir => type == 'tree';
  bool get isFile => type == 'blob';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'p': path,
        't': type,
        's': sha,
        'z': size,
      };

  factory RepoTreeEntry.fromJson(Map<String, dynamic> m) => RepoTreeEntry(
        path: m['p']?.toString() ?? '',
        type: m['t']?.toString() ?? 'blob',
        sha: m['s']?.toString() ?? '',
        size: (m['z'] as num?)?.toInt() ?? 0,
      );
}

class RepoTreeResult {
  const RepoTreeResult({
    required this.entries,
    required this.truncated,
    required this.sha,
  });

  final List<RepoTreeEntry> entries;
  final bool truncated;
  final String sha;
}

class WorkflowInfo {
  const WorkflowInfo({
    required this.id,
    required this.name,
    required this.path,
    required this.state,
  });

  final int id;
  final String name;
  final String path;
  final String state;
}

class WorkflowRunInfo {
  const WorkflowRunInfo({
    required this.id,
    required this.status,
    required this.conclusion,
    required this.htmlUrl,
    required this.name,
    required this.headSha,
    required this.event,
    this.createdAt,
  });

  final int id;
  final String status; // queued, in_progress, completed, waiting, ...
  final String? conclusion; // success, failure, cancelled, timed_out, ...
  final String htmlUrl;
  final String name;
  final String headSha;
  final String event;
  final DateTime? createdAt;

  bool get isCompleted => status == 'completed';
  bool get isSuccess => isCompleted && conclusion == 'success';
  bool get isCancelled => isCompleted && conclusion == 'cancelled';
  bool get isFailed => isCompleted && !isSuccess && !isCancelled;
  bool get isActive => !isCompleted;
}

class JobStepInfo {
  const JobStepInfo({
    required this.name,
    required this.status,
    required this.conclusion,
    required this.number,
  });

  final String name;
  final String status;
  final String? conclusion;
  final int number;
}

class WorkflowJobInfo {
  const WorkflowJobInfo({
    required this.id,
    required this.name,
    required this.status,
    required this.conclusion,
    required this.steps,
  });

  final int id;
  final String name;
  final String status;
  final String? conclusion;
  final List<JobStepInfo> steps;
}

class FailedLogSummary {
  const FailedLogSummary({
    required this.stepName,
    required this.filteredError,
    required this.fullLog,
  });

  final String stepName;
  final String filteredError;
  final String fullLog;
}

class ArtifactInfo {
  const ArtifactInfo({
    required this.id,
    required this.name,
    required this.sizeInBytes,
    required this.expired,
    this.createdAt,
  });

  final int id;
  final String name;
  final int sizeInBytes;
  final bool expired;
  final DateTime? createdAt;
}

class SavedApkResult {
  const SavedApkResult({
    required this.uri,
    required this.fileName,
    required this.displayPath,
  });

  final String uri;
  final String fileName;
  final String displayPath;
}

class ApkFileInfo {
  const ApkFileInfo({
    required this.path,
    required this.fileName,
    required this.size,
  });

  final String path;
  final String fileName;
  final int size;
}

// ───────── الجسر الأصلي مع أندرويد ─────────
class NativeBridge {
  static const MethodChannel _ch = MethodChannel('bynbuild/native');

  static void Function(String status, String message)? _installListener;
  static bool _handlerReady = false;

  /// يستمع لنتيجة التثبيت القادمة من نظام أندرويد (pending / success / cancelled / failure).
  static void setInstallListener(
      void Function(String status, String message)? listener) {
    _installListener = listener;
    if (_handlerReady) return;
    _handlerReady = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'installStatus') {
        final args = call.arguments;
        if (args is Map) {
          _installListener?.call(
            args['status']?.toString() ?? 'failure',
            args['message']?.toString() ?? '',
          );
        }
      }
      return null;
    });
  }

  /// يفك APK من حزمة الـ artifact المضغوطة إلى مساحة التطبيق الخاصة (ويحذف الـ ZIP).
  static Future<ApkFileInfo> extractApkPrivate(
    String zipPath,
    String baseName,
  ) async {
    final raw = await _ch.invokeMapMethod<String, dynamic>(
      'extractApkPrivate',
      <String, dynamic>{'zipPath': zipPath, 'baseName': baseName},
    );
    if (raw == null) throw Exception('تعذر استخراج ملف APK من الحزمة');
    return ApkFileInfo(
      path: raw['path']?.toString() ?? '',
      fileName: raw['fileName']?.toString() ?? 'app.apk',
      size: (raw['size'] as num?)?.toInt() ?? 0,
    );
  }

  static Future<SavedApkResult> saveApkToDownloads(
    String path,
    String name,
  ) async {
    final raw = await _ch.invokeMapMethod<String, dynamic>(
      'saveApkToDownloads',
      <String, dynamic>{'path': path, 'name': name},
    );
    if (raw == null) throw Exception('تعذر حفظ الملف في التنزيلات');
    return SavedApkResult(
      uri: raw['uri']?.toString() ?? '',
      fileName: raw['fileName']?.toString() ?? 'app.apk',
      displayPath: raw['displayPath']?.toString() ?? '',
    );
  }

  static Future<bool> canInstallApks() async {
    try {
      return (await _ch.invokeMethod<bool>('canInstallApks')) == true;
    } catch (_) {
      return false;
    }
  }

  /// 'started' أو 'needs_permission'
  static Future<String> installApk(String path) async {
    final r = await _ch.invokeMethod<String>(
      'installApk',
      <String, dynamic>{'path': path},
    );
    return r ?? 'started';
  }

  static Future<String?> cacheGet(String key) async {
    try {
      return await _ch.invokeMethod<String>('cacheGet', <String, dynamic>{'key': key});
    } catch (_) {
      return null;
    }
  }

  static Future<void> cachePut(String key, String value) async {
    try {
      await _ch.invokeMethod<bool>(
          'cachePut', <String, dynamic>{'key': key, 'value': value});
    } catch (_) {}
  }

  static Future<void> cacheClear() async {
    try {
      await _ch.invokeMethod<bool>('cacheClear');
    } catch (_) {}
  }

  static Future<void> setKeepScreenOn(bool on) async {
    try {
      await _ch.invokeMethod<bool>('keepScreenOn', <String, dynamic>{'on': on});
    } catch (_) {}
  }

  static Future<void> saveToken(String token) async {
    await _ch.invokeMethod<bool>('saveToken', <String, dynamic>{'token': token});
  }

  static Future<String?> getToken() async {
    final v = await _ch.invokeMethod<String>('getToken');
    return (v == null || v.isEmpty) ? null : v;
  }

  static Future<void> deleteToken() async {
    await _ch.invokeMethod<bool>('deleteToken');
  }

  static Future<String> getLang() async {
    try {
      final v = await _ch.invokeMethod<String>('getLang');
      return v == 'en' ? 'en' : 'ar';
    } catch (_) {
      return 'ar';
    }
  }

  static Future<void> saveLang(String lang) async {
    try {
      await _ch.invokeMethod<bool>(
        'saveLang',
        <String, dynamic>{'lang': lang == 'en' ? 'en' : 'ar'},
      );
    } catch (_) {}
  }

  static Future<ProjectsFilterMode> getProjectsFilter() async {
    try {
      final v = await _ch.invokeMethod<String>('getProjectsFilter');
      return v == 'app_only'
          ? ProjectsFilterMode.appOnly
          : ProjectsFilterMode.all;
    } catch (_) {
      return ProjectsFilterMode.appOnly;
    }
  }

  static Future<void> saveProjectsFilter(ProjectsFilterMode mode) async {
    try {
      await _ch.invokeMethod<bool>(
        'saveProjectsFilter',
        <String, dynamic>{
          'mode': mode == ProjectsFilterMode.appOnly ? 'app_only' : 'all',
        },
      );
    } catch (_) {}
  }

  static Future<void> saveDeviceFlow(DeviceCodeInfo info) async {
    await _ch.invokeMethod<bool>('saveDeviceFlow', <String, dynamic>{
      'deviceCode': info.deviceCode,
      'userCode': info.userCode,
      'verificationUri': info.verificationUri,
      'interval': info.interval,
      'expiresAtMs': info.expiresAtMs,
    });
  }

  static Future<DeviceCodeInfo?> getDeviceFlow() async {
    try {
      final raw = await _ch.invokeMapMethod<String, dynamic>('getDeviceFlow');
      if (raw == null) return null;
      final dc = raw['deviceCode']?.toString() ?? '';
      final uc = raw['userCode']?.toString() ?? '';
      final uri = raw['verificationUri']?.toString() ?? 'https://github.com/login/device';
      final interval = (raw['interval'] as num?)?.toInt() ?? 5;
      final expiresAtMs = (raw['expiresAtMs'] as num?)?.toInt() ?? 0;
      if (dc.isEmpty || uc.isEmpty || expiresAtMs <= 0) return null;
      return DeviceCodeInfo(
        deviceCode: dc,
        userCode: uc,
        verificationUri: uri,
        interval: interval < 5 ? 5 : interval,
        expiresAtMs: expiresAtMs,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> clearDeviceFlow() async {
    try {
      await _ch.invokeMethod<bool>('clearDeviceFlow');
    } catch (_) {}
  }

  static Future<ExtractedZip> extractZip(String zipPath) async {
    final raw = await _ch.invokeMapMethod<String, dynamic>(
      'extractZip',
      <String, dynamic>{'zipPath': zipPath},
    );
    if (raw == null) {
      throw Exception('فشل فك ضغط ملف ZIP');
    }
    final outDir = raw['outDir']?.toString() ?? '';
    final rawFiles = (raw['files'] as List<dynamic>?) ?? const <dynamic>[];
    final files = <ExtractedFile>[];
    for (final item in rawFiles) {
      if (item is Map) {
        files.add(ExtractedFile(
          path: item['path']?.toString() ?? '',
          absPath: item['absPath']?.toString() ?? '',
          size: (item['size'] as num?)?.toInt() ?? 0,
        ));
      }
    }
    final rawSkipped = (raw['skippedLarge'] as List<dynamic>?) ?? const <dynamic>[];
    final skipped = rawSkipped.map((e) => e.toString()).toList();
    return ExtractedZip(outDir: outDir, files: files, skippedLarge: skipped);
  }

  static Future<SavedApkResult> extractAndSaveApk(
    String zipPath,
    String baseName,
  ) async {
    final raw = await _ch.invokeMapMethod<String, dynamic>(
      'extractAndSaveApk',
      <String, dynamic>{'zipPath': zipPath, 'baseName': baseName},
    );
    if (raw == null) {
      throw Exception('تعذر استخراج ملف APK من الحزمة');
    }
    return SavedApkResult(
      uri: raw['uri']?.toString() ?? '',
      fileName: raw['fileName']?.toString() ?? 'app.apk',
      displayPath: raw['displayPath']?.toString() ?? '',
    );
  }

  static Future<bool> shareApk(String uri) async {
    try {
      final ok = await _ch.invokeMethod<bool>(
        'shareApk',
        <String, dynamic>{'uri': uri},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }
}

// ───────── خدمة GitHub API ─────────
class GithubService {
  GithubService._();
  static final GithubService instance = GithubService._();

  static const String _apiBase = 'https://api.github.com';
  static const String _userAgent = 'bynBuild-Android';
  static const int _blobConcurrency = 4;
  static const int kMaxUploadFileBytes = 100 * 1024 * 1024;

  HttpClient _http = _newClient();

  static HttpClient _newClient() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 8);

  static final Object _retryZoneKey = Object();

  final Map<String, String> _etags = <String, String>{};
  final Map<String, dynamic> _etagBodies = <String, dynamic>{};

  /// يستبدل العميل بعد انقطاع الشبكة حتى لا نعيد استخدام اتصالات ميتة.
  void _resetClient() {
    final old = _http;
    _http = _newClient();
    try {
      old.close();
    } catch (_) {}
  }

  GithubApiException _netFail(HttpClientRequest? req, String msg, String raw) {
    try {
      req?.abort();
    } catch (_) {}
    _resetClient();
    ConnectionMonitor.instance.reportFailure();
    return GithubApiException(0, msg, rawMessage: raw);
  }

  Future<({int status, String body, HttpHeaders headers})> _send({
    required String method,
    required Uri uri,
    Map<String, String>? headers,
    Object? jsonBody,
    bool followRedirects = true,
  }) async {
    HttpClientRequest? req;
    try {
      final r =
          await _http.openUrl(method, uri).timeout(const Duration(seconds: 25));
      req = r;
      r.followRedirects = followRedirects;
      r.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      if (headers != null) {
        headers.forEach((k, v) => r.headers.set(k, v));
      }
      var closeTimeout = 45;
      if (jsonBody != null) {
        final bytes = utf8.encode(jsonEncode(jsonBody));
        r.headers
            .set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
        r.contentLength = bytes.length;
        r.add(bytes);
        // نفترض سرعة رفع لا تقل عن ~20 ك.ب/ث حتى لا نقطع الملفات الكبيرة
        closeTimeout = 45 + bytes.length ~/ 20000;
      }
      final res = await r.close().timeout(Duration(seconds: closeTimeout));
      final rawBytes = await res
          .fold<List<int>>(
            <int>[],
            (acc, chunk) => acc..addAll(chunk),
          )
          .timeout(const Duration(seconds: 60));
      final text = utf8.decode(rawBytes, allowMalformed: true);
      ConnectionMonitor.instance.reportSuccess();
      return (status: res.statusCode, body: text, headers: res.headers);
    } on SocketException {
      throw _netFail(
          req, 'تعذر الاتصال بالإنترنت، تحقق من الشبكة وحاول مجدداً', 'socket');
    } on TimeoutException {
      throw _netFail(
          req, 'انتهت مهلة الاتصال بخادم GitHub، حاول مجدداً', 'timeout');
    } on HandshakeException {
      throw _netFail(req,
          'فشل الاتصال الآمن مع GitHub، تحقق من التاريخ والوقت أو الشبكة', 'tls');
    } on IOException {
      throw _netFail(
          req, 'انقطع الاتصال أثناء الطلب، حاول مجدداً', 'io');
    }
  }

  String _extractRawMessage(String body, int status) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final msg = decoded['message']?.toString() ?? '';
        final errors = decoded['errors'];
        if (errors is List && errors.isNotEmpty) {
          final extra = errors
              .map((e) => e is Map
                  ? (e['message']?.toString() ?? e['code']?.toString() ?? '')
                  : e.toString())
              .where((s) => s.isNotEmpty)
              .join(' | ');
          if (extra.isNotEmpty) return msg.isEmpty ? extra : '$msg ($extra)';
        }
        if (msg.isNotEmpty) return msg;
      }
    } catch (_) {}
    final trimmed = body.trim();
    return trimmed.isEmpty ? 'HTTP $status' : trimmed;
  }

  String _friendlyError(int status, String raw) {
    final low = raw.toLowerCase();
    if (status == 422) {
      if (low.contains('name already exists')) {
        return 'هذا الاسم مستخدم، اختر اسماً آخر';
      }
      if (low.contains('workflow_dispatch') || low.contains('does not have')) {
        return 'ملف البناء في هذا المشروع لا يدعم التشغيل اليدوي';
      }
      if (low.contains('not a fast forward') || low.contains('update is not a fast forward')) {
        return 'تغيّر محتوى المشروع أثناء الحفظ، أعد المحاولة';
      }
      return 'تعذر تنفيذ الطلب بسبب بيانات غير صالحة';
    }
    if (status == 403) {
      if (low.contains('rate limit') || low.contains('secondary rate')) {
        return 'تم تجاوز حد طلبات GitHub مؤقتاً، انتظر قليلاً ثم أعد المحاولة';
      }
      return 'لا تملك صلاحية كافية لتنفيذ هذا الإجراء';
    }
    if (status == 404) {
      return 'العنصر المطلوب غير موجود على GitHub';
    }
    if (status == 409) {
      if (low.contains('empty')) {
        return 'المستودع فارغ حالياً ولا يحتوي على فرع نشط';
      }
      return 'حدث تعارض في تحديث المشروع، أعد المحاولة';
    }
    if (status == 429) {
      return 'طلبات كثيرة في وقت قصير، انتظر قليلاً ثم أعد المحاولة';
    }
    if (status >= 500) {
      return 'خادم GitHub يواجه عطلاً مؤقتاً، حاول بعد قليل';
    }
    return 'تعذر إكمال العملية على GitHub (رمز $status)';
  }

  int? _parseRetryAfter(HttpHeaders headers) {
    final v = headers.value('retry-after');
    if (v == null) return null;
    final sec = int.tryParse(v.trim());
    if (sec != null && sec > 0) return sec.clamp(1, 30);
    return null;
  }

  Future<dynamic> _apiJson({
    required String token,
    required String method,
    required String path,
    Object? body,
    bool etag = false,
  }) async {
    // القراءات تُعاد تلقائياً عند الأخطاء المؤقتة (إلا داخل _withRetry لتفادي التضاعف)
    if (method == 'GET' && Zone.current[_retryZoneKey] != true) {
      return _withRetry(() => _apiJsonOnce(
            token: token,
            method: method,
            path: path,
            body: body,
            etag: etag,
          ));
    }
    return _apiJsonOnce(
      token: token,
      method: method,
      path: path,
      body: body,
      etag: etag,
    );
  }

  Future<dynamic> _apiJsonOnce({
    required String token,
    required String method,
    required String path,
    Object? body,
    bool etag = false,
  }) async {
    final key = '${token.hashCode}|$path';
    final useEtag = etag && method == 'GET';
    final headers = <String, String>{
      'Accept': 'application/vnd.github+json',
      'Authorization': 'Bearer $token',
      'X-GitHub-Api-Version': '2022-11-28',
    };
    if (useEtag) {
      final t = _etags[key];
      if (t != null && _etagBodies.containsKey(key)) {
        headers['If-None-Match'] = t;
      }
    }
    final res = await _send(
      method: method,
      uri: Uri.parse('$_apiBase$path'),
      headers: headers,
      jsonBody: body,
    );
    if (res.status == 304 && useEtag && _etagBodies.containsKey(key)) {
      return _etagBodies[key];
    }
    if (res.status == 401) {
      throw const UnauthorizedException();
    }
    if (res.status < 200 || res.status >= 300) {
      final raw = _extractRawMessage(res.body, res.status);
      throw GithubApiException(
        res.status,
        _friendlyError(res.status, raw),
        rawMessage: raw,
        retryAfterSeconds: _parseRetryAfter(res.headers),
      );
    }
    if (res.body.trim().isEmpty) return null;
    final decoded = jsonDecode(res.body);
    if (useEtag) {
      final t = res.headers.value('etag');
      if (t != null) {
        if (_etagBodies.length > 150) {
          _etagBodies.clear();
          _etags.clear();
        }
        _etags[key] = t;
        _etagBodies[key] = decoded;
      }
    }
    return decoded;
  }

  Future<void> _waitOnline(Duration max) async {
    final end = DateTime.now().add(max);
    while (!ConnectionMonitor.instance.online.value &&
        DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }

  /// patient: عند انقطاع الشبكة ننتظر عودتها (حتى ~5 دقائق) بدل الفشل الفوري، لعمليات الرفع.
  Future<T> _withRetry<T>(
    Future<T> Function() action, {
    bool patient = false,
  }) async {
    const delays = <int>[1, 2, 4];
    var netWaits = 0;
    for (var attempt = 0; ; attempt++) {
      try {
        return await runZoned<Future<T>>(
          action,
          zoneValues: <Object?, Object?>{_retryZoneKey: true},
        );
      } on GithubApiException catch (e) {
        if (patient && e.statusCode == 0 && netWaits < 20) {
          netWaits++;
          await _waitOnline(const Duration(seconds: 15));
          attempt--;
          continue;
        }
        final retryable = e.isTransient || e.statusCode == 0;
        if (!retryable || attempt >= delays.length) rethrow;
        final waitSec = e.retryAfterSeconds ?? delays[attempt];
        await Future<void>.delayed(Duration(seconds: waitSec));
      }
    }
  }

  String _encodeBranch(String branch) =>
      branch.split('/').map(Uri.encodeComponent).join('/');

  // ── Device Flow ──
  Future<DeviceCodeInfo> requestDeviceCode() async {
    final clientId = kGithubClientId.trim();
    if (clientId.isEmpty || clientId == 'PUT_YOUR_GITHUB_CLIENT_ID_HERE') {
      throw Exception('يرجى إعداد معرّف التطبيق في ملف الإعدادات أولاً');
    }
    final res = await _send(
      method: 'POST',
      uri: Uri.parse('https://github.com/login/device/code'),
      headers: const <String, String>{'Accept': 'application/json'},
      jsonBody: <String, dynamic>{
        'client_id': clientId,
        'scope': 'repo workflow',
      },
    );
    if (res.status < 200 || res.status >= 300) {
      final raw = _extractRawMessage(res.body, res.status);
      throw GithubApiException(res.status, _friendlyError(res.status, raw),
          rawMessage: raw);
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    if (data['error'] != null) {
      throw const GithubApiException(
        400,
        'تعذر بدء تسجيل الدخول عبر GitHub، تحقق من إعدادات التطبيق',
      );
    }
    final expiresIn = (data['expires_in'] as num?)?.toInt() ?? 900;
    final interval = (data['interval'] as num?)?.toInt() ?? 5;
    final expiresAtMs =
        DateTime.now().millisecondsSinceEpoch + (expiresIn * 1000);
    return DeviceCodeInfo(
      deviceCode: data['device_code']?.toString() ?? '',
      userCode: data['user_code']?.toString() ?? '',
      verificationUri:
          data['verification_uri']?.toString() ?? 'https://github.com/login/device',
      interval: interval < 5 ? 5 : interval,
      expiresAtMs: expiresAtMs,
    );
  }

  Future<DevicePollResult> pollDeviceToken(String deviceCode) async {
    final res = await _send(
      method: 'POST',
      uri: Uri.parse('https://github.com/login/oauth/access_token'),
      headers: const <String, String>{'Accept': 'application/json'},
      jsonBody: <String, dynamic>{
        'client_id': kGithubClientId.trim(),
        'device_code': deviceCode,
        'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
      },
    );
    if (res.status < 200 || res.status >= 300) {
      final raw = _extractRawMessage(res.body, res.status);
      return DevicePollResult(
        status: DevicePollStatus.error,
        errorMessage: _friendlyError(res.status, raw),
      );
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final token = data['access_token']?.toString();
    if (token != null && token.isNotEmpty) {
      return DevicePollResult(
        status: DevicePollStatus.authorized,
        accessToken: token,
      );
    }
    final err = data['error']?.toString() ?? '';
    switch (err) {
      case 'authorization_pending':
        return const DevicePollResult(status: DevicePollStatus.pending);
      case 'slow_down':
        return DevicePollResult(
          status: DevicePollStatus.slowDown,
          newInterval: (data['interval'] as num?)?.toInt(),
        );
      case 'expired_token':
        return const DevicePollResult(
          status: DevicePollStatus.expired,
          errorMessage: 'انتهت صلاحية الرمز، اضغط «تجديد الكود» للمتابعة',
        );
      case 'access_denied':
        return const DevicePollResult(
          status: DevicePollStatus.denied,
          errorMessage: 'تم رفض صلاحية الدخول من GitHub',
        );
      default:
        return const DevicePollResult(
          status: DevicePollStatus.error,
          errorMessage: 'تعذر إكمال تسجيل الدخول، حاول مجدداً',
        );
    }
  }

  // ── المستخدم والمشاريع ──
  Future<GithubUser> getCurrentUser(String token) async {
    final data = await _apiJson(token: token, method: 'GET', path: '/user')
        as Map<String, dynamic>;
    return GithubUser(
      login: data['login']?.toString() ?? '',
      name: data['name']?.toString() ?? '',
      avatarUrl: data['avatar_url']?.toString() ?? '',
    );
  }

  GithubRepo _parseRepo(Map<String, dynamic> item) {
    final ownerMap = item['owner'] as Map<String, dynamic>?;
    final rawTopics = (item['topics'] as List<dynamic>?) ?? const <dynamic>[];
    final updatedStr = item['updated_at']?.toString() ?? item['pushed_at']?.toString();
    return GithubRepo(
      owner: ownerMap?['login']?.toString() ?? '',
      name: item['name']?.toString() ?? '',
      fullName: item['full_name']?.toString() ?? '',
      isPrivate: item['private'] == true,
      defaultBranch: item['default_branch']?.toString() ?? 'main',
      topics: rawTopics.map((e) => e.toString()).toList(),
      updatedAt: updatedStr != null ? DateTime.tryParse(updatedStr) : null,
    );
  }

  /// جلب كل مستودعات الحساب عبر الترقيم (pagination) مرتبة حسب آخر تحديث.
  Future<List<GithubRepo>> listAllUserRepos(String token) async {
    final out = <GithubRepo>[];
    var page = 1;
    while (true) {
      final data = await _apiJson(
        token: token,
        method: 'GET',
        path: '/user/repos?per_page=100&sort=updated&direction=desc&page=$page',
      ) as List<dynamic>;
      for (final item in data) {
        if (item is Map<String, dynamic>) {
          out.add(_parseRepo(item));
        }
      }
      if (data.length < 100) break;
      page++;
    }
    return out;
  }

  /// إنشاء مستودع جديد بالبادئة المخفية وإضافة الوسم bynbuild-app (تجاهل فشل الوسم بصمت).
  Future<GithubRepo> createProjectRepo(
    String token, {
    required String projectName,
    required bool isPrivate,
  }) async {
    final actualName = toRepoName(projectName);
    final data = await _apiJson(
      token: token,
      method: 'POST',
      path: '/user/repos',
      body: <String, dynamic>{
        'name': actualName,
        'private': isPrivate,
        'auto_init': true,
      },
    ) as Map<String, dynamic>;
    final repo = _parseRepo(data);
    try {
      await _apiJson(
        token: token,
        method: 'PUT',
        path: '/repos/${repo.owner}/${repo.name}/topics',
        body: <String, dynamic>{
          'names': <String>[kAppTopic],
        },
      );
    } catch (_) {
      // فشل إضافة الوسم لا يُفشل الرفع
    }
    return repo;
  }

  Future<String> _createBlob(
    String token,
    String owner,
    String repo,
    List<int> bytes,
  ) async {
    final b64 = base64Encode(bytes);
    final blob = await _withRetry(patient: true, () async {
      return await _apiJson(
        token: token,
        method: 'POST',
        path: '/repos/$owner/$repo/git/blobs',
        body: <String, dynamic>{
          'content': b64,
          'encoding': 'base64',
        },
      ) as Map<String, dynamic>;
    });
    return blob['sha'].toString();
  }

  /// طبقة الكتابة الموحدة: أي قيمة List<int> تُرفع كـ blob جديد، ExistingBlobRef يُعاد استخدام sha الخاص به،
  /// و null يحذف المسار (sha: null). تعيد المحاولة مرة واحدة تلقائياً عند تعارض رأس الفرع (409/422).
  Future<String> commitChanges({
    required String token,
    required String owner,
    required String repo,
    required String branch,
    required String message,
    required Map<String, Object?> changes,
  }) async {
    if (changes.isEmpty) {
      throw Exception('لا توجد تعديلات لحفظها');
    }

    // نرفع الـ blobs الجديدة مرة واحدة قبل محاولات تحديث الفرع
    final resolvedEntries = <Map<String, dynamic>>[];
    final entriesList = changes.entries.toList();
    for (final entry in entriesList) {
      final val = entry.value;
      if (val == null) {
        resolvedEntries.add(<String, dynamic>{
          'path': entry.key,
          'mode': '100644',
          'type': 'blob',
          'sha': null,
        });
      } else if (val is ExistingBlobRef) {
        resolvedEntries.add(<String, dynamic>{
          'path': entry.key,
          'mode': '100644',
          'type': 'blob',
          'sha': val.sha,
        });
      } else if (val is List<int>) {
        final sha = await _createBlob(token, owner, repo, val);
        resolvedEntries.add(<String, dynamic>{
          'path': entry.key,
          'mode': '100644',
          'type': 'blob',
          'sha': sha,
        });
      } else {
        throw ArgumentError('نوع تعديل غير مدعوم للمسار ${entry.key}');
      }
    }

    final encodedBranch = _encodeBranch(branch);
    for (var conflictTry = 0; conflictTry < 2; conflictTry++) {
      final refData = await _withRetry(patient: true, () async {
        return await _apiJson(
          token: token,
          method: 'GET',
          path: '/repos/$owner/$repo/git/ref/heads/$encodedBranch',
        ) as Map<String, dynamic>;
      });
      final headSha = (refData['object'] as Map<String, dynamic>)['sha'].toString();

      final commitData = await _withRetry(patient: true, () async {
        return await _apiJson(
          token: token,
          method: 'GET',
          path: '/repos/$owner/$repo/git/commits/$headSha',
        ) as Map<String, dynamic>;
      });
      final baseTreeSha = (commitData['tree'] as Map<String, dynamic>)['sha'].toString();

      final treeData = await _withRetry(patient: true, () async {
        return await _apiJson(
          token: token,
          method: 'POST',
          path: '/repos/$owner/$repo/git/trees',
          body: <String, dynamic>{
            'base_tree': baseTreeSha,
            'tree': resolvedEntries,
          },
        ) as Map<String, dynamic>;
      });
      final newTreeSha = treeData['sha'].toString();

      final newCommit = await _withRetry(patient: true, () async {
        return await _apiJson(
          token: token,
          method: 'POST',
          path: '/repos/$owner/$repo/git/commits',
          body: <String, dynamic>{
            'message': message,
            'tree': newTreeSha,
            'parents': <String>[headSha],
          },
        ) as Map<String, dynamic>;
      });
      final newCommitSha = newCommit['sha'].toString();

      try {
        await _withRetry(patient: true, () async {
          await _apiJson(
            token: token,
            method: 'PATCH',
            path: '/repos/$owner/$repo/git/refs/heads/$encodedBranch',
            body: <String, dynamic>{
              'sha': newCommitSha,
              'force': false,
            },
          );
        });
        return newCommitSha;
      } on GithubApiException catch (e) {
        if ((e.statusCode == 409 || e.statusCode == 422) && conflictTry == 0) {
          continue;
        }
        rethrow;
      }
    }
    throw const GithubApiException(409, 'حدث تعارض في تحديث المشروع، أعد المحاولة');
  }

  bool _isWorkflowPath(String path) {
    final low = path.toLowerCase();
    return low.startsWith('.github/workflows/') &&
        (low.endsWith('.yml') || low.endsWith('.yaml'));
  }

  /// رفع ZIP في commit واحد: يدعم إنشاء مشروع جديد (من الشاشة الرئيسية) أو الرفع فوق مشروع موجود (من شاشة المشروع).
  Future<UploadResult> uploadZip({
    required String token,
    required String zipPath,
    GithubRepo? targetExistingRepo,
    String? newProjectName,
    bool isPrivate = true,
    required void Function(double progress, String label) onProgress,
    bool Function()? shouldCancel,
  }) async {
    onProgress(0.05, 'جارٍ فك ضغط ملف ZIP محلياً...');
    final extracted = await NativeBridge.extractZip(zipPath);

    try {
      if (extracted.files.isEmpty) {
        throw Exception(extracted.skippedLarge.isNotEmpty
            ? 'جميع الملفات داخل الأرشيف تتجاوز الحد الأقصى (100 ميجابايت)'
            : 'ملف ZIP لا يحتوي على أي ملفات صالحة للرفع');
      }

      final hasUploadedWorkflow =
          extracted.files.any((f) => _isWorkflowPath(f.path));

      late GithubRepo targetRepo;
      final isNew = targetExistingRepo == null;
      if (isNew) {
        onProgress(0.10, 'جارٍ إنشاء المشروع على GitHub...');
        targetRepo = await createProjectRepo(
          token,
          projectName: newProjectName!.trim(),
          isPrivate: isPrivate,
        );
      } else {
        targetRepo = targetExistingRepo;
      }

      final owner = targetRepo.owner;
      final repo = targetRepo.name;
      final branch =
          targetRepo.defaultBranch.isEmpty ? 'main' : targetRepo.defaultBranch;
      final encodedBranch = _encodeBranch(branch);

      onProgress(0.14, 'جارٍ قراءة الفرع الافتراضي ($branch)...');
      Map<String, dynamic>? refData;
      for (var attempt = 0; attempt < (isNew ? 6 : 1); attempt++) {
        try {
          refData = await _withRetry(patient: true, () async {
            return await _apiJson(
              token: token,
              method: 'GET',
              path: '/repos/$owner/$repo/git/ref/heads/$encodedBranch',
            ) as Map<String, dynamic>;
          });
          break;
        } on GithubApiException catch (e) {
          if (isNew &&
              (e.statusCode == 404 || e.statusCode == 409) &&
              attempt < 5) {
            await Future<void>.delayed(const Duration(milliseconds: 1500));
            continue;
          }
          rethrow;
        }
      }
      final headCommitSha =
          (refData!['object'] as Map<String, dynamic>)['sha'].toString();

      final commitData = await _withRetry(patient: true, () async {
        return await _apiJson(
          token: token,
          method: 'GET',
          path: '/repos/$owner/$repo/git/commits/$headCommitSha',
        ) as Map<String, dynamic>;
      });
      final baseTreeSha =
          (commitData['tree'] as Map<String, dynamic>)['sha'].toString();

      // رفع كل ملف كـ blob بتوازي محدود (4) مع retry تلقائي
      final total = extracted.files.length;
      final treeItems = List<Map<String, dynamic>?>.filled(total, null);
      var nextIndex = 0;
      var completed = 0;
      Object? firstError;
      StackTrace? firstStack;

      Future<void> worker() async {
        while (true) {
          if (firstError != null) return;
          if (shouldCancel?.call() == true) {
            firstError ??= const UploadCancelledException();
            firstStack ??= StackTrace.current;
            return;
          }
          final idx = nextIndex++;
          if (idx >= total) return;
          final file = extracted.files[idx];
          try {
            final bytes = await File(file.absPath).readAsBytes();
            final blobSha = await _createBlob(token, owner, repo, bytes);
            treeItems[idx] = <String, dynamic>{
              'path': file.path,
              'mode': '100644',
              'type': 'blob',
              'sha': blobSha,
            };
            completed++;
            final p = 0.16 + 0.70 * (completed / total);
            onProgress(p, 'جارٍ رفع الملفات ($completed / $total)...');
          } catch (e, st) {
            firstError ??= e;
            firstStack ??= st;
            return;
          }
        }
      }

      final workerCount = total < _blobConcurrency ? total : _blobConcurrency;
      await Future.wait(
        List<Future<void>>.generate(workerCount, (_) => worker()),
      );
      if (firstError != null) {
        Error.throwWithStackTrace(firstError!, firstStack!);
      }

      if (shouldCancel?.call() == true) throw const UploadCancelledException();
      onProgress(0.90, 'جارٍ إنشاء شجرة الملفات...');
      final treeData = await _withRetry(patient: true, () async {
        return await _apiJson(
          token: token,
          method: 'POST',
          path: '/repos/$owner/$repo/git/trees',
          body: <String, dynamic>{
            'base_tree': baseTreeSha,
            'tree': treeItems.whereType<Map<String, dynamic>>().toList(),
          },
        ) as Map<String, dynamic>;
      });
      final newTreeSha = treeData['sha'].toString();

      onProgress(0.95, 'جارٍ حفظ التعديلات...');
      final newCommit = await _withRetry(patient: true, () async {
        return await _apiJson(
          token: token,
          method: 'POST',
          path: '/repos/$owner/$repo/git/commits',
          body: <String, dynamic>{
            'message': 'bynBuild: رفع ملفات السورس',
            'tree': newTreeSha,
            'parents': <String>[headCommitSha],
          },
        ) as Map<String, dynamic>;
      });
      final newCommitSha = newCommit['sha'].toString();

      onProgress(0.98, 'جارٍ تحديث الفرع ($branch)...');
      await _withRetry(patient: true, () async {
        await _apiJson(
          token: token,
          method: 'PATCH',
          path: '/repos/$owner/$repo/git/refs/heads/$encodedBranch',
          body: <String, dynamic>{
            'sha': newCommitSha,
            'force': false,
          },
        );
      });

      onProgress(1.0, 'تم الرفع بنجاح');
      return UploadResult(
        repo: targetRepo,
        commitSha: newCommitSha,
        uploadedCount: total,
        skippedLarge: extracted.skippedLarge,
        hasUploadedWorkflow: hasUploadedWorkflow,
      );
    } finally {
      if (extracted.outDir.isNotEmpty) {
        try {
          final dir = Directory(extracted.outDir);
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        } catch (_) {}
      }
    }
  }

  // ── تصفح الشجرة والمحرر ──
  Future<RepoTreeResult> getRepoTree(
    String token,
    String owner,
    String repo,
    String branch,
  ) async {
    final encodedBranch = _encodeBranch(branch);
    final data = await _apiJson(
      token: token,
      method: 'GET',
      path: '/repos/$owner/$repo/git/trees/$encodedBranch?recursive=1',
    ) as Map<String, dynamic>;
    final rawTree = (data['tree'] as List<dynamic>?) ?? const <dynamic>[];
    final entries = <RepoTreeEntry>[];
    for (final item in rawTree) {
      if (item is Map<String, dynamic>) {
        final type = item['type']?.toString() ?? '';
        if (type != 'blob' && type != 'tree') continue;
        entries.add(RepoTreeEntry(
          path: item['path']?.toString() ?? '',
          type: type,
          sha: item['sha']?.toString() ?? '',
          size: (item['size'] as num?)?.toInt() ?? 0,
        ));
      }
    }
    return RepoTreeResult(
      entries: entries,
      truncated: data['truncated'] == true,
      sha: data['sha']?.toString() ?? '',
    );
  }

  Future<List<int>> getBlobBytes(
    String token,
    String owner,
    String repo,
    String sha,
  ) async {
    final data = await _apiJson(
      token: token,
      method: 'GET',
      path: '/repos/$owner/$repo/git/blobs/$sha',
    ) as Map<String, dynamic>;
    final content = (data['content']?.toString() ?? '').replaceAll('\n', '').replaceAll('\r', '');
    return base64Decode(content);
  }

  // ── GitHub Actions والبناء ──
  Future<List<WorkflowInfo>> listWorkflows(
    String token,
    String owner,
    String repo,
  ) async {
    final data = await _apiJson(
      token: token,
      method: 'GET',
      path: '/repos/$owner/$repo/actions/workflows',
    ) as Map<String, dynamic>;
    final list = (data['workflows'] as List<dynamic>?) ?? const <dynamic>[];
    final out = <WorkflowInfo>[];
    for (final item in list) {
      if (item is Map<String, dynamic>) {
        out.add(WorkflowInfo(
          id: (item['id'] as num).toInt(),
          name: item['name']?.toString() ?? '',
          path: item['path']?.toString() ?? '',
          state: item['state']?.toString() ?? '',
        ));
      }
    }
    return out;
  }

  WorkflowRunInfo _parseRun(Map<String, dynamic> m) {
    final createdStr = m['created_at']?.toString();
    return WorkflowRunInfo(
      id: (m['id'] as num).toInt(),
      status: m['status']?.toString() ?? '',
      conclusion: m['conclusion']?.toString(),
      htmlUrl: m['html_url']?.toString() ?? '',
      name: m['name']?.toString() ?? '',
      headSha: m['head_sha']?.toString() ?? '',
      event: m['event']?.toString() ?? '',
      createdAt: createdStr != null ? DateTime.tryParse(createdStr) : null,
    );
  }

  Future<List<WorkflowRunInfo>> listWorkflowRuns(
    String token,
    String owner,
    String repo, {
    String? branch,
    String? headSha,
    int perPage = 10,
  }) async {
    final params = <String>['per_page=$perPage'];
    if (branch != null && branch.isNotEmpty) {
      params.add('branch=${Uri.encodeQueryComponent(branch)}');
    }
    if (headSha != null && headSha.isNotEmpty) {
      params.add('head_sha=${Uri.encodeQueryComponent(headSha)}');
    }
    final data = await _apiJson(
      token: token,
      method: 'GET',
      path: '/repos/$owner/$repo/actions/runs?${params.join('&')}',
      etag: true,
    ) as Map<String, dynamic>;
    final runs = (data['workflow_runs'] as List<dynamic>?) ?? const <dynamic>[];
    return runs
        .whereType<Map<String, dynamic>>()
        .map(_parseRun)
        .toList();
  }

  Future<WorkflowRunInfo?> findRunForCommit(
    String token,
    String owner,
    String repo,
    String commitSha,
  ) async {
    final runs = await listWorkflowRuns(
      token,
      owner,
      repo,
      headSha: commitSha,
      perPage: 5,
    );
    return runs.isEmpty ? null : runs.first;
  }

  Future<WorkflowRunInfo> getRun(
    String token,
    String owner,
    String repo,
    int runId,
  ) async {
    final data = await _apiJson(
      token: token,
      method: 'GET',
      path: '/repos/$owner/$repo/actions/runs/$runId',
      etag: true,
    ) as Map<String, dynamic>;
    return _parseRun(data);
  }

  Future<List<WorkflowJobInfo>> getRunJobs(
    String token,
    String owner,
    String repo,
    int runId,
  ) async {
    final data = await _apiJson(
      token: token,
      method: 'GET',
      path: '/repos/$owner/$repo/actions/runs/$runId/jobs',
      etag: true,
    ) as Map<String, dynamic>;
    final rawJobs = (data['jobs'] as List<dynamic>?) ?? const <dynamic>[];
    final out = <WorkflowJobInfo>[];
    for (final item in rawJobs) {
      if (item is Map<String, dynamic>) {
        final rawSteps = (item['steps'] as List<dynamic>?) ?? const <dynamic>[];
        final steps = <JobStepInfo>[];
        for (final s in rawSteps) {
          if (s is Map<String, dynamic>) {
            steps.add(JobStepInfo(
              name: s['name']?.toString() ?? '',
              status: s['status']?.toString() ?? '',
              conclusion: s['conclusion']?.toString(),
              number: (s['number'] as num?)?.toInt() ?? 0,
            ));
          }
        }
        out.add(WorkflowJobInfo(
          id: (item['id'] as num).toInt(),
          name: item['name']?.toString() ?? '',
          status: item['status']?.toString() ?? '',
          conclusion: item['conclusion']?.toString(),
          steps: steps,
        ));
      }
    }
    return out;
  }

  static final RegExp _errorSignalRe = RegExp(
    r'(error:|error\b|failed|failure|exception|fatal:|exit code [1-9]|cannot find|undefined|unresolved|missing|syntaxerror|compilation failed|build failed|##\[error\])',
    caseSensitive: false,
  );

  String _filterErrorLines(String fullLog) {
    final rawLines = const LineSplitter().convert(fullLog);
    // إزالة الطابع الزمني في بداية كل سطر لتسهيل القراءة
    final lines = rawLines
        .map((l) => l.replaceFirst(RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+Z\s?'), ''))
        .toList();
    while (lines.isNotEmpty && lines.last.trim().isEmpty) {
      lines.removeLast();
    }
    if (lines.isEmpty) return 'لا يوجد نص في سجل البناء.';

    final keep = <int>{};
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (_errorSignalRe.hasMatch(line)) {
        for (var j = i - 2; j <= i + 2; j++) {
          if (j >= 0 && j < lines.length) keep.add(j);
        }
      }
    }

    if (keep.isEmpty) {
      final tail = lines.length > 50 ? lines.sublist(lines.length - 50) : lines;
      return tail.join('\n');
    }

    final sorted = keep.toList()..sort();
    // نكتفي بآخر 80 سطراً مهماً حتى لا يتضخم المربع
    final trimmedIdx =
        sorted.length > 80 ? sorted.sublist(sorted.length - 80) : sorted;
    final buf = StringBuffer();
    int? prev;
    for (final idx in trimmedIdx) {
      if (prev != null && idx > prev + 1) {
        buf.writeln('...');
      }
      buf.writeln(lines[idx]);
      prev = idx;
    }
    return buf.toString().trimRight();
  }

  Future<FailedLogSummary> getFailedLogSummary(
    String token,
    String owner,
    String repo,
    int runId,
  ) async {
    final jobs = await getRunJobs(token, owner, repo, runId);
    if (jobs.isEmpty) {
      return const FailedLogSummary(
        stepName: 'غير معروف',
        filteredError: 'لم يتم العثور على تفاصيل الخطأ.',
        fullLog: 'لم يتم العثور على تفاصيل الخطأ.',
      );
    }

    var targetJob = jobs.first;
    for (final j in jobs) {
      if (j.conclusion == 'failure') {
        targetJob = j;
        break;
      }
    }

    var stepName = targetJob.name;
    for (final s in targetJob.steps) {
      if (s.conclusion == 'failure') {
        stepName = s.name;
        break;
      }
    }

    final fullLog = await _downloadJobLogs(token, owner, repo, targetJob.id);
    final filtered = _filterErrorLines(fullLog);
    return FailedLogSummary(
      stepName: stepName,
      filteredError: filtered,
      fullLog: fullLog.trim().isEmpty ? 'لا يوجد نص في سجل البناء.' : fullLog,
    );
  }

  Future<String> _downloadJobLogs(
    String token,
    String owner,
    String repo,
    int jobId,
  ) async {
    final res = await _send(
      method: 'GET',
      uri: Uri.parse('$_apiBase/repos/$owner/$repo/actions/jobs/$jobId/logs'),
      headers: <String, String>{
        'Accept': 'application/vnd.github+json',
        'Authorization': 'Bearer $token',
        'X-GitHub-Api-Version': '2022-11-28',
      },
      followRedirects: false,
    );
    if (res.status == 401) {
      throw const UnauthorizedException();
    }
    if (res.status == 302 ||
        res.status == 301 ||
        res.status == 307 ||
        res.status == 308) {
      final loc = res.headers.value(HttpHeaders.locationHeader);
      if (loc != null && loc.isNotEmpty) {
        final logRes = await _send(
          method: 'GET',
          uri: Uri.parse(loc),
          followRedirects: true,
        );
        if (logRes.status >= 200 && logRes.status < 300) {
          return logRes.body;
        }
        final raw = _extractRawMessage(logRes.body, logRes.status);
        throw GithubApiException(
          logRes.status,
          _friendlyError(logRes.status, raw),
          rawMessage: raw,
        );
      }
    }
    if (res.status >= 200 && res.status < 300) {
      return res.body;
    }
    final raw = _extractRawMessage(res.body, res.status);
    throw GithubApiException(
      res.status,
      _friendlyError(res.status, raw),
      rawMessage: raw,
    );
  }

  Future<void> rerunWorkflow(
    String token,
    String owner,
    String repo,
    int runId,
  ) async {
    await _apiJson(
      token: token,
      method: 'POST',
      path: '/repos/$owner/$repo/actions/runs/$runId/rerun',
    );
  }

  Future<void> cancelWorkflowRun(
    String token,
    String owner,
    String repo,
    int runId,
  ) async {
    await _apiJson(
      token: token,
      method: 'POST',
      path: '/repos/$owner/$repo/actions/runs/$runId/cancel',
    );
  }

  Future<void> forceCancelWorkflowRun(
    String token,
    String owner,
    String repo,
    int runId,
  ) async {
    await _apiJson(
      token: token,
      method: 'POST',
      path: '/repos/$owner/$repo/actions/runs/$runId/force-cancel',
    );
  }

  Future<void> deleteWorkflowRun(
    String token,
    String owner,
    String repo,
    int runId,
  ) async {
    await _apiJson(
      token: token,
      method: 'DELETE',
      path: '/repos/$owner/$repo/actions/runs/$runId',
    );
  }

  Future<void> dispatchWorkflow(
    String token,
    String owner,
    String repo,
    int workflowId,
    String ref,
  ) async {
    await _apiJson(
      token: token,
      method: 'POST',
      path: '/repos/$owner/$repo/actions/workflows/$workflowId/dispatches',
      body: <String, dynamic>{'ref': ref},
    );
  }

  Future<List<ArtifactInfo>> listRunArtifacts(
    String token,
    String owner,
    String repo,
    int runId,
  ) async {
    final data = await _apiJson(
      token: token,
      method: 'GET',
      path: '/repos/$owner/$repo/actions/runs/$runId/artifacts',
    ) as Map<String, dynamic>;
    final list = (data['artifacts'] as List<dynamic>?) ?? const <dynamic>[];
    final out = <ArtifactInfo>[];
    for (final item in list) {
      if (item is Map<String, dynamic>) {
        final createdStr = item['created_at']?.toString();
        out.add(ArtifactInfo(
          id: (item['id'] as num).toInt(),
          name: item['name']?.toString() ?? '',
          sizeInBytes: (item['size_in_bytes'] as num?)?.toInt() ?? 0,
          expired: item['expired'] == true,
          createdAt: createdStr != null ? DateTime.tryParse(createdStr) : null,
        ));
      }
    }
    return out;
  }

  /// تنزيل حزمة artifact كملف zip مؤقت (يتبع 302 بدون تمرير Authorization للمضيف المحوّل إليه).
  Future<String> downloadArtifactZip(
    String token,
    String owner,
    String repo,
    int artifactId, {
    void Function(double progress)? onProgress,
  }) async {
    final initialReq = await _http
        .openUrl(
          'GET',
          Uri.parse(
              '$_apiBase/repos/$owner/$repo/actions/artifacts/$artifactId/zip'),
        )
        .timeout(const Duration(seconds: 25));
    initialReq.followRedirects = false;
    initialReq.headers.set(HttpHeaders.userAgentHeader, _userAgent);
    initialReq.headers.set('Accept', 'application/vnd.github+json');
    initialReq.headers.set('Authorization', 'Bearer $token');
    initialReq.headers.set('X-GitHub-Api-Version', '2022-11-28');
    final initialRes =
        await initialReq.close().timeout(const Duration(seconds: 45));

    if (initialRes.statusCode == 401) {
      await initialRes.drain<void>();
      throw const UnauthorizedException();
    }

    HttpClientResponse streamRes = initialRes;
    if (initialRes.statusCode == 302 ||
        initialRes.statusCode == 301 ||
        initialRes.statusCode == 307 ||
        initialRes.statusCode == 308) {
      final loc = initialRes.headers.value(HttpHeaders.locationHeader);
      await initialRes.drain<void>();
      if (loc == null || loc.isEmpty) {
        throw const GithubApiException(502, 'تعذر الحصول على رابط تنزيل الحزمة');
      }
      final dlReq = await _http
          .openUrl('GET', Uri.parse(loc))
          .timeout(const Duration(seconds: 25));
      dlReq.followRedirects = true;
      dlReq.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      streamRes = await dlReq.close().timeout(const Duration(seconds: 45));
    }

    if (streamRes.statusCode < 200 || streamRes.statusCode >= 300) {
      final bytes = await streamRes.fold<List<int>>(
        <int>[],
        (acc, c) => acc..addAll(c),
      );
      final raw = _extractRawMessage(
        utf8.decode(bytes, allowMalformed: true),
        streamRes.statusCode,
      );
      throw GithubApiException(
        streamRes.statusCode,
        _friendlyError(streamRes.statusCode, raw),
        rawMessage: raw,
      );
    }

    final tmpFile = File(
      '${Directory.systemTemp.path}/bynbuild_artifact_${artifactId}_${DateTime.now().millisecondsSinceEpoch}.zip',
    );
    final sink = tmpFile.openWrite();
    final total = streamRes.contentLength;
    var received = 0;
    try {
      await for (final chunk
          in streamRes.timeout(const Duration(seconds: 40))) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0 && onProgress != null) {
          onProgress((received / total).clamp(0.0, 1.0));
        }
      }
      await sink.flush();
    } catch (e) {
      await sink.close();
      if (await tmpFile.exists()) await tmpFile.delete();
      rethrow;
    }
    await sink.close();
    return tmpFile.path;
  }
}
