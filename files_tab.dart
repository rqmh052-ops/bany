import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'editor_screen.dart';
import 'github_service.dart';
import 'theme.dart';

// ───────── تبويب الملفات في شاشة المشروع ─────────
class FilesTab extends StatefulWidget {
  const FilesTab({
    super.key,
    required this.token,
    required this.repo,
    required this.onUnauthorized,
    required this.onZipUploaded,
    this.active = true,
  });

  final String token;
  final GithubRepo repo;
  final Future<void> Function() onUnauthorized;
  final void Function(UploadResult result) onZipUploaded;
  final bool active;

  @override
  State<FilesTab> createState() => _FilesTabState();
}

class _FilesTabState extends State<FilesTab> {
  bool _loading = true;
  bool _busy = false;
  bool _truncated = false;
  String? _error;
  List<RepoTreeEntry> _allEntries = const <RepoTreeEntry>[];
  String _currentDir = ''; // '' = الجذر
  _SortMode _sort = _SortMode.name;
  final TextEditingController _searchCtrl = TextEditingController();
  String get _query => _searchCtrl.text.trim().toLowerCase();
  String get _cacheKey => 'tree:${widget.repo.owner}/${widget.repo.name}';

  // شريط تقدم رفع ZIP فوق المشروع
  bool _uploadingZip = false;
  double _zipProgress = 0;
  String _zipProgressLabel = '';

  @override
  void initState() {
    super.initState();
    ConnectionMonitor.instance.restored.addListener(_onRestored);
    unawaited(_init());
  }

  @override
  void dispose() {
    ConnectionMonitor.instance.restored.removeListener(_onRestored);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onRestored() {
    if (mounted && !_busy && !_uploadingZip) unawaited(_loadTree());
  }

  Future<void> _init() async {
    // عرض فوري من التخزين المحلي ثم تحديث هادئ
    final cached = await LocalCache.read(_cacheKey);
    if (cached is Map<String, dynamic> && mounted) {
      final list = ((cached['e'] as List<dynamic>?) ?? const <dynamic>[])
          .whereType<Map<String, dynamic>>()
          .map(RepoTreeEntry.fromJson)
          .toList();
      if (list.isNotEmpty) {
        setState(() {
          _allEntries = list;
          _truncated = cached['t'] == true;
          _loading = false;
        });
      }
    }
    await _loadTree();
  }

  Future<void> _on401() async {
    if (mounted) Navigator.pop(context);
    await widget.onUnauthorized();
  }

  Future<void> _loadTree() async {
    final hadData = _allEntries.isNotEmpty;
    setState(() {
      _loading = !hadData;
      _error = null;
    });
    try {
      final res = await GithubService.instance.getRepoTree(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        widget.repo.defaultBranch,
      );
      if (!mounted) return;
      setState(() {
        _allEntries = res.entries;
        _truncated = res.truncated;
        _loading = false;
        // إذا حُذف المجلد الحالي ولم يعد له وجود نرجع للجذر
        if (_currentDir.isNotEmpty) {
          final prefix = '$_currentDir/';
          final exists =
              res.entries.any((e) => e.path == _currentDir || e.path.startsWith(prefix));
          if (!exists) _currentDir = '';
        }
      });
      unawaited(LocalCache.write(
        _cacheKey,
        <String, dynamic>{
          't': res.truncated,
          'e': res.entries.map((e) => e.toJson()).toList(),
        },
        maxBytes: 500 * 1024,
      ));
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted) return;
      final net = e is GithubApiException && e.isNetwork;
      setState(() {
        _loading = false;
        if (!(hadData && net)) _error = e.toString();
      });
    }
  }

