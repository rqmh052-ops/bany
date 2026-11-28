import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'github_service.dart';
import 'theme.dart';

// ───────── المحرر: تلوين الكود (نفس أسلوب محرر «بيان») ─────────
const Set<String> _codeExts = <String>{
  'dart', 'kt', 'kts', 'java', 'js', 'ts', 'c', 'h', 'cpp', 'cs', 'go', 'rs',
  'swift', 'gradle', 'php', 'py', 'yml', 'yaml', 'sh', 'toml', 'properties',
  'rb', 'conf', 'xml', 'html', 'htm', 'svg', 'json', 'css',
};

// جزء نصي له لون (أو لا): يُقسَّم لاحقاً عند حدود التظليل
class _Seg {
  const _Seg(this.start, this.end, this.style);
  final int start, end;
  final TextStyle? style;
}

class CodeController extends TextEditingController {
  CodeController(String text)
      : super.fromValue(TextEditingValue(
            text: text, selection: TextSelection.collapsed(offset: text.length)));

  static const int _maxHighlightChars = 150000;
  static const String _kw =
      'abstract|as|async|await|break|case|catch|class|const|continue|default|do|else|enum|export|extends|extension|false|final|finally|for|fun|func|function|get|if|implements|import|in|interface|is|late|let|new|null|object|override|package|private|protected|public|required|return|set|static|super|switch|this|throw|true|try|typedef|val|var|void|when|while|with|yield|def|elif|lambda|from|pass|None|True|False|and|or|not|self|struct|impl|fn|mut|pub|use|mod|type|where|echo|fi|then|done|local';

  RegExp? _re;

  // نتائج البحث الحالية (تظليل)
  List<TextRange> _matches = const <TextRange>[];
  int _current = -1;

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
      case 'css':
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
      '|(\\b\\d+(?:\\.\\d+)?\\b)'
      '|(\\b(?:$_kw)\\b)',
    );
  }

  void setMatches(List<TextRange> matches, int current) {
    _matches = matches;
    _current = current;
    notifyListeners();
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final t = text;
    final re = _re;
    if (t.isEmpty || t.length > _maxHighlightChars) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final segs = <_Seg>[];
    var i = 0;
    if (re != null) {
      for (final m in re.allMatches(t)) {
        if (m.end == m.start) continue;
        if (m.start > i) segs.add(_Seg(i, m.start, null));
        final TextStyle st;
        if (m.group(1) != null) {
          st = const TextStyle(color: C.dim, fontStyle: FontStyle.italic);
        } else if (m.group(2) != null) {
          st = const TextStyle(color: C.ok);
        } else if (m.group(3) != null) {
          st = const TextStyle(color: C.warn);
        } else {
          st = const TextStyle(color: C.accent);
        }
        segs.add(_Seg(m.start, m.end, st));
        i = m.end;
      }
    }
    if (i < t.length) segs.add(_Seg(i, t.length, null));

    if (_matches.isEmpty) {
      return TextSpan(style: style, children: <TextSpan>[
        for (final s in segs)
          TextSpan(text: t.substring(s.start, s.end), style: s.style),
      ]);
    }

    // علامة لكل حرف: 1 نتيجة بحث، 3 النتيجة الحالية (الأعلى أولوية)
    final marks = List<int>.filled(t.length, 0);
    void paint(TextRange r, int value) {
      final from = r.start < 0 ? 0 : r.start;
      final to = r.end > t.length ? t.length : r.end;
      for (var j = from; j < to; j++) {
        marks[j] = value;
      }
    }

    for (final r in _matches) {
      paint(r, 1);
    }
    if (_current >= 0 && _current < _matches.length) {
      paint(_matches[_current], 3);
    }

    final out = <TextSpan>[];
    for (final s in segs) {
      var a = s.start;
      while (a < s.end) {
        final mark = marks[a];
        var b = a + 1;
        while (b < s.end && marks[b] == mark) {
          b++;
        }
        TextStyle? st = s.style;
        if (mark != 0) {
          final bg = mark == 1
              ? C.warn.withValues(alpha: .28)
              : C.warn.withValues(alpha: .62);
          st = (st ?? const TextStyle()).copyWith(backgroundColor: bg);
        }
        out.add(TextSpan(text: t.substring(a, b), style: st));
        a = b;
      }
    }
    return TextSpan(style: style, children: out);
  }
}

