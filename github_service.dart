import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'config.dart';

// ───────── استثناءات GitHub ─────────
class UnauthorizedException implements Exception {
  const UnauthorizedException();
  @override
  String toString() => 'انتهت صلاحية الجلسة (401)';
}

class GithubApiException implements Exception {
  const GithubApiException(this.statusCode, this.message);
  final int statusCode;
  final String message;

  @override
  String toString() => 'خطأ GitHub ($statusCode): $message';
}

// ───────── النماذج ─────────
class DeviceCodeInfo {
  const DeviceCodeInfo({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.expiresIn,
    required this.interval,
  });

  final String deviceCode;
  final String userCode;
  final String verificationUri;
  final int expiresIn;
  final int interval;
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
}

class GithubRepo {
  const GithubRepo({
    required this.owner,
    required this.name,
    required this.fullName,
    required this.isPrivate,
    required this.defaultBranch,
  });

  final String owner;
  final String name;
  final String fullName;
  final bool isPrivate;
  final String defaultBranch;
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
    required this.owner,
    required this.repo,
    required this.branch,
    required this.commitSha,
    required this.uploadedCount,
    required this.skippedLarge,
    required this.hasUploadedWorkflow,
  });

  final String owner;
  final String repo;
  final String branch;
  final String commitSha;
  final int uploadedCount;
  final List<String> skippedLarge;
  final bool hasUploadedWorkflow;
}

class WorkflowRunInfo {
  const WorkflowRunInfo({
    required this.id,
    required this.status,
    required this.conclusion,
    required this.htmlUrl,
    required this.name,
  });

  final int id;
  final String status;
  final String? conclusion;
  final String htmlUrl;
  final String name;

  bool get isCompleted => status == 'completed';
  bool get isSuccess => isCompleted && conclusion == 'success';
  bool get isFailed => isCompleted && conclusion != 'success';
}

class FailedJobInfo {
  const FailedJobInfo({
    required this.stepName,
    required this.last40Lines,
  });

  final String stepName;
  final String last40Lines;
}

// ───────── الجسر الأصلي مع أندرويد (Keystore + اللغة + فك ZIP) ─────────
class NativeBridge {
  static const MethodChannel _ch = MethodChannel('github_uploader/native');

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
}

// ───────── خدمة GitHub API ─────────
class GithubService {
  GithubService._();
  static final GithubService instance = GithubService._();