  /// استخراج عناصر المستوى الحالي فقط (مجلدات أولاً ثم ملفات، مرتبة أبجدياً)
  List<RepoTreeEntry> _currentLevelItems() {
    final prefix = _currentDir.isEmpty ? '' : '$_currentDir/';
    final dirs = <String, RepoTreeEntry>{};
    final files = <RepoTreeEntry>[];

    for (final e in _allEntries) {
      if (!e.path.startsWith(prefix)) continue;
      final rest = e.path.substring(prefix.length);
      if (rest.isEmpty) continue;
      final slash = rest.indexOf('/');
      if (slash < 0) {
        if (e.isDir) {
          dirs[e.path] = e;
        } else {
          files.add(e);
        }
      } else {
        final dirName = rest.substring(0, slash);
        final dirPath = '$prefix$dirName';
        dirs.putIfAbsent(
          dirPath,
          () => RepoTreeEntry(path: dirPath, type: 'tree', sha: '', size: 0),
        );
      }
    }

    final dirList = dirs.values.toList()
      ..sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    int byName(RepoTreeEntry a, RepoTreeEntry b) =>
        a.path.toLowerCase().compareTo(b.path.toLowerCase());
    switch (_sort) {
      case _SortMode.name:
        files.sort(byName);
        break;
      case _SortMode.size:
        files.sort((a, b) {
          final c = b.size.compareTo(a.size);
          return c != 0 ? c : byName(a, b);
        });
        break;
      case _SortMode.type:
        files.sort((a, b) {
          final c = _ext(a.path).compareTo(_ext(b.path));
          return c != 0 ? c : byName(a, b);
        });
        break;
    }
    return <RepoTreeEntry>[...dirList, ...files];
  }

  String _ext(String path) {
    final n = path.split('/').last;
    final i = n.lastIndexOf('.');
    return i <= 0 ? '' : n.substring(i + 1).toLowerCase();
  }

  /// نتائج البحث: كل الملفات والمجلدات المطابقة في المشروع كله
  List<RepoTreeEntry> _searchResults() {
    final q = _query;
    final out = _allEntries
        .where((e) => e.path.toLowerCase().contains(q))
        .toList()
      ..sort((a, b) {
        if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
        return a.path.toLowerCase().compareTo(b.path.toLowerCase());
      });
    return out.length > 300 ? out.sublist(0, 300) : out;
  }

  int _childCount(String dirPath) {
    final prefix = '$dirPath/';
    var n = 0;
    for (final e in _allEntries) {
      if (e.isFile && e.path.startsWith(prefix)) n++;
    }
    return n;
  }

  Color _colorFor(RepoTreeEntry e) {
    if (e.isDir) return C.warn;
    switch (_ext(e.path)) {
      case 'dart':
      case 'kt':
      case 'java':
      case 'py':
      case 'js':
      case 'ts':
      case 'cpp':
      case 'c':
      case 'swift':
      case 'go':
      case 'rs':
        return C.accent;
      case 'yml':
      case 'yaml':
      case 'json':
      case 'xml':
      case 'gradle':
      case 'toml':
      case 'properties':
        return C.cyan;
      case 'png':
      case 'jpg':
      case 'jpeg':
      case 'gif':
      case 'webp':
      case 'svg':
        return C.ok;
      case 'md':
      case 'txt':
        return C.muted;
      default:
        return C.dim;
    }
  }

  IconData _iconFor(RepoTreeEntry e) {
    if (e.isDir) return Icons.folder_rounded;
    final low = e.path.toLowerCase();
    if (low.endsWith('.dart') ||
        low.endsWith('.kt') ||
        low.endsWith('.java') ||
        low.endsWith('.py') ||
        low.endsWith('.js') ||
        low.endsWith('.ts') ||
        low.endsWith('.cpp') ||
        low.endsWith('.c')) {
      return Icons.code_rounded;
    }
    if (low.endsWith('.yml') ||
        low.endsWith('.yaml') ||
        low.endsWith('.json') ||
        low.endsWith('.xml') ||
        low.endsWith('.gradle')) {
      return Icons.tune_rounded;
    }
    if (low.endsWith('.png') ||
        low.endsWith('.jpg') ||
        low.endsWith('.jpeg') ||
        low.endsWith('.gif') ||
        low.endsWith('.webp')) {
      return Icons.image_outlined;
    }
    if (low.endsWith('.md') || low.endsWith('.txt')) {
      return Icons.description_outlined;
    }
    return Icons.insert_drive_file_outlined;
  }