// ───────── المحرر: المسافات والأقواس التلقائية ─────────
// يعمل فقط على إدخال/حذف حرف واحد عند المؤشر، ولا يتدخل أثناء الإدخال المركب
class CodeEditFormatter extends TextInputFormatter {
  const CodeEditFormatter();

  static const Map<String, String> _pairs = <String, String>{
    '(': ')',
    '[': ']',
    '{': '}',
    '"': '"',
    "'": "'",
  };
  static const Set<String> _closers = <String>{')', ']', '}'};
  static const Set<String> _strPrefixes = <String>{
    'r', 'b', 'u', 'f', 'rb', 'br', 'fr', 'rf'
  };
  static final RegExp _word = RegExp(r'[\p{L}\p{N}_]', unicode: true);
  static final RegExp _prefix =
      RegExp(r'(?:^|[^\p{L}\p{N}_])([A-Za-z]{1,2})$', unicode: true);
  static final RegExp _indent = RegExp(r'^[ \t]*');

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldV, TextEditingValue newV) {
    // لا نتدخل أثناء الإدخال المركب (العربية وغيرها)
    if (newV.composing.isValid && !newV.composing.isCollapsed) return newV;
    final os = oldV.selection, ns = newV.selection;
    if (!os.isValid || !os.isCollapsed || !ns.isValid || !ns.isCollapsed) {
      return newV;
    }
    final o = oldV.text, n = newV.text, pos = os.baseOffset;
    if (pos < 0 || pos > o.length) return newV;

    // إدخال حرف واحد عند المؤشر
    if (n.length == o.length + 1 &&
        ns.baseOffset == pos + 1 &&
        n.startsWith(o.substring(0, pos)) &&
        n.endsWith(o.substring(pos))) {
      final ch = n[pos];
      if (ch == '\n') return _enter(o, pos);
      if (_closers.contains(ch)) {
        // تجاوز قوس الإغلاق الموجود بدل إضافة قوس جديد
        if (pos < o.length && o[pos] == ch) return _skip(o, pos);
        return newV;
      }
      if (ch == '"' || ch == "'") return _quote(newV, o, pos, ch);
      final close = _pairs[ch];
      if (close != null) {
        if (pos < o.length && o[pos] == close) return newV;
        return _make(
            o.substring(0, pos) + ch + close + o.substring(pos), pos + 1);
      }
      return newV;
    }

    // حذف حرف واحد قبل المؤشر (Backspace) داخل زوج فارغ
    if (n.length == o.length - 1 &&
        pos >= 1 &&
        pos < o.length &&
        ns.baseOffset == pos - 1 &&
        n == o.substring(0, pos - 1) + o.substring(pos)) {
      final del = o[pos - 1];
      final close = _pairs[del];
      if (close != null && o[pos] == close) {
        final isQuote = del == '"' || del == "'";
        if (isQuote && _count(_lineBefore(o, pos - 1), del).isOdd) return newV;
        return _make(o.substring(0, pos - 1) + o.substring(pos + 1), pos - 1);
      }
    }
    return newV;
  }

  static TextEditingValue _make(String text, int caret) => TextEditingValue(
      text: text, selection: TextSelection.collapsed(offset: caret));

  static TextEditingValue _skip(String o, int pos) => _make(o, pos + 1);

  static String _lineBefore(String t, int pos) {
    final s = pos == 0 ? 0 : t.lastIndexOf('\n', pos - 1) + 1;
    return t.substring(s, pos);
  }

  static int _count(String s, String ch) {
    var c = 0;
    for (var i = 0; i < s.length; i++) {
      if (s[i] == ch) c++;
    }
    return c;
  }

  // Enter: نحافظ على مسافة السطر السابق، ونزيد 4 مسافات بعد ":" أو "{" أو "(" أو "["
  static TextEditingValue _enter(String o, int pos) {
    final before = _lineBefore(o, pos);
    final indent = _indent.firstMatch(before)![0]!;
    final code = before.trimRight();
    final trimmed = code.trimLeft();
    final isComment = trimmed.startsWith('#') || trimmed.startsWith('//');
    final more = !isComment &&
        (code.endsWith(':') ||
            code.endsWith('{') ||
            code.endsWith('(') ||
            code.endsWith('['));
    final extra = more ? '    ' : '';
    final ins = '\n$indent$extra';
    return _make(o.substring(0, pos) + ins + o.substring(pos), pos + ins.length);
  }

  static bool _isStrPrefix(String before) {
    final m = _prefix.firstMatch(before);
    return m != null && _strPrefixes.contains(m[1]!.toLowerCase());
  }

  static TextEditingValue _quote(
      TextEditingValue newV, String o, int pos, String q) {
    final before = _lineBefore(o, pos);
    final inside = _count(before, q).isOdd; // نحن داخل نص مفتوح
    final next = pos < o.length ? o[pos] : '';
    final prev = pos > 0 ? o[pos - 1] : '';
    if (next == q && inside) return _skip(o, pos);
    if (next == q || inside || prev == q) return newV;
    if (_word.hasMatch(prev) && !_isStrPrefix(before)) return newV;
    return _make(o.substring(0, pos) + q + q + o.substring(pos), pos + 1);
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
  static const int _maxHits = 3000;

  final CodeController _code = CodeController('');
  final FocusNode _focus = FocusNode();
  final UndoHistoryController _undo = UndoHistoryController();
  final ScrollController _scroll = ScrollController();
  final ScrollController _hScroll = ScrollController(); // أسطر طويلة بدون التفاف
  final GlobalKey _fieldKey = GlobalKey();
  final GlobalKey _viewKey = GlobalKey();
  final TextEditingController _searchCtl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ValueNotifier<bool> _dirtyN = ValueNotifier<bool>(false);

  bool _loading = true;
  bool _saving = false;
  bool _nonEditable = false;
  bool _changed = false; // تغيّر شيء في المشروع (لتحديث قائمة الملفات عند الرجوع)
  String? _nonEditableReason;
  Uint8List? _previewImageBytes;
  String _originalText = '';
  String? _error;
  bool _loadFailed = false;
  String _lastSeenText = '';

  // البحث داخل المحرر (بحث فقط)
  bool _searching = false;
  List<TextRange> _hits = const <TextRange>[];
  int _hit = -1;

  // ترقيم الأسطر (يُعاد بناؤه فقط عند تغيّر عدد الأسطر)
  int _lineCount = 1;
  String _gutterText = '1';
  double _textWidth = 0;

  Timer? _searchTimer;
  Timer? _draftTimer;
  Timer? _metricsTimer;

  String get _fileName => widget.entry.path.split('/').last;
  String get _ext {
    final i = _fileName.lastIndexOf('.');
    return i <= 0 ? '' : _fileName.substring(i + 1).toLowerCase();
  }

  String get _draftKey =>
      'draft:${widget.repo.owner}/${widget.repo.name}:${widget.entry.path}';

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
    _code.setLang(_ext);
    _code.addListener(_onChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _draftTimer?.cancel();
    _metricsTimer?.cancel();
    _code.removeListener(_onChanged);
    _code.dispose();
    _focus.dispose();
    _undo.dispose();
    _scroll.dispose();
    _hScroll.dispose();
    _searchCtl.dispose();
    _searchFocus.dispose();
    _dirtyN.dispose();
    super.dispose();
  }

  void _onChanged() {
    final t = _code.text;
    if (t == _lastSeenText) return; // تغيير في المؤشر/التحديد أو التظليل فقط
    _lastSeenText = t;
    final d = !widget.readOnly && !_nonEditable && _code.text != _originalText;
    if (d != _dirtyN.value) _dirtyN.value = d;
    _metricsTimer?.cancel();
    _metricsTimer = Timer(const Duration(milliseconds: 90), () {
      if (mounted) _recomputeMetrics();
    });
    if (!widget.readOnly) {
      _draftTimer?.cancel();
      _draftTimer = Timer(const Duration(seconds: 2), _saveDraft);
    }
    if (_searching && _searchCtl.text.isNotEmpty) _scheduleSearch(jump: false);
  }

  void _saveDraft() {
    if (!mounted) return;
    if (_dirtyN.value && _code.text.length < 250000) {
      unawaited(LocalCache.write(_draftKey, _code.text, maxBytes: 300 * 1024));
    } else if (!_dirtyN.value) {
      unawaited(LocalCache.write(_draftKey, null));
    }
  }

  // عدد الأسطر + عرض أطول سطر (الحقل بعرض أطول سطر فلا يلتفّ أي سطر)
  void _recomputeMetrics() {
    final text = _code.text;
    var lines = 1;
    var bestStart = 0, bestLen = 0, start = 0;
    final n = text.length;
    for (var i = 0; i <= n; i++) {
      if (i == n || text.codeUnitAt(i) == 10) {
        final len = i - start;
        if (len > bestLen) {
          bestLen = len;
          bestStart = start;
        }
        start = i + 1;
        if (i < n) lines++;
      }
    }
    var width = 0.0;
    if (bestLen > 0) {
      if (bestLen > 4000) {
        width = bestLen * 8.4; // تقدير سريع للأسطر الضخمة جداً
      } else {
        final tp = TextPainter(
          text: TextSpan(
              text: text.substring(bestStart, bestStart + bestLen), style: mono),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();
        width = tp.width;
        tp.dispose();
      }
    }
    var gutter = _gutterText;
    if (lines != _lineCount) {
      final sb = StringBuffer();
      for (var i = 1; i <= lines; i++) {
        if (i > 1) sb.write('\n');
        sb.write(i);
      }
      gutter = sb.toString();
    }
    setState(() {
      _lineCount = lines;
      _gutterText = gutter;
      _textWidth = width;
    });
  }

  Future<void> _on401() async {
    if (mounted) Navigator.pop(context, _changed);
    await widget.onUnauthorized();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _loadFailed = false;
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
      _code.value = TextEditingValue(
        text: decoded,
        selection: const TextSelection.collapsed(offset: 0),
      );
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
            _code.value = TextEditingValue(
              text: draft,
              selection: TextSelection.collapsed(offset: draft.length),
            );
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
        _loadFailed = true;
        _error = e.toString();
      });
    }
  }

  Future<void> _save() async {
    if (!_dirtyN.value || _saving) return;
    _focus.unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final text = _code.text;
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
      _dirtyN.value = _code.text != _originalText;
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

  // ───── التمرير إلى موضع (منتصف المساحة الظاهرة) ─────
  EditableTextState? _findEditable() {
    EditableTextState? found;
    void visit(Element el) {
      if (found != null) return;
      if (el is StatefulElement && el.state is EditableTextState) {
        found = el.state as EditableTextState;
        return;
      }
      el.visitChildren(visit);
    }

    final ctx = _fieldKey.currentContext;
    if (ctx is Element) visit(ctx);
    return found;
  }

  void _scrollToOffset(int offset) {
    try {
      final editable = _findEditable();
      final view = _viewKey.currentContext?.findRenderObject();
      if (editable == null || view is! RenderBox || !_scroll.hasClients) return;
      final render = editable.renderEditable;
      if (!render.hasSize) return;
      final caret = render.getLocalRectForCaret(TextPosition(offset: offset));
      final caretY = render.localToGlobal(caret.center).dy;
      final centerY = view.localToGlobal(Offset(0, view.size.height / 2)).dy;
      final pos = _scroll.position;
      final target = (pos.pixels + caretY - centerY)
          .clamp(pos.minScrollExtent, pos.maxScrollExtent)
          .toDouble();
      unawaited(_scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      ));
      if (_hScroll.hasClients) {
        final hp = _hScroll.position;
        final targetX = (caret.center.dx - hp.viewportDimension / 2)
            .clamp(hp.minScrollExtent, hp.maxScrollExtent)
            .toDouble();
        unawaited(_hScroll.animateTo(
          targetX,
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
        ));
      }
    } catch (_) {
      // التمرير تحسين فقط
    }
  }

  // ───── البحث داخل المحرر (بحث فقط) ─────
  void _toggleSearch() {
    if (_searching) {
      _closeSearch();
      return;
    }
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
    if (_searchCtl.text.isNotEmpty) _runSearch(jump: false);
  }

  void _closeSearch() {
    _searchTimer?.cancel();
    _searchFocus.unfocus();
    _code.setMatches(const <TextRange>[], -1);
    setState(() {
      _searching = false;
      _hits = const <TextRange>[];
      _hit = -1;
    });
  }

  void _scheduleSearch({required bool jump}) {
    _searchTimer?.cancel();
    _searchTimer = Timer(Duration(milliseconds: jump ? 150 : 250), () {
      if (mounted) _runSearch(jump: jump);
    });
  }

  void _runSearch({required bool jump}) {
    final q = _searchCtl.text;
    if (!_searching || q.isEmpty) {
      _code.setMatches(const <TextRange>[], -1);
      setState(() {
        _hits = const <TextRange>[];
        _hit = -1;
      });
      return;
    }
    final hits = <TextRange>[];
    try {
      final re = RegExp(RegExp.escape(q), caseSensitive: false);
      for (final m in re.allMatches(_code.text)) {
        hits.add(TextRange(start: m.start, end: m.end));
        if (hits.length >= _maxHits) break;
      }
    } catch (_) {}
    var idx = -1;
    if (hits.isNotEmpty) {
      final caret = _code.selection.isValid ? _code.selection.start : 0;
      idx = hits.indexWhere((h) => h.start >= caret);
      if (idx < 0) idx = 0;
    }
    setState(() {
      _hits = hits;
      _hit = idx;
    });
    _code.setMatches(hits, idx);
    if (jump) _selectHit(idx);
  }

  void _selectHit(int i) {
    if (i < 0 || i >= _hits.length) return;
    final h = _hits[i];
    _code.selection = TextSelection(baseOffset: h.start, extentOffset: h.end);
    _scrollToOffset(h.start);
  }

  void _stepHit(int delta) {
    final n = _hits.length;
    if (n == 0) return;
    final base = _hit < 0 ? (delta > 0 ? -1 : 0) : _hit;
    final next = (base + delta + n) % n;
    setState(() => _hit = next);
    _code.setMatches(_hits, next);
    _selectHit(next);
  }

  // ───── الواجهة ─────
  Widget _iconBtn(IconData icon, String tip, bool enabled, VoidCallback onTap,
          {Color? color}) =>
      IconButton(
        tooltip: tip,
        color: color ?? C.text,
        disabledColor: C.dim.withValues(alpha: .45),
        onPressed: enabled ? onTap : null,
        icon: Icon(icon, textDirection: TextDirection.ltr),
      );

  Widget _searchBar() {
    final total = _hits.length;
    final hasQuery = _searchCtl.text.isNotEmpty;
    final counter = !hasQuery
        ? ''
        : total == 0
            ? '0/0'
            : '${_hit + 1}/$total${total >= _maxHits ? '+' : ''}';
    final enabled = total > 0;
    return Container(
      height: 48,
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      padding: const EdgeInsets.only(right: 12, left: 2),
      decoration: boxDeco(C.surface),
      child: Row(children: <Widget>[
        Expanded(
          child: TextField(
            contextMenuBuilder: arContextMenu,
            controller: _searchCtl,
            focusNode: _searchFocus,
            onChanged: (_) => _scheduleSearch(jump: true),
            onEditingComplete: () => _stepHit(1),
            textInputAction: TextInputAction.search,
            autocorrect: false,
            enableSuggestions: false,
            cursorColor: C.accent,
            style: const TextStyle(fontSize: 15),
            decoration: const InputDecoration.collapsed(
              hintText: 'ابحث في الملف',
              hintStyle: TextStyle(color: C.dim),
            ),
          ),
        ),
        SizedBox(
          width: 58,
          child: Text(
            counter,
            textAlign: TextAlign.center,
            textDirection: TextDirection.ltr,
            style: TextStyle(
                fontSize: 13, color: hasQuery && total == 0 ? C.error : C.muted),
          ),
        ),
        _iconBtn(Icons.keyboard_arrow_up_rounded, 'السابق', enabled,
            () => _stepHit(-1)),
        _iconBtn(Icons.keyboard_arrow_down_rounded, 'التالي', enabled,
            () => _stepHit(1)),
        _iconBtn(Icons.close_rounded, 'إغلاق البحث', true, _closeSearch),
      ]),
    );
  }

  Widget _editor() => Container(
        margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        decoration: boxDeco(C.surface),
        clipBehavior: Clip.antiAlias,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _focus.requestFocus(),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: SingleChildScrollView(
              key: _viewKey,
              controller: _scroll,
              padding: const EdgeInsets.all(14),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                Text(
                  _gutterText,
                  textAlign: TextAlign.right,
                  style: mono.copyWith(color: C.dim),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final need = _textWidth + 48;
                      final width = need > box.maxWidth ? need : box.maxWidth;
                      return SingleChildScrollView(
                        controller: _hScroll,
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: width,
                          child: TextField(
                            key: _fieldKey,
                            contextMenuBuilder: arContextMenu,
                            controller: _code,
                            focusNode: _focus,
                            undoController: _undo,
                            readOnly: widget.readOnly || _saving,
                            inputFormatters: _codeExts.contains(_ext)
                                ? const <TextInputFormatter>[CodeEditFormatter()]
                                : const <TextInputFormatter>[],
                            maxLines: null,
                            keyboardType: TextInputType.multiline,
                            autocorrect: false,
                            enableSuggestions: false,
                            cursorColor: C.accent,
                            onTapOutside: (_) {},
                            style: mono,
                            decoration:
                                const InputDecoration.collapsed(hintText: null),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ]),
            ),
          ),
        ),
      );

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
    final canEdit = !_loading && !_nonEditable && !_loadFailed;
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
                  if (canEdit)
                    _iconBtn(Icons.search_rounded, 'بحث', true, _toggleSearch,
                        color: _searching ? C.accent : C.text),
                  if (canEdit && !widget.readOnly)
                    ValueListenableBuilder<UndoHistoryValue>(
                      valueListenable: _undo,
                      builder: (_, v, __) => Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          _iconBtn(Icons.redo, 'إعادة', v.canRedo && !_saving,
                              _undo.redo),
                          _iconBtn(Icons.undo, 'تراجع', v.canUndo && !_saving,
                              _undo.undo),
                        ],
                      ),
                    ),
                ],
              ),
              const ConnectionBanner(),
              if (canEdit && _searching) _searchBar(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: Column(children: <Widget>[
                    ErrorBanner(message: _error!),
                    const SizedBox(height: 8),
                    OButton(
                      label: 'إعادة المحاولة',
                      icon: Icons.refresh_rounded,
                      height: 40,
                      onPressed: _loadFailed ? _load : _save,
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
                        : (_loadFailed ? const SizedBox.shrink() : _editor()),
              ),
              if (!_loading && !_nonEditable && !widget.readOnly)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _dirtyN,
                    builder: (_, dirty, __) => PButton(
                      label: _saving ? 'جارٍ الحفظ...' : 'حفظ',
                      icon: Icons.save_outlined,
                      onPressed: (dirty && !_saving) ? _save : null,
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
