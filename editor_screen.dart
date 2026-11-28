import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'github_service.dart';
import 'theme.dart';

// ───────── تلوين الصيغة (خفيف وسريع، يعمل على الهاتف بدون مكتبات) ─────────
class _CodeController extends TextEditingController {
  _CodeController();

  RegExp? _re;
  static const int _maxHighlightChars = 120000;

  static const String _kw =
      'abstract|as|async|await|break|case|catch|class|const|continue|default|do|else|enum|export|extends|extension|false|final|finally|for|fun|func|function|get|if|implements|import|in|interface|is|late|let|new|null|object|override|package|private|protected|public|required|return|set|static|super|switch|this|throw|true|try|typedef|val|var|void|when|while|with|yield|def|elif|lambda|from|pass|None|True|False|and|or|not|self|struct|impl|fn|mut|pub|use|mod|type|where|echo|fi|then|done|local';

  void setLang(String ext) {
    String? comment;
    switch (ext) {
      case 'dart':
      case 'kt':
      case 'kts':
      case 'java':
      case 'js':
      case 'ts':
      case 'c':
      case 'h':
      case 'cpp':
      case 'cs':
      case 'go':
      case 'rs':
      case 'swift':
      case 'gradle':
      case 'php':
        comment = r'//[^\n]*|/\*[\s\S]*?\*/';
        break;
      case 'py':
      case 'yml':
      case 'yaml':
      case 'sh':
      case 'toml':
      case 'properties':
      case 'rb':
      case 'conf':
        comment = r'#[^\n]*';
        break;
      case 'xml':
      case 'html':
      case 'htm':
      case 'svg':
        comment = r'<!--[\s\S]*?-->';
        break;
      case 'json':
        comment = r'(?!)'; // لا تعليقات في JSON
        break;
    }
    if (comment == null) {
      _re = null;
      return;
    }
    _re = RegExp(
      '($comment)'
      '|("(?:\\\\.|[^"\\\\\\n])*"|\'(?:\\\\.|[^\'\\\\\\n])*\')'
      '|(\\b(?:$_kw)\\b)'
      '|(\\b\\d+(?:\\.\\d+)?\\b)',
    );
  }