  static const String _apiBase = 'https://api.github.com';
  static const String _userAgent = 'GitHub-Source-Uploader';
  static const int _blobConcurrency = 4;

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 30);

  Future<({int status, String body, HttpHeaders headers})> _send({
    required String method,
    required Uri uri,
    Map<String, String>? headers,
    Object? jsonBody,
    bool followRedirects = true,
  }) async {
    final req = await _http.openUrl(method, uri);
    req.followRedirects = followRedirects;
    req.headers.set(HttpHeaders.userAgentHeader, _userAgent);
    if (headers != null) {
      headers.forEach((k, v) => req.headers.set(k, v));
    }
    if (jsonBody != null) {
      final bytes = utf8.encode(jsonEncode(jsonBody));
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
      req.contentLength = bytes.length;
      req.add(bytes);
    }
    final res = await req.close();
    final rawBytes = await res.fold<List<int>>(
      <int>[],
      (acc, chunk) => acc..addAll(chunk),
    );
    final text = utf8.decode(rawBytes, allowMalformed: true);
    return (status: res.statusCode, body: text, headers: res.headers);
  }

  String _extractGithubError(String body, int status) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final msg = decoded['message']?.toString() ?? '';
        final errors = decoded['errors'];
        if (errors is List && errors.isNotEmpty) {
          final extra = errors
              .map((e) => e is Map
                  ? (e['message']?.toString() ?? e['code']?.toString() ?? e.toString())
                  : e.toString())
              .where((s) => s.isNotEmpty)
              .join(' | ');
          if (extra.isNotEmpty) {
            return msg.isEmpty ? extra : '$msg ($extra)';
          }
        }
        if (msg.isNotEmpty) return msg;
      }
    } catch (_) {}
    final trimmed = body.trim();
    return trimmed.isEmpty ? 'HTTP $status' : trimmed;
  }

  Future<dynamic> _apiJson({
    required String token,
    required String method,
    required String path,
    Object? body,
  }) async {
    final res = await _send(
      method: method,
      uri: Uri.parse('$_apiBase$path'),
      headers: <String, String>{
        'Accept': 'application/vnd.github+json',
        'Authorization': 'Bearer $token',
        'X-GitHub-Api-Version': '2022-11-28',
      },
      jsonBody: body,
    );
    if (res.status == 401) {
      throw const UnauthorizedException();
    }
    if (res.status < 200 || res.status >= 300) {
      throw GithubApiException(res.status, _extractGithubError(res.body, res.status));
    }
    if (res.body.trim().isEmpty) return null;
    return jsonDecode(res.body);
  }

  // ── Device Flow ──
  Future<DeviceCodeInfo> requestDeviceCode() async {
    final clientId = kGithubClientId.trim();
    if (clientId.isEmpty || clientId == 'PUT_YOUR_GITHUB_CLIENT_ID_HERE') {
      throw Exception('يرجى وضع قيمة CLIENT_ID في ملف config.dart أولاً');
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
      throw GithubApiException(res.status, _extractGithubError(res.body, res.status));
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    if (data['error'] != null) {
      final desc = data['error_description']?.toString() ?? data['error'].toString();
      throw GithubApiException(res.status, desc);
    }
    return DeviceCodeInfo(
      deviceCode: data['device_code']?.toString() ?? '',
      userCode: data['user_code']?.toString() ?? '',
      verificationUri: data['verification_uri']?.toString() ?? 'https://github.com/login/device',
      expiresIn: (data['expires_in'] as num?)?.toInt() ?? 900,
      interval: (data['interval'] as num?)?.toInt() ?? 5,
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
      return DevicePollResult(
        status: DevicePollStatus.error,
        errorMessage: _extractGithubError(res.body, res.status),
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
          errorMessage: 'انتهت صلاحية رمز التحقق، أعد المحاولة',
        );
      case 'access_denied':
        return const DevicePollResult(
          status: DevicePollStatus.denied,
          errorMessage: 'تم رفض صلاحية الدخول من GitHub',
        );
      default:
        final desc = data['error_description']?.toString() ?? err;
        return DevicePollResult(
          status: DevicePollStatus.error,
          errorMessage: desc.isEmpty ? 'خطأ غير معروف أثناء تسجيل الدخول' : desc,
        );
    }
  }

  // ── المستخدم والمستودعات ──
  Future<GithubUser> getCurrentUser(String token) async {
    final data = await _apiJson(token: token, method: 'GET', path: '/user') as Map<String, dynamic>;
    return GithubUser(
      login: data['login']?.toString() ?? '',
      name: data['name']?.toString() ?? '',
      avatarUrl: data['avatar_url']?.toString() ?? '',
    );
  }

  Future<List<GithubRepo>> listUserRepos(String token) async {
    final data = await _apiJson(
      token: token,
      method: 'GET',
      path: '/user/repos?per_page=100&sort=updated',
    ) as List<dynamic>;
    final out = <GithubRepo>[];
    for (final item in data) {
      if (item is Map<String, dynamic>) {
        final ownerMap = item['owner'] as Map<String, dynamic>?;
        out.add(GithubRepo(
          owner: ownerMap?['login']?.toString() ?? '',
          name: item['name']?.toString() ?? '',
          fullName: item['full_name']?.toString() ?? '',
          isPrivate: item['private'] == true,
          defaultBranch: item['default_branch']?.toString() ?? 'main',
        ));
      }
    }
    return out;
  }

  Future<GithubRepo> createRepo(
    String token, {
    required String name,
    required bool isPrivate,
  }) async {
    final data = await _apiJson(
      token: token,
      method: 'POST',
      path: '/user/repos',
      body: <String, dynamic>{
        'name': name,
        'private': isPrivate,
        'auto_init': true,
      },
    ) as Map<String, dynamic>;
    final ownerMap = data['owner'] as Map<String, dynamic>?;
    return GithubRepo(
      owner: ownerMap?['login']?.toString() ?? '',
      name: data['name']?.toString() ?? name,
      fullName: data['full_name']?.toString() ?? name,
      isPrivate: data['private'] == true,
      defaultBranch: data['default_branch']?.toString() ?? 'main',
    );
  }

  bool _isWorkflowPath(String path) {
    final low = path.toLowerCase();
    return low.startsWith('.github/workflows/') &&
        (low.endsWith('.yml') || low.endsWith('.yaml'));
  }

  // ── رفع ZIP في commit واحد عبر Git Data API ──
  Future<UploadResult> uploadZip({
    required String token,
    required String zipPath,
    GithubRepo? existingRepo,
    String? newRepoName,
    bool isPrivate = true,
    required void Function(double progress, String label) onProgress,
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
      final isNew = existingRepo == null;
      if (isNew) {
        onProgress(0.10, 'جارٍ إنشاء الريبو على GitHub...');
        targetRepo = await createRepo(
          token,
          name: newRepoName!.trim(),
          isPrivate: isPrivate,
        );
      } else {
        targetRepo = existingRepo;
      }

      final owner = targetRepo.owner;
      final repo = targetRepo.name;
      final branch = targetRepo.defaultBranch.isEmpty ? 'main' : targetRepo.defaultBranch;

      onProgress(0.14, 'جارٍ قراءة الفرع الافتراضي ($branch)...');
      Map<String, dynamic>? refData;
      for (var attempt = 0; attempt < (isNew ? 6 : 1); attempt++) {
        try {
          refData = await _apiJson(
            token: token,
            method: 'GET',
            path: '/repos/$owner/$repo/git/ref/heads/${Uri.encodeComponent(branch)}',
          ) as Map<String, dynamic>;
          break;
        } on GithubApiException catch (e) {
          if (isNew && (e.statusCode == 404 || e.statusCode == 409) && attempt < 5) {
            await Future<void>.delayed(const Duration(milliseconds: 1500));
            continue;
          }
          rethrow;
        }
      }
      final headCommitSha = (refData!['object'] as Map<String, dynamic>)['sha'].toString();

      final commitData = await _apiJson(
        token: token,
        method: 'GET',
        path: '/repos/$owner/$repo/git/commits/$headCommitSha',
      ) as Map<String, dynamic>;
      final baseTreeSha = (commitData['tree'] as Map<String, dynamic>)['sha'].toString();

      // رفع كل ملف كـ blob بتوازي محدود (4)
      final total = extracted.files.length;
      final treeItems = List<Map<String, dynamic>?>.filled(total, null);
      var nextIndex = 0;
      var completed = 0;
      Object? firstError;
      StackTrace? firstStack;

      Future<void> worker() async {
        while (true) {
          if (firstError != null) return;
          final idx = nextIndex++;
          if (idx >= total) return;
          final file = extracted.files[idx];
          try {
            final bytes = await File(file.absPath).readAsBytes();
            final b64 = base64Encode(bytes);
            final blob = await _apiJson(
              token: token,
              method: 'POST',
              path: '/repos/$owner/$repo/git/blobs',
              body: <String, dynamic>{
                'content': b64,
                'encoding': 'base64',
              },
            ) as Map<String, dynamic>;
            treeItems[idx] = <String, dynamic>{
              'path': file.path,
              'mode': '100644',
              'type': 'blob',
              'sha': blob['sha'].toString(),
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
      await Future.wait(List<Future<void>>.generate(workerCount, (_) => worker()));
      if (firstError != null) {
        Error.throwWithStackTrace(firstError!, firstStack!);
      }

      onProgress(0.90, 'جارٍ إنشاء شجرة الملفات...');
      final treeData = await _apiJson(
        token: token,
        method: 'POST',
        path: '/repos/$owner/$repo/git/trees',
        body: <String, dynamic>{
          'base_tree': baseTreeSha,
          'tree': treeItems.whereType<Map<String, dynamic>>().toList(),
        },
      ) as Map<String, dynamic>;
      final newTreeSha = treeData['sha'].toString();

      onProgress(0.95, 'جارٍ حفظ التعديلات...');
      final newCommit = await _apiJson(
        token: token,
        method: 'POST',
        path: '/repos/$owner/$repo/git/commits',
        body: <String, dynamic>{
          'message': 'رفع السورس عبر التطبيق',
          'tree': newTreeSha,
          'parents': <String>[headCommitSha],
        },
      ) as Map<String, dynamic>;
      final newCommitSha = newCommit['sha'].toString();

      onProgress(0.98, 'جارٍ تحديث الفرع ($branch)...');
      await _apiJson(
        token: token,
        method: 'PATCH',
        path: '/repos/$owner/$repo/git/refs/heads/${Uri.encodeComponent(branch)}',
        body: <String, dynamic>{
          'sha': newCommitSha,
          'force': false,
        },
      );

      onProgress(1.0, 'تم الرفع بنجاح');
      return UploadResult(
        owner: owner,
        repo: repo,
        branch: branch,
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

  // ── GitHub Actions ──
  Future<bool> hasWorkflows(String token, String owner, String repo) async {
    final data = await _apiJson(
      token: token,
      method: 'GET',
      path: '/repos/$owner/$repo/actions/workflows',
    ) as Map<String, dynamic>;
    return ((data['total_count'] as num?)?.toInt() ?? 0) > 0;
  }

  WorkflowRunInfo _parseRun(Map<String, dynamic> m) => WorkflowRunInfo(
        id: (m['id'] as num).toInt(),
        status: m['status']?.toString() ?? '',
        conclusion: m['conclusion']?.toString(),
        htmlUrl: m['html_url']?.toString() ?? '',
        name: m['name']?.toString() ?? '',
      );

  Future<WorkflowRunInfo?> findRunForCommit(
    String token,
    String owner,
    String repo,
    String commitSha,
  ) async {
    final data = await _apiJson(
      token: token,
      method: 'GET',
      path: '/repos/$owner/$repo/actions/runs?head_sha=${Uri.encodeQueryComponent(commitSha)}',
    ) as Map<String, dynamic>;
    final runs = (data['workflow_runs'] as List<dynamic>?) ?? const <dynamic>[];
    if (runs.isEmpty) return null;
    return _parseRun(runs.first as Map<String, dynamic>);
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
    ) as Map<String, dynamic>;
    return _parseRun(data);
  }

  Future<FailedJobInfo> getFailedJobDetails(
    String token,
    String owner,
    String repo,
    int runId,
  ) async {
    final data = await _apiJson(
      token: token,
      method: 'GET',
      path: '/repos/$owner/$repo/actions/runs/$runId/jobs',
    ) as Map<String, dynamic>;
    final jobs = ((data['jobs'] as List<dynamic>?) ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList();
    if (jobs.isEmpty) {
      return const FailedJobInfo(
        stepName: 'غير معروف',
        last40Lines: 'لم يتم العثور على تفاصيل الخطأ.',
      );
    }

    Map<String, dynamic> targetJob = jobs.first;
    for (final j in jobs) {
      if (j['conclusion'] == 'failure') {
        targetJob = j;
        break;
      }
    }

    String stepName = targetJob['name']?.toString() ?? 'غير معروف';
    final steps = ((targetJob['steps'] as List<dynamic>?) ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList();
    for (final s in steps) {
      if (s['conclusion'] == 'failure') {
        stepName = s['name']?.toString() ?? stepName;
        break;
      }
    }

    final jobId = (targetJob['id'] as num).toInt();
    final logText = await _downloadJobLogs(token, owner, repo, jobId);
    final lines = const LineSplitter().convert(logText);
    while (lines.isNotEmpty && lines.last.trim().isEmpty) {
      lines.removeLast();
    }
    final tail = lines.length > 40 ? lines.sublist(lines.length - 40) : lines;
    return FailedJobInfo(
      stepName: stepName,
      last40Lines: tail.isEmpty ? 'لا يوجد نص في سجل اللوج.' : tail.join('\n'),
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
    if (res.status == 302 || res.status == 301 || res.status == 307 || res.status == 308) {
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
        throw GithubApiException(logRes.status, _extractGithubError(logRes.body, logRes.status));
      }
    }
    if (res.status >= 200 && res.status < 300) {
      return res.body;
    }
    throw GithubApiException(res.status, _extractGithubError(res.body, res.status));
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
}