  void _snack(String m) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(m)));

  String _baseName(String path) => path.split('/').last;

  String _joinPath(String name) =>
      _currentDir.isEmpty ? name : '$_currentDir/$name';

  Future<void> _openFile(RepoTreeEntry entry, {required bool readOnly}) async {
    final changed = await Navigator.push<bool>(
      context,
      smooth(EditorScreen(
        token: widget.token,
        repo: widget.repo,
        entry: entry,
        readOnly: readOnly,
        onUnauthorized: widget.onUnauthorized,
      )),
    );
    if (changed == true && mounted) {
      await _loadTree();
    }
  }

  Future<String?> _askNameDialog({
    required String title,
    required String hint,
    String initial = '',
  }) async {
    final ctrl = TextEditingController(text: initial);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: C.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: C.borderHi),
        ),
        title: Text(title,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textDirection: TextDirection.ltr,
          contextMenuBuilder: arContextMenu,
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: const TextStyle(color: C.dim, fontSize: 14),
            filled: true,
            fillColor: C.bg,
            border: ob,
            enabledBorder: ob,
            focusedBorder: obFocus,
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return res;
  }

  bool _isValidSegment(String name) =>
      name.isNotEmpty &&
      name != '.' &&
      name != '..' &&
      !name.contains('/') &&
      !name.contains('\\');

  Future<void> _runMutation(
    Future<void> Function() action,
    String successMsg,
  ) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(successMsg)),
      );
      await _loadTree();
    } on UnauthorizedException {
      if (mounted) setState(() => _busy = false);
      await _on401();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _createNewFile() async {
    final name = await _askNameDialog(
      title: 'ملف جديد',
      hint: 'مثال: main.dart',
    );
    if (name == null || !mounted) return;
    if (!_isValidSegment(name)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('اسم الملف غير صالح')),
      );
      return;
    }
    final targetPath = _joinPath(name);
    await _runMutation(
      () async {
        await GithubService.instance.commitChanges(
          token: widget.token,
          owner: widget.repo.owner,
          repo: widget.repo.name,
          branch: widget.repo.defaultBranch,
          message: 'bynBuild: إنشاء $targetPath',
          changes: <String, Object?>{targetPath: utf8.encode('')},
        );
      },
      'تم إنشاء الملف $name',
    );
  }

  Future<void> _createNewFolder() async {
    final name = await _askNameDialog(
      title: 'مجلد جديد',
      hint: 'مثال: utils',
    );
    if (name == null || !mounted) return;
    if (!_isValidSegment(name)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('اسم المجلد غير صالح')),
      );
      return;
    }
    final keepPath = '${_joinPath(name)}/.gitkeep';
    await _runMutation(
      () async {
        await GithubService.instance.commitChanges(
          token: widget.token,
          owner: widget.repo.owner,
          repo: widget.repo.name,
          branch: widget.repo.defaultBranch,
          message: 'bynBuild: إنشاء مجلد $name',
          changes: <String, Object?>{keepPath: const <int>[]},
        );
      },
      'تم إنشاء المجلد $name',
    );
  }

  Future<void> _uploadSingleFileFromPhone() async {
    try {
      final PlatformFile? f = await FilePicker.pickFile();
      if (f == null || !mounted) return;
      final int? size = f.lengthSync() ?? await f.length();
      if (size != null && size > GithubService.kMaxUploadFileBytes) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('حجم الملف يتجاوز الحد الأقصى المسموح (100 ميجابايت)'),
          ),
        );
        return;
      }
      final bytes = await f.readAsBytes();
      if (bytes.length > GithubService.kMaxUploadFileBytes) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('حجم الملف يتجاوز الحد الأقصى المسموح (100 ميجابايت)'),
          ),
        );
        return;
      }
      final targetPath = _joinPath(f.name);
      await _runMutation(
        () async {
          await GithubService.instance.commitChanges(
            token: widget.token,
            owner: widget.repo.owner,
            repo: widget.repo.name,
            branch: widget.repo.defaultBranch,
            message: 'bynBuild: رفع $targetPath',
            changes: <String, Object?>{targetPath: bytes},
          );
        },
        'تم رفع الملف ${f.name}',
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تعذر قراءة الملف المختار')),
      );
    }
  }

  Future<void> _uploadZipOverProject() async {
    String? tempCopied;
    try {
      final PlatformFile? f = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const <String>['zip'],
      );
      if (f == null || !mounted) return;
      if (!f.name.toLowerCase().endsWith('.zip')) {
        setState(() => _error = 'يرجى اختيار ملف بامتداد .zip فقط');
        return;
      }
      var zipPath = f.path;
      if (zipPath == null || zipPath.isEmpty) {
        final bytes = await f.readAsBytes();
        final tmp = File(
          '${Directory.systemTemp.path}/proj_zip_${DateTime.now().millisecondsSinceEpoch}.zip',
        );
        await tmp.writeAsBytes(bytes, flush: true);
        zipPath = tmp.path;
        tempCopied = zipPath;
      }

      setState(() {
        _uploadingZip = true;
        _zipProgress = 0.03;
        _zipProgressLabel = 'جارٍ تجهيز رفع ZIP...';
        _error = null;
      });

      final result = await GithubService.instance.uploadZip(
        token: widget.token,
        zipPath: zipPath,
        targetExistingRepo: widget.repo,
        onProgress: (p, label) {
          if (!mounted) return;
          setState(() {
            _zipProgress = p;
            _zipProgressLabel = label;
          });
        },
      );

      if (!mounted) return;
      setState(() => _uploadingZip = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تم رفع ${result.uploadedCount} ملف بنجاح')),
      );
      unawaited(_loadTree());
      widget.onZipUploaded(result);
    } on UnauthorizedException {
      if (mounted) setState(() => _uploadingZip = false);
      await _on401();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _uploadingZip = false;
        _error = e.toString();
      });
    } finally {
      if (tempCopied != null) {
        try {
          final f = File(tempCopied);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
  }

  Future<void> _renameEntry(RepoTreeEntry entry) async {
    final oldName = _baseName(entry.path);
    final newName = await _askNameDialog(
      title: entry.isDir ? 'تعديل اسم المجلد' : 'تعديل اسم الملف',
      hint: 'الاسم الجديد',
      initial: oldName,
    );
    if (newName == null || newName == oldName || !mounted) return;
    if (!_isValidSegment(newName)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('الاسم غير صالح')),
      );
      return;
    }

    final idx = entry.path.lastIndexOf('/');
    final newPath =
        idx < 0 ? newName : '${entry.path.substring(0, idx)}/$newName';

    if (entry.isDir && _truncated) {
      _snack('المشروع كبير ولم تُحمَّل كل ملفاته، لا يمكن إعادة تسمية مجلد بأمان.');
      return;
    }
    final changes = <String, Object?>{};
    if (entry.isFile) {
      changes[newPath] = ExistingBlobRef(entry.sha);
      changes[entry.path] = null;
    } else {
      final prefix = '${entry.path}/';
      for (final item in _allEntries) {
        if (item.isFile && item.path.startsWith(prefix)) {
          final rel = item.path.substring(prefix.length);
          changes['$newPath/$rel'] = ExistingBlobRef(item.sha);
          changes[item.path] = null;
        }
      }
      if (changes.isEmpty) return;
    }

    await _runMutation(
      () async {
        await GithubService.instance.commitChanges(
          token: widget.token,
          owner: widget.repo.owner,
          repo: widget.repo.name,
          branch: widget.repo.defaultBranch,
          message: 'bynBuild: إعادة تسمية ${entry.path}',
          changes: changes,
        );
      },
      'تم تعديل الاسم بنجاح',
    );
  }

  Future<void> _deleteEntry(RepoTreeEntry entry) async {
    final name = _baseName(entry.path);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: C.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: C.borderHi),
        ),
        title: const Text('تأكيد الحذف',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        content: Text(
          entry.isDir
              ? 'هل تريد حذف المجلد $name وكل الملفات بداخله؟'
              : 'هل تريد حذف الملف $name؟',
          style: const TextStyle(fontSize: 14, color: C.muted),
        ),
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
    if (confirm != true || !mounted) return;
    if (entry.isDir && _truncated) {
      _snack('المشروع كبير ولم تُحمَّل كل ملفاته، لا يمكن حذف مجلد بأمان من هنا.');
      return;
    }

    final changes = <String, Object?>{};
    if (entry.isFile) {
      changes[entry.path] = null;
    } else {
      final prefix = '${entry.path}/';
      for (final item in _allEntries) {
        if (item.isFile && item.path.startsWith(prefix)) {
          changes[item.path] = null;
        }
      }
      if (changes.isEmpty) return;
    }

    await _runMutation(
      () async {
        await GithubService.instance.commitChanges(
          token: widget.token,
          owner: widget.repo.owner,
          repo: widget.repo.name,
          branch: widget.repo.defaultBranch,
          message: 'bynBuild: حذف ${entry.path}',
          changes: changes,
        );
      },
      'تم الحذف بنجاح',
    );
  }

  void _showEntryMenu(RepoTreeEntry entry) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: C.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        side: BorderSide(color: C.borderHi),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                _baseName(entry.path),
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.right,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              _sheetRow(Icons.visibility_outlined, 'عرض', C.text, () {
                Navigator.pop(ctx);
                if (entry.isDir) {
                  setState(() => _currentDir = entry.path);
                } else {
                  unawaited(_openFile(entry, readOnly: true));
                }
              }),
              _sheetRow(Icons.edit_outlined, 'تعديل الاسم', C.text, () {
                Navigator.pop(ctx);
                unawaited(_renameEntry(entry));
              }),
              _sheetRow(Icons.delete_outline_rounded, 'حذف', C.error, () {
                Navigator.pop(ctx);
                unawaited(_deleteEntry(entry));
              }),
            ],
          ),
        ),
      ),
    );
  }

  void _showAddMenu() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: C.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        side: BorderSide(color: C.borderHi),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text(
                'إضافة إلى المسار الحالي',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              _sheetRow(Icons.note_add_outlined, 'ملف جديد', C.text, () {
                Navigator.pop(ctx);
                unawaited(_createNewFile());
              }),
              _sheetRow(Icons.create_new_folder_outlined, 'مجلد جديد', C.text,
                  () {
                Navigator.pop(ctx);
                unawaited(_createNewFolder());
              }),
              _sheetRow(Icons.upload_file_outlined, 'رفع ملف من الهاتف', C.text,
                  () {
                Navigator.pop(ctx);
                unawaited(_uploadSingleFileFromPhone());
              }),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sheetRow(
    IconData icon,
    String label,
    Color color,
    VoidCallback onTap,
  ) =>
      InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: SizedBox(
          height: 50,
          child: Row(children: <Widget>[
            const SizedBox(width: 6),
            Icon(icon, color: color, size: 21),
            const SizedBox(width: 14),
            Text(label, style: TextStyle(fontSize: 15, color: color)),
          ]),
        ),
      );

  Widget _row(RepoTreeEntry e, bool disabled, {bool showPath = false}) {
    final name = _baseName(e.path);
    final color = _colorFor(e);
    final ext = _ext(e.path);
    String sub;
    if (showPath) {
      sub = e.path;
    } else if (e.isDir) {
      final n = _childCount(e.path);
      sub = n == 0 ? 'مجلد' : '$n ملف';
    } else {
      final parts = <String>[
        if (ext.isNotEmpty) ext.toUpperCase(),
        if (e.size > 0) formatBytes(e.size),
      ];
      sub = parts.join(' • ');
    }
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: disabled
            ? null
            : () {
                if (e.isDir) {
                  setState(() {
                    _currentDir = e.path;
                    _searchCtrl.clear();
                  });
                } else {
                  unawaited(_openFile(e, readOnly: false));
                }
              },
        onLongPress: disabled ? null : () => _showEntryMenu(e),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: boxDeco(C.surface),
          child: Row(children: <Widget>[
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: color.withValues(alpha: .13),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(_iconFor(e), size: 21, color: color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    name,
                    textDirection: TextDirection.ltr,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 14.5, fontWeight: FontWeight.w700),
                  ),
                  if (sub.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        sub,
                        textDirection: TextDirection.ltr,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, color: C.dim),
                      ),
                    ),
                ],
              ),
            ),
            if (e.isDir)
              const Icon(Icons.chevron_left_rounded, size: 20, color: C.muted)
            else
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.more_vert, size: 19, color: C.muted),
                onPressed: disabled ? null : () => _showEntryMenu(e),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _searchBar() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Row(children: <Widget>[
          Expanded(
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => setState(() {}),
              textDirection: TextDirection.ltr,
              contextMenuBuilder: arContextMenu,
              decoration: InputDecoration(
                hintText: 'ابحث عن ملف أو مجلد...',
                hintStyle: const TextStyle(color: C.dim, fontSize: 13.5),
                prefixIcon:
                    const Icon(Icons.search_rounded, color: C.muted, size: 20),
                suffixIcon: _searchCtrl.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.close_rounded,
                            color: C.muted, size: 18),
                        onPressed: () => setState(_searchCtrl.clear),
                      )
                    : null,
                isDense: true,
                filled: true,
                fillColor: C.surface,
                border: ob,
                enabledBorder: ob,
                focusedBorder: obFocus,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              ),
            ),
          ),
          const SizedBox(width: 8),
          PopupMenuButton<_SortMode>(
            tooltip: 'ترتيب',
            color: C.surface,
            icon: const Icon(Icons.sort_rounded, color: C.text),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: C.borderHi),
            ),
            onSelected: (m) => setState(() => _sort = m),
            itemBuilder: (_) => <PopupMenuEntry<_SortMode>>[
              for (final m in _SortMode.values)
                PopupMenuItem<_SortMode>(
                  value: m,
                  child: Row(children: <Widget>[
                    Icon(
                      _sort == m
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 18,
                      color: _sort == m ? C.accent : C.muted,
                    ),
                    const SizedBox(width: 10),
                    Text(m.label, style: const TextStyle(fontSize: 14)),
                  ]),
                ),
            ],
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !widget.active || _currentDir.isEmpty,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          // زر الرجوع يصعد مجلداً واحداً بدل الخروج من المشروع
          final i = _currentDir.lastIndexOf('/');
          setState(
              () => _currentDir = i < 0 ? '' : _currentDir.substring(0, i));
        },
        child: _buildBody(context),
      );

  Widget _breadcrumb() {
    final segments =
        _currentDir.isEmpty ? const <String>[] : _currentDir.split('/');
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: const BoxDecoration(
        color: C.surface,
        border: Border(
          top: BorderSide(color: C.border),
          bottom: BorderSide(color: C.border),
        ),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Row(children: <Widget>[
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => setState(() => _currentDir = ''),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Row(children: <Widget>[
                  Icon(
                    Icons.home_outlined,
                    size: 16,
                    color: _currentDir.isEmpty ? C.accent : C.muted,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '/',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: _currentDir.isEmpty ? C.accent : C.muted,
                    ),
                  ),
                ]),
              ),
            ),
            for (var i = 0; i < segments.length; i++) ...<Widget>[
              const Icon(Icons.chevron_right_rounded, size: 16, color: C.dim),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () {
                  final target = segments.sublist(0, i + 1).join('/');
                  setState(() => _currentDir = target);
                },
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Text(
                    segments[i],
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: i == segments.length - 1
                          ? FontWeight.w800
                          : FontWeight.w600,
                      color: i == segments.length - 1 ? C.accent : C.text,
                    ),
                  ),
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final searching = _query.isNotEmpty;
    final items = searching ? _searchResults() : _currentLevelItems();
    final disabled = _busy || _uploadingZip;

    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
          child: Row(children: <Widget>[
            Expanded(
              child: OButton(
                label: 'إضافة',
                icon: Icons.add_rounded,
                height: 42,
                onPressed: disabled ? null : _showAddMenu,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OButton(
                label: _uploadingZip ? 'جارٍ الرفع...' : 'رفع ZIP',
                icon: Icons.folder_zip_outlined,
                accent: false,
                height: 42,
                onPressed: disabled ? null : _uploadZipOverProject,
              ),
            ),
          ]),
        ),
        if (_uploadingZip)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: boxDeco(C.surface),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(children: <Widget>[
                    Expanded(
                      child: Text(_zipProgressLabel,
                          style: const TextStyle(fontSize: 13)),
                    ),
                    Text(
                      '${(_zipProgress * 100).round()}%',
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: C.accent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: _zipProgress.clamp(0.0, 1.0),
                      minHeight: 5,
                      backgroundColor: C.border,
                      color: C.accent,
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (_busy)
          const LinearProgressIndicator(
            minHeight: 2.5,
            backgroundColor: C.border,
            color: C.accent,
          ),
        _searchBar(),
        if (!searching) _breadcrumb(),
        if (_truncated)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            color: C.warn.withValues(alpha: .10),
            child: const Text(
              'المشروع كبير جداً؛ قد لا تظهر بعض الملفات العميقة في القائمة.',
              style: TextStyle(fontSize: 12, color: C.warn),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: ErrorBanner(message: _error!),
          ),
        Expanded(
          child: _loading
              ? const Center(
                  child: CircularProgressIndicator(
                      strokeWidth: 2.4, color: C.accent),
                )
              : RefreshIndicator(
                  color: C.accent,
                  backgroundColor: C.surface,
                  onRefresh: _loadTree,
                  child: items.isEmpty
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: <Widget>[
                            const SizedBox(height: 64),
                            const Icon(Icons.folder_open_rounded,
                                size: 44, color: C.dim),
                            const SizedBox(height: 10),
                            const Text(
                              'لا توجد ملفات في هذا المسار',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 14.5, color: C.muted),
                            ),
                            if (_error != null) ...<Widget>[
                              const SizedBox(height: 14),
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 48),
                                child: OButton(
                                  label: 'إعادة المحاولة',
                                  icon: Icons.refresh_rounded,
                                  height: 42,
                                  onPressed: _loadTree,
                                ),
                              ),
                            ],
                          ],
                        )
                      : ListView.separated(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                          itemCount: items.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (_, i) =>
                              _row(items[i], disabled, showPath: searching),
                        ),
                ),
        ),
      ],
    );
  }
}

enum _SortMode {
  name('الاسم'),
  size('الحجم'),
  type('النوع');

  const _SortMode(this.label);
  final String label;
}