  static const TextStyle _sComment =
      TextStyle(color: C.dim, fontStyle: FontStyle.italic);
  static const TextStyle _sString = TextStyle(color: C.ok);
  static const TextStyle _sKeyword =
      TextStyle(color: C.accentEdge, fontWeight: FontWeight.w700);
  static const TextStyle _sNumber = TextStyle(color: C.warn);

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final re = _re;
    final t = text;
    if (re == null || t.isEmpty || t.length > _maxHighlightChars) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final spans = <TextSpan>[];
    var last = 0;
    for (final m in re.allMatches(t)) {
      if (m.end == m.start) continue;
      if (m.start > last) spans.add(TextSpan(text: t.substring(last, m.start)));
      final TextStyle st;
      if (m.group(1) != null) {
        st = _sComment;
      } else if (m.group(2) != null) {
        st = _sString;
      } else if (m.group(3) != null) {
        st = _sKeyword;
      } else {
        st = _sNumber;
      }
      spans.add(TextSpan(text: m.group(0), style: st));
      last = m.end;
    }
    if (last < t.length) spans.add(TextSpan(text: t.substring(last)));
    return TextSpan(style: style, children: spans);
  }
}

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

  final _CodeController _ctrl = _CodeController();
  final UndoHistoryController _undo = UndoHistoryController();
  final ScrollController _vScroll = ScrollController();
  final ScrollController _hScroll = ScrollController();
  final TextEditingController _findCtrl = TextEditingController();
  final TextEditingController _replCtrl = TextEditingController();
  final ValueNotifier<bool> _dirtyN = ValueNotifier<bool>(false);

  bool _loading = true;
  bool _saving = false;
  bool _nonEditable = false;
  bool _wrapLines = false;
  bool _showFind = false;
  bool _preview = false;
  bool _changed = false; // تغيّر شيء في المشروع (لتحديث قائمة الملفات عند الرجوع)
  double _fontSize = 13.5;
  String? _nonEditableReason;
  Uint8List? _previewImageBytes;
  String _originalText = '';
  String? _error;

  int _lineCount = 1;
  int _longestLine = 0;
  String _gutterText = '1';
  List<int> _matches = const <int>[];
  int _matchIdx = -1;

  Timer? _metricsTimer;
  Timer? _draftTimer;

  String get _fileName => widget.entry.path.split('/').last;
  String get _ext {
    final i = _fileName.lastIndexOf('.');
    return i <= 0 ? '' : _fileName.substring(i + 1).toLowerCase();
  }

  String get _draftKey => 'draft:${widget.repo.owner}/${widget.repo.name}:${widget.entry.path}';

  bool get _isMarkdown => _ext == 'md' || _ext == 'markdown';
  bool get _isJson => _ext == 'json';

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
    _ctrl.setLang(_ext);
    _ctrl.addListener(_onTextChanged);
    unawaited(_restorePrefs());
    unawaited(_load());
  }

  @override
  void dispose() {
    _metricsTimer?.cancel();
    _draftTimer?.cancel();
    _ctrl.removeListener(_onTextChanged);
    _ctrl.dispose();
    _undo.dispose();
    _vScroll.dispose();
    _hScroll.dispose();
    _findCtrl.dispose();
    _replCtrl.dispose();
    _dirtyN.dispose();
    super.dispose();
  }

  Future<void> _restorePrefs() async {
    final v = await LocalCache.read('editor_font');
    if (v is num && mounted) {
      setState(() => _fontSize = v.toDouble().clamp(11.0, 22.0));
    }
  }

  void _setFont(double v) {
    final nv = v.clamp(11.0, 22.0);
    setState(() => _fontSize = nv);
    unawaited(LocalCache.write('editor_font', nv));
  }

  void _onTextChanged() {
    final d = !widget.readOnly && !_nonEditable && _ctrl.text != _originalText;
    if (d != _dirtyN.value) _dirtyN.value = d;
    _metricsTimer?.cancel();
    _metricsTimer = Timer(const Duration(milliseconds: 150), _recomputeMetrics);
    if (!widget.readOnly) {
      _draftTimer?.cancel();
      _draftTimer = Timer(const Duration(seconds: 2), _saveDraft);
    }
  }

  void _saveDraft() {
    if (!mounted) return;
    if (_dirtyN.value && _ctrl.text.length < 250000) {
      unawaited(LocalCache.write(_draftKey, _ctrl.text, maxBytes: 300 * 1024));
    } else if (!_dirtyN.value) {
      unawaited(LocalCache.write(_draftKey, null));
    }
  }

  void _recomputeMetrics() {
    if (!mounted) return;
    final t = _ctrl.text;
    var lines = 1;
    var longest = 0;
    var cur = 0;
    for (var i = 0; i < t.length; i++) {
      if (t.codeUnitAt(i) == 10) {
        lines++;
        if (cur > longest) longest = cur;
        cur = 0;
      } else {
        cur++;
      }
    }
    if (cur > longest) longest = cur;
    if (lines != _lineCount || longest != _longestLine) {
      final sb = StringBuffer();
      for (var i = 1; i <= lines; i++) {
        if (i > 1) sb.write('\n');
        sb.write(i);
      }
      _lineCount = lines;
      _longestLine = longest;
      _gutterText = sb.toString();
    }
    if (_showFind) _computeMatches(keepIndex: true);
    setState(() {});
  }

  Future<void> _on401() async {
    if (mounted) Navigator.pop(context, _changed);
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
      String decoded;
      try {
        decoded = utf8.decode(bytes, allowMalformed: false);
        if (decoded.contains('\u0000')) {
          throw const FormatException('binary');
        }
      } on FormatException {
        setState(() {
          _loading = false;
          _nonEditable = true;
          _nonEditableReason = 'هذا الملف ثنائي (Binary) ولا يمكن تحريره نصياً.';
        });
        return;
      }
      _originalText = decoded;
      _ctrl.text = decoded;
      _recomputeMetrics();
      setState(() => _loading = false);

      // مسودة محفوظة تلقائياً من جلسة سابقة؟
      if (!widget.readOnly) {
        final draft = await LocalCache.read(_draftKey);
        if (draft is String && draft.isNotEmpty && draft != decoded && mounted) {
          final restore = await confirmDialog(
            context,
            title: 'مسودة غير محفوظة',
            message: 'وجدنا تعديلات سابقة لم تُحفظ لهذا الملف. هل تريد استعادتها؟',
            confirmLabel: 'استعادة',
            cancelLabel: 'تجاهل',
          );
          if (restore && mounted) {
            _ctrl.text = draft;
            _recomputeMetrics();
          } else {
            unawaited(LocalCache.write(_draftKey, null));
          }
        }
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
    if (!_dirtyN.value || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final text = _ctrl.text;
      await GithubService.instance.commitChanges(
        token: widget.token,
        owner: widget.repo.owner,
        repo: widget.repo.name,
        branch: widget.repo.defaultBranch,
        message: 'bynBuild: تعديل ${widget.entry.path}',
        changes: <String, Object?>{widget.entry.path: utf8.encode(text)},
      );
      if (!mounted) return;
      _originalText = text;
      _changed = true;
      _dirtyN.value = _ctrl.text != _originalText;
      unawaited(LocalCache.write(_draftKey, null));
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حفظ التعديلات بنجاح')),
      );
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
    final ok = await confirmDialog(
      context,
      title: 'تأكيد الحذف',
      message: 'هل تريد حذف الملف $_fileName نهائياً من المشروع؟',
      confirmLabel: 'حذف',
      danger: true,
    );
    if (!ok || !mounted) return;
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
      unawaited(LocalCache.write(_draftKey, null));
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

  Future<void> _requestExit() async {
    if (_dirtyN.value) {
      final discard = await confirmDialog(
        context,
        title: 'تعديلات غير محفوظة',
        message: 'لديك تعديلات لم تُحفظ بعد. هل تريد الخروج وتجاهلها؟',
        confirmLabel: 'تجاهل والخروج',
        cancelLabel: 'البقاء',
        danger: true,
      );
      if (!discard || !mounted) return;
      unawaited(LocalCache.write(_draftKey, null));
    }
    if (mounted) Navigator.pop(context, _changed);
  }

  // ───────── بحث واستبدال وانتقال ─────────
  void _computeMatches({bool keepIndex = false}) {
    final q = _findCtrl.text.toLowerCase();
    if (q.isEmpty) {
      setState(() {
        _matches = const <int>[];
        _matchIdx = -1;
      });
      return;
    }
    final t = _ctrl.text.toLowerCase();
    final list = <int>[];
    var from = 0;
    while (list.length < 5000) {
      final i = t.indexOf(q, from);
      if (i < 0) break;
      list.add(i);
      from = i + q.length;
    }
    setState(() {
      _matches = list;
      if (list.isEmpty) {
        _matchIdx = -1;
      } else if (!keepIndex || _matchIdx < 0 || _matchIdx >= list.length) {
        _matchIdx = 0;
      }
    });
  }

  void _scrollToOffset(int charOffset) {
    if (!_vScroll.hasClients) return;
    final text = _ctrl.text;
    final end = charOffset > text.length ? text.length : charOffset;
    var line = 0;
    for (var i = 0; i < end; i++) {
      if (text.codeUnitAt(i) == 10) line++;
    }
    final y = 12 + line * _fontSize * 1.5 - 140;
    final max = _vScroll.position.maxScrollExtent;
    unawaited(_vScroll.animateTo(
      y < 0 ? 0 : (y > max ? max : y),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    ));
  }

  void _gotoMatch(int i) {
    if (_matches.isEmpty) return;
    final idx = (i + _matches.length) % _matches.length;
    final start = _matches[idx];
    setState(() => _matchIdx = idx);
    _ctrl.selection =
        TextSelection(baseOffset: start, extentOffset: start + _findCtrl.text.length);
    _scrollToOffset(start);
  }

  void _replaceCurrent() {
    if (_matchIdx < 0 || _matchIdx >= _matches.length || widget.readOnly) return;
    final start = _matches[_matchIdx];
    final len = _findCtrl.text.length;
    final t = _ctrl.text;
    final nt = t.replaceRange(start, start + len, _replCtrl.text);
    _ctrl.value = TextEditingValue(
      text: nt,
      selection: TextSelection.collapsed(offset: start + _replCtrl.text.length),
    );
    _computeMatches(keepIndex: true);
  }

  void _replaceAll() {
    final q = _findCtrl.text;
    if (q.isEmpty || widget.readOnly || _matches.isEmpty) return;
    final n = _matches.length;
    final re = RegExp(RegExp.escape(q), caseSensitive: false);
    final repl = _replCtrl.text;
    _ctrl.value = TextEditingValue(
      text: _ctrl.text.replaceAllMapped(re, (_) => repl),
      selection: const TextSelection.collapsed(offset: 0),
    );
    _computeMatches();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('تم استبدال $n نتيجة')),
    );
  }

  Future<void> _gotoLine() async {
    final c = TextEditingController();
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: C.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: C.borderHi),
        ),
        title: const Text('الانتقال إلى سطر',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: TextInputType.number,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
            hintText: '1 - $_lineCount',
            hintStyle: const TextStyle(color: C.dim),
            filled: true,
            fillColor: C.bg,
            border: ob,
            enabledBorder: ob,
            focusedBorder: obFocus,
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: <Widget>[
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, c.text),
              child: const Text('انتقال')),
        ],
      ),
    );
    c.dispose();
    final n = int.tryParse((res ?? '').trim());
    if (n == null || !mounted) return;
    final target = n < 1 ? 1 : (n > _lineCount ? _lineCount : n);
    final t = _ctrl.text;
    var offset = 0;
    for (var i = 1; i < target; i++) {
      final nl = t.indexOf('\n', offset);
      if (nl < 0) break;
      offset = nl + 1;
    }
    _ctrl.selection = TextSelection.collapsed(offset: offset);
    _scrollToOffset(offset);
  }

  void _formatJson() {
    if (widget.readOnly) return;
    try {
      final pretty =
          const JsonEncoder.withIndent('  ').convert(jsonDecode(_ctrl.text));
      _ctrl.value = TextEditingValue(
        text: pretty,
        selection: const TextSelection.collapsed(offset: 0),
      );
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم تنسيق JSON')),
      );
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ملف JSON غير صالح، تعذر التنسيق')),
      );
    }
  }

  void _copy(String text, String msg) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  // ───────── الواجهة ─────────
  Widget _toolBtn(IconData icon, String tip, VoidCallback? onTap,
          {bool active = false}) =>
      IconButton(
        tooltip: tip,
        visualDensity: VisualDensity.compact,
        onPressed: onTap,
        color: active ? C.accent : C.text,
        disabledColor: C.dim,
        icon: Icon(icon, size: 20),
      );

  Widget _toolbar() {
    final ro = widget.readOnly || _saving;
    return Container(
      height: 42,
      decoration: const BoxDecoration(
        color: C.surface,
        border: Border(bottom: BorderSide(color: C.border)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: <Widget>[
          const SizedBox(width: 6),
          ValueListenableBuilder<UndoHistoryValue>(
            valueListenable: _undo,
            builder: (_, v, __) => Row(children: <Widget>[
              _toolBtn(Icons.undo_rounded, 'تراجع',
                  (!ro && v.canUndo) ? _undo.undo : null),
              _toolBtn(Icons.redo_rounded, 'إعادة',
                  (!ro && v.canRedo) ? _undo.redo : null),
            ]),
          ),
          _toolBtn(Icons.search_rounded, 'بحث واستبدال', () {
            setState(() => _showFind = !_showFind);
            if (_showFind) _computeMatches();
          }, active: _showFind),
          _toolBtn(Icons.format_list_numbered_rounded, 'انتقال إلى سطر',
              _gotoLine),
          _toolBtn(Icons.text_decrease_rounded, 'تصغير الخط',
              () => _setFont(_fontSize - 1)),
          _toolBtn(Icons.text_increase_rounded, 'تكبير الخط',
              () => _setFont(_fontSize + 1)),
          _toolBtn(Icons.wrap_text_rounded,
              _wrapLines ? 'إلغاء التفاف الأسطر' : 'التفاف الأسطر',
              () => setState(() => _wrapLines = !_wrapLines),
              active: _wrapLines),
          if (_isMarkdown)
            _toolBtn(Icons.visibility_outlined, 'معاينة Markdown',
                () => setState(() => _preview = !_preview),
                active: _preview),
          if (_isJson && !widget.readOnly)
            _toolBtn(Icons.data_object_rounded, 'تنسيق JSON', _formatJson),
        ]),
      ),
    );
  }

  Widget _findBar() => Container(
        color: C.surface,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(children: <Widget>[
          Row(children: <Widget>[
            Expanded(
              child: TextField(
                controller: _findCtrl,
                textDirection: TextDirection.ltr,
                contextMenuBuilder: arContextMenu,
                onChanged: (_) => _computeMatches(),
                onSubmitted: (_) => _gotoMatch(_matchIdx + 1),
                decoration: InputDecoration(
                  hintText: 'بحث...',
                  hintStyle: const TextStyle(color: C.dim, fontSize: 13.5),
                  isDense: true,
                  filled: true,
                  fillColor: C.bg,
                  border: ob,
                  enabledBorder: ob,
                  focusedBorder: obFocus,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              _matches.isEmpty
                  ? (_findCtrl.text.isEmpty ? '' : '0')
                  : '${_matchIdx + 1}/${_matches.length}',
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontSize: 12, color: C.muted),
            ),
            _toolBtn(Icons.keyboard_arrow_up_rounded, 'السابق',
                _matches.isEmpty ? null : () => _gotoMatch(_matchIdx - 1)),
            _toolBtn(Icons.keyboard_arrow_down_rounded, 'التالي',
                _matches.isEmpty ? null : () => _gotoMatch(_matchIdx + 1)),
            _toolBtn(Icons.close_rounded, 'إغلاق',
                () => setState(() => _showFind = false)),
          ]),
          if (!widget.readOnly) ...<Widget>[
            const SizedBox(height: 6),
            Row(children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _replCtrl,
                  textDirection: TextDirection.ltr,
                  contextMenuBuilder: arContextMenu,
                  decoration: InputDecoration(
                    hintText: 'استبدال بـ...',
                    hintStyle: const TextStyle(color: C.dim, fontSize: 13.5),
                    isDense: true,
                    filled: true,
                    fillColor: C.bg,
                    border: ob,
                    enabledBorder: ob,
                    focusedBorder: obFocus,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 10),
                  ),
                ),
              ),
              TextButton(
                onPressed: _matches.isEmpty ? null : _replaceCurrent,
                child: const Text('استبدال'),
              ),
              TextButton(
                onPressed: _matches.isEmpty ? null : _replaceAll,
                child: const Text('الكل'),
              ),
            ]),
          ],
        ]),
      );

  Widget _editor() {
    final style = mono.copyWith(fontSize: _fontSize);
    final charW = _fontSize * 0.62;
    final showGutter = !_wrapLines;
    final gutterW = _lineCount.toString().length * charW + 22;
    final screenW = MediaQuery.of(context).size.width;
    final needW = _longestLine * charW + 80;
    final avail = screenW - (showGutter ? gutterW : 0);
    final contentW = needW > avail ? needW : avail;

    final field = TextField(
      controller: _ctrl,
      undoController: _undo,
      readOnly: widget.readOnly || _saving,
      maxLines: null,
      keyboardType: TextInputType.multiline,
      textDirection: TextDirection.ltr,
      contextMenuBuilder: arContextMenu,
      style: style,
      cursorColor: C.accent,
      decoration: const InputDecoration(
        border: InputBorder.none,
        isCollapsed: true,
        contentPadding: EdgeInsets.fromLTRB(8, 12, 8, 220),
      ),
    );

    return Container(
      color: C.console,
      child: SingleChildScrollView(
        controller: _vScroll,
        child: Row(
          textDirection: TextDirection.ltr,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (showGutter)
              Container(
                width: gutterW,
                padding: const EdgeInsets.only(top: 12, right: 8),
                decoration: const BoxDecoration(
                  color: C.surface,
                  border: Border(right: BorderSide(color: C.border)),
                ),
                child: Text(
                  _gutterText,
                  textAlign: TextAlign.right,
                  style: style.copyWith(color: C.dim),
                ),
              ),
            Expanded(
              child: _wrapLines
                  ? field
                  : SingleChildScrollView(
                      controller: _hScroll,
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(width: contentW, child: field),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _nonEditableView() => SingleChildScrollView(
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
                _nonEditableReason ?? 'لا يمكن تحرير هذا الملف نصياً.',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, color: C.text, height: 1.5),
              ),
              const SizedBox(height: 8),
              Text(
                'الحجم: ${formatBytes(widget.entry.size)}',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12.5, color: C.muted),
              ),
              if (_previewImageBytes != null) ...<Widget>[
                const SizedBox(height: 16),
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    color: C.console,
                    constraints: const BoxConstraints(maxHeight: 360),
                    child: InteractiveViewer(
                      minScale: 1,
                      maxScale: 6,
                      child: Image.memory(
                        _previewImageBytes!,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'اضغط بإصبعين للتكبير',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11.5, color: C.dim),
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
                      onPressed: _saving ? null : _renameFile,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OButton(
                      label: 'حذف',
                      icon: Icons.delete_outline_rounded,
                      danger: true,
                      height: 44,
                      onPressed: _saving ? null : _deleteFile,
                    ),
                  ),
                ]),
              ],
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final canEdit = !_loading && !_nonEditable && _error == null;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_requestExit());
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: <Widget>[
              Header(
                title: _fileName,
                back: true,
                ltrTitle: true,
                onBack: () => unawaited(_requestExit()),
                actions: <Widget>[
                  if (canEdit && !widget.readOnly)
                    ValueListenableBuilder<bool>(
                      valueListenable: _dirtyN,
                      builder: (_, dirty, __) => OButton(
                        label: _saving ? 'حفظ...' : 'حفظ',
                        icon: Icons.save_outlined,
                        height: 36,
                        fontSize: 13,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        onPressed: (dirty && !_saving) ? _save : null,
                      ),
                    ),
                  if (canEdit)
                    PopupMenuButton<String>(
                      color: C.surface,
                      icon: const Icon(Icons.more_vert, color: C.text),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: const BorderSide(color: C.borderHi),
                      ),
                      onSelected: (v) {
                        switch (v) {
                          case 'copy':
                            _copy(_ctrl.text, 'تم نسخ محتوى الملف');
                            break;
                          case 'path':
                            _copy(widget.entry.path, 'تم نسخ المسار');
                            break;
                          case 'rename':
                            unawaited(_renameFile());
                            break;
                          case 'delete':
                            unawaited(_deleteFile());
                            break;
                        }
                      },
                      itemBuilder: (_) => <PopupMenuEntry<String>>[
                        const PopupMenuItem<String>(
                            value: 'copy', child: Text('نسخ كل المحتوى')),
                        const PopupMenuItem<String>(
                            value: 'path', child: Text('نسخ مسار الملف')),
                        if (!widget.readOnly) ...<PopupMenuEntry<String>>[
                          const PopupMenuItem<String>(
                              value: 'rename', child: Text('تعديل الاسم')),
                          const PopupMenuItem<String>(
                              value: 'delete', child: Text('حذف الملف')),
                        ],
                      ],
                    ),
                ],
              ),
              const ConnectionBanner(),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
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
                  else if (canEdit)
                    ValueListenableBuilder<bool>(
                      valueListenable: _dirtyN,
                      builder: (_, dirty, __) => Text(
                        dirty ? 'معدّل • $_lineCount سطر' : '$_lineCount سطر',
                        style: TextStyle(
                            fontSize: 11.5, color: dirty ? C.warn : C.dim),
                      ),
                    ),
                ]),
              ),
              if (canEdit && !_preview) _toolbar(),
              if (canEdit && _showFind && !_preview) _findBar(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                  child: Column(children: <Widget>[
                    ErrorBanner(message: _error!),
                    const SizedBox(height: 8),
                    OButton(
                      label: 'إعادة المحاولة',
                      icon: Icons.refresh_rounded,
                      height: 40,
                      onPressed: _load,
                    ),
                  ]),
                ),
              Expanded(
                child: _loading
                    ? const Center(
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: C.accent),
                      )
                    : _nonEditable
                        ? _nonEditableView()
                        : (_error != null
                            ? const SizedBox.shrink()
                            : (_preview
                                ? Column(children: <Widget>[
                                    _toolbar(),
                                    Expanded(
                                      child: _MarkdownView(text: _ctrl.text),
                                    ),
                                  ])
                                : _editor())),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ───────── معاينة Markdown مبسّطة ─────────
