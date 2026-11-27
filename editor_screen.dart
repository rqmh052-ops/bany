import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'github_service.dart';
import 'theme.dart';

// ───────── شاشة محرر / عارض الملفات ─────────
class EditorScreen extends StatefulWidget {
  const EditorScreen({
    super.key,
    required this.token,
    required this.repo,
    required this.entry,
    required this.readOnly,
    required this.onUnauthorized,
  });

  final String token;
  final GithubRepo repo;
  final RepoTreeEntry entry;
  final bool readOnly;
  final Future<void> Function() onUnauthorized;

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  static const int _maxEditableBytes = 1024 * 1024; // 1 MB
  static const int _maxImagePreviewBytes = 5 * 1024 * 1024; // 5 MB

  final TextEditingController _ctrl = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  bool _nonEditable = false;
  bool _wrapLines = true;
  String? _nonEditableReason;
  Uint8List? _previewImageBytes;
  String _originalText = '';
  String? _error;

  bool get _dirty =>
      !widget.readOnly && !_nonEditable && _ctrl.text != _originalText;

  String get _fileName => widget.entry.path.split('/').last;

  bool _isImagePath(String path) {
    final low = path.toLowerCase();
    return low.endsWith('.png') ||
        low.endsWith('.jpg') ||
        low.endsWith('.jpeg') ||
        low.endsWith('.gif') ||
        low.endsWith('.webp');
  }

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onTextChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onTextChanged);
    _ctrl.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _on401() async {
    if (mounted) Navigator.pop(context, false);
    await widget.onUnauthorized();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _nonEditable = false;
      _nonEditableReason = null;
      _previewImageBytes = null;
    });

    if (widget.entry.size > _maxEditableBytes &&
        !(_isImagePath(widget.entry.path) &&
            widget.entry.size <= _maxImagePreviewBytes)) {
      setState(() {
        _loading = false;
        _nonEditable = true;
        _nonEditableReason =
            'حجم الملف أكبر من 1 ميجابايت (${formatBytes(widget.entry.size)}) ولا يمكن تحريره نصياً.';
      });
      return;
    }

    try {
      final bytes = await GithubService.instance.getBlobBytes(
        widget.token,
        widget.repo.owner,
        widget.repo.name,
        widget.entry.sha,
      );
      if (!mounted) return;

      if (bytes.length > _maxEditableBytes) {
        setState(() {
          _loading = false;
          _nonEditable = true;
          _nonEditableReason =
              'حجم الملف أكبر من 1 ميجابايت (${formatBytes(bytes.length)}) ولا يمكن تحريره نصياً.';
          if (_isImagePath(widget.entry.path) &&
              bytes.length <= _maxImagePreviewBytes) {
            _previewImageBytes = Uint8List.fromList(bytes);
          }
        });
        return;
      }

      if (_isImagePath(widget.entry.path)) {
        setState(() {
          _loading = false;
          _nonEditable = true;
          _nonEditableReason = 'هذا الملف صورة ولا يمكن تحريره كملف نصي.';
          _previewImageBytes = Uint8List.fromList(bytes);
        });
        return;
      }

      try {
        final decoded = utf8.decode(bytes, allowMalformed: false);
        if (decoded.contains('\u0000')) {
          throw const FormatException('binary');
        }
        _originalText = decoded;
        _ctrl.text = decoded;
        setState(() => _loading = false);
      } on FormatException {
        setState(() {
          _loading = false;
          _nonEditable = true;
          _nonEditableReason = 'هذا الملف ثنائي (Binary) ولا يمكن تحريره نصياً.';
        });
      }
    } on UnauthorizedException {
      await _on401();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _save() async {
    if (!_dirty || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final bytes = utf8.encode(_ctrl.text);
      await GithubService.instance.commitChanges(
        token: widget.token,
        owner: widget.repo.owner,
        repo: widget.repo.name,
        branch: widget.repo.defaultBranch,
        message: 'bynBuild: تعديل ${widget.entry.path}',
        changes: <String, Object?>{widget.entry.path: bytes},
      );
      if (!mounted) return;
      _originalText = _ctrl.text;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حفظ التعديلات بنجاح')),
      );
      Navigator.pop(context, true);
    } on UnauthorizedException {
      if (mounted) setState(() => _saving = false);
      await _on401();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _renameFile() async {
    final nameCtrl = TextEditingController(text: _fileName);
    final newName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: C.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: C.borderHi),
        ),
        title: const Text('تعديل اسم الملف',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        content: TextField(
          controller: nameCtrl,
          textDirection: TextDirection.ltr,
          contextMenuBuilder: arContextMenu,
          decoration: InputDecoration(
            hintText: 'الاسم الجديد',
            hintStyle: const TextStyle(color: C.dim),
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
            onPressed: () => Navigator.pop(ctx, nameCtrl.text.trim()),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    nameCtrl.dispose();
    if (newName == null ||
        newName.isEmpty ||
        newName == _fileName ||
        newName.contains('/') ||
        newName.contains('..') ||
        !mounted) {
      return;
    }

    final idx = widget.entry.path.lastIndexOf('/');
    final newPath =
        idx < 0 ? newName : '${widget.entry.path.substring(0, idx)}/$newName';

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await GithubService.instance.commitChanges(
        token: widget.token,
        owner: widget.repo.owner,
        repo: widget.repo.name,
        branch: widget.repo.defaultBranch,
        message: 'bynBuild: إعادة تسمية ${widget.entry.path}',
        changes: <String, Object?>{
          newPath: ExistingBlobRef(widget.entry.sha),
          widget.entry.path: null,
        },
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم تعديل الاسم بنجاح')),
      );
      Navigator.pop(context, true);
    } on UnauthorizedException {
      if (mounted) setState(() => _saving = false);
      await _on401();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _deleteFile() async {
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
        content: Text('هل تريد حذف الملف $_fileName نهائياً من المشروع؟',
            style: const TextStyle(fontSize: 14, color: C.muted)),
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
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await GithubService.instance.commitChanges(
        token: widget.token,
        owner: widget.repo.owner,
        repo: widget.repo.name,
        branch: widget.repo.defaultBranch,
        message: 'bynBuild: حذف ${widget.entry.path}',
        changes: <String, Object?>{widget.entry.path: null},
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حذف الملف بنجاح')),
      );
      Navigator.pop(context, true);
    } on UnauthorizedException {
      if (mounted) setState(() => _saving = false);
      await _on401();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.toString();
      });
    }
  }

  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: C.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: C.borderHi),
        ),
        title: const Text('تعديلات غير محفوظة',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        content: const Text(
            'لديك تعديلات لم تُحفظ بعد. هل تريد الخروج وتجاهلها؟',
            style: TextStyle(fontSize: 14, color: C.muted)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('البقاء'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: C.error),
            child: const Text('تجاهل والخروج'),
          ),
        ],
      ),
    );
    return discard == true;
  }

  @override
  Widget build(BuildContext context) {
    final lineCount =
        _ctrl.text.isEmpty ? 1 : '\n'.allMatches(_ctrl.text).length + 1;

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final ok = await _confirmDiscard();
        if (ok && mounted) Navigator.pop(context, false);
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: <Widget>[
              Header(
                title: _fileName,
                back: true,
                ltrTitle: true,
                onBack: () async {
                  final ok = await _confirmDiscard();
                  if (ok && mounted) Navigator.pop(context, false);
                },
                actions: <Widget>[
                  if (!_loading && !_nonEditable && _error == null)
                    IconButton(
                      tooltip: _wrapLines ? 'إلغاء التفاف الأسطر' : 'التفاف الأسطر',
                      color: _wrapLines ? C.accent : C.muted,
                      icon: const Icon(Icons.wrap_text_rounded, size: 20),
                      onPressed: () => setState(() => _wrapLines = !_wrapLines),
                    ),
                  if (!widget.readOnly && !_loading && !_nonEditable)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: OButton(
                        label: _saving ? 'حفظ...' : 'حفظ',
                        icon: Icons.save_outlined,
                        height: 36,
                        fontSize: 13,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        onPressed: (_dirty && !_saving) ? _save : null,
                      ),
                    ),
                ],
              ),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: const BoxDecoration(
                  color: C.surface,
                  border: Border(bottom: BorderSide(color: C.border)),
                ),
                child: Row(children: <Widget>[
                  Expanded(
                    child: Text(
                      widget.entry.path,
                      textDirection: TextDirection.ltr,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: C.muted),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (widget.readOnly)
                    const Text('قراءة فقط',
                        style: TextStyle(fontSize: 11.5, color: C.warn))
                  else if (!_loading && !_nonEditable)
                    Text('$lineCount سطر',
                        style: const TextStyle(fontSize: 11.5, color: C.dim)),
                ]),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                  child: ErrorBanner(message: _error!),
                ),
              Expanded(
                child: _loading
                    ? const Center(
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: C.accent),
                      )
                    : _nonEditable
                        ? SingleChildScrollView(
                            padding: const EdgeInsets.all(16),
                            child: Container(
                              padding: const EdgeInsets.all(16),
                              decoration: boxDeco(C.surface, raised: true),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  const Icon(Icons.insert_drive_file_outlined,
                                      size: 40, color: C.muted),
                                  const SizedBox(height: 12),
                                  Text(
                                    _nonEditableReason ??
                                        'لا يمكن تحرير هذا الملف نصياً.',
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                        fontSize: 14,
                                        color: C.text,
                                        height: 1.5),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'الحجم: ${formatBytes(widget.entry.size)}',
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                        fontSize: 12.5, color: C.muted),
                                  ),
                                  if (_previewImageBytes != null) ...<Widget>[
                                    const SizedBox(height: 16),
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        color: C.console,
                                        constraints: const BoxConstraints(
                                            maxHeight: 280),
                                        child: Image.memory(
                                          _previewImageBytes!,
                                          fit: BoxFit.contain,
                                        ),
                                      ),
                                    ),
                                  ],
                                  if (!widget.readOnly) ...<Widget>[
                                    const SizedBox(height: 18),
                                    Row(children: <Widget>[
                                      Expanded(
                                        child: OButton(
                                          label: 'تعديل الاسم',
                                          icon: Icons.edit_outlined,
                                          height: 44,
                                          onPressed:
                                              _saving ? null : _renameFile,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: OButton(
                                          label: 'حذف',
                                          icon: Icons.delete_outline_rounded,
                                          danger: true,
                                          height: 44,
                                          onPressed:
                                              _saving ? null : _deleteFile,
                                        ),
                                      ),
                                    ]),
                                  ],
                                ],
                              ),
                            ),
                          )
                        : Container(
                            color: C.console,
                            child: _wrapLines
                                ? TextField(
                                    controller: _ctrl,
                                    readOnly: widget.readOnly || _saving,
                                    maxLines: null,
                                    expands: true,
                                    textAlignVertical: TextAlignVertical.top,
                                    textDirection: TextDirection.ltr,
                                    contextMenuBuilder: arContextMenu,
                                    style: mono,
                                    decoration: const InputDecoration(
                                      border: InputBorder.none,
                                      contentPadding: EdgeInsets.all(14),
                                    ),
                                  )
                                : SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    child: SizedBox(
                                      width: 1400,
                                      child: TextField(
                                        controller: _ctrl,
                                        readOnly: widget.readOnly || _saving,
                                        maxLines: null,
                                        expands: true,
                                        textAlignVertical:
                                            TextAlignVertical.top,
                                        textDirection: TextDirection.ltr,
                                        contextMenuBuilder: arContextMenu,
                                        style: mono,
                                        decoration: const InputDecoration(
                                          border: InputBorder.none,
                                          contentPadding: EdgeInsets.all(14),
                                        ),
                                      ),
                                    ),
                                  ),
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