class _MarkdownView extends StatelessWidget {
  const _MarkdownView({required this.text});
  final String text;

  static final RegExp _arabic = RegExp(r'[\u0600-\u06FF]');

  TextDirection _dir(String s) =>
      _arabic.hasMatch(s) ? TextDirection.rtl : TextDirection.ltr;

  @override
  Widget build(BuildContext context) {
    final widgets = <Widget>[];
    var inCode = false;
    final code = StringBuffer();
    for (final raw in text.split('\n')) {
      final line = raw.trimRight();
      if (line.trimLeft().startsWith('```')) {
        if (inCode) {
          widgets.add(Container(
            width: double.infinity,
            margin: const EdgeInsets.symmetric(vertical: 6),
            padding: const EdgeInsets.all(10),
            decoration: boxDeco(C.console),
            child: SelectableText(
              code.toString().trimRight(),
              textDirection: TextDirection.ltr,
              style: mono.copyWith(fontSize: 12.5),
            ),
          ));
          code.clear();
        }
        inCode = !inCode;
        continue;
      }
      if (inCode) {
        code.writeln(raw);
        continue;
      }
      if (line.isEmpty) {
        widgets.add(const SizedBox(height: 8));
        continue;
      }
      final h = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(line);
      if (h != null) {
        final level = h.group(1)!.length;
        final size = <double>[24, 21, 18, 16, 15, 14][level - 1];
        final content = h.group(2)!;
        widgets.add(Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 4),
          child: SelectableText(
            content,
            textDirection: _dir(content),
            style: TextStyle(
              fontSize: size,
              fontWeight: FontWeight.w800,
              color: level <= 2 ? C.accentEdge : C.text,
            ),
          ),
        ));
        continue;
      }
      final b = RegExp(r'^\s*[-*+]\s+(.*)$').firstMatch(line);
      if (b != null) {
        final content = b.group(1)!;
        widgets.add(Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            textDirection: _dir(content),
            children: <Widget>[
              const Padding(
                padding: EdgeInsets.only(top: 7, left: 8, right: 8),
                child: Icon(Icons.circle, size: 6, color: C.accent),
              ),
              Expanded(
                child: SelectableText(
                  content,
                  textDirection: _dir(content),
                  style: const TextStyle(fontSize: 14.5, height: 1.5),
                ),
              ),
            ],
          ),
        ));
        continue;
      }
      if (line.startsWith('>')) {
        final content = line.replaceFirst(RegExp(r'^>\s?'), '');
        widgets.add(Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: C.surface,
            borderRadius: BorderRadius.circular(8),
            border: const Border(
              right: BorderSide(color: C.accent, width: 3),
            ),
          ),
          child: SelectableText(
            content,
            textDirection: _dir(content),
            style: const TextStyle(fontSize: 14, color: C.muted, height: 1.5),
          ),
        ));
        continue;
      }
      widgets.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: SelectableText(
          line,
          textDirection: _dir(line),
          style: const TextStyle(fontSize: 14.5, height: 1.6),
        ),
      ));
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: widgets,
    );
  }
}
