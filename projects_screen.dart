import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'config.dart';
import 'github_service.dart';
import 'project_screen.dart';
import 'theme.dart';

// ───────── شاشة مشاريعي ─────────
class ProjectsScreen extends StatefulWidget {
  const ProjectsScreen({
    super.key,
    required this.token,
    required this.onUnauthorized,
  });

  final String token;
  final Future<void> Function() onUnauthorized;

  @override
  State<ProjectsScreen> createState() => _ProjectsScreenState();
}

class _ProjectsScreenState extends State<ProjectsScreen> {
  final _searchCtrl = TextEditingController();
  final _filter = const ProjectsFilter();

  List<GithubRepo> _allRepos = const <GithubRepo>[];
  ProjectsFilterMode _mode = ProjectsFilterMode.all;
  bool _loading = true;
  String? _error;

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
    if (mounted) unawaited(_load(silent: true));
  }

  Future<void> _init() async {
    final savedMode = await NativeBridge.getProjectsFilter();
    if (mounted) setState(() => _mode = savedMode);
    // عرض فوري من التخزين المحلي ثم تحديث في الخلفية
    final cached = await LocalCache.read('repos');
    if (cached is List && mounted) {
      final list = cached
          .whereType<Map<String, dynamic>>()
          .map(GithubRepo.fromJson)
          .toList();
      if (list.isNotEmpty) {
        setState(() {
          _allRepos = list;
          _loading = false;
        });
      }
    }
    await _load(silent: _allRepos.isNotEmpty);
  }

  Future<void> _load({bool silent = false}) async {
    if (_allRepos.isEmpty) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final list = await GithubService.instance.listAllUserRepos(widget.token);
      if (!mounted) return;
      setState(() {
        _allRepos = list;
        _loading = false;
        _error = null;
      });
      unawaited(LocalCache.write(
        'repos',
        list.map((r) => r.toJson()).toList(),
      ));
    } on UnauthorizedException {
      if (mounted) Navigator.pop(context);
      await widget.onUnauthorized();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        // عند وجود قائمة محفوظة نكتفي بشريط الاتصال بدل رسالة خطأ
        if (_allRepos.isEmpty) _error = e.toString();
      });
    }
  }

  Future<void> _setMode(ProjectsFilterMode next) async {
    if (_mode == next) return;
    setState(() => _mode = next);
    await NativeBridge.saveProjectsFilter(next);
  }

  @override
  Widget build(BuildContext context) {
    final visible = _filter.apply(
      _allRepos,
      mode: _mode,
      query: _searchCtrl.text,
    );

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Header(
              title: 'مشاريعي',
              back: true,
              actions: <Widget>[
                PopupMenuButton<ProjectsFilterMode>(
                  tooltip: 'تصفية المشاريع',
                  color: C.surface,
                  icon: const Icon(Icons.filter_list_rounded, color: C.text),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: const BorderSide(color: C.borderHi),
                  ),
                  onSelected: _setMode,
                  itemBuilder: (_) => <PopupMenuEntry<ProjectsFilterMode>>[
                    PopupMenuItem<ProjectsFilterMode>(
                      value: ProjectsFilterMode.all,
                      child: Row(children: <Widget>[
                        Icon(
                          _mode == ProjectsFilterMode.all
                              ? Icons.check_circle_rounded
                              : Icons.radio_button_unchecked_rounded,
                          size: 18,
                          color: _mode == ProjectsFilterMode.all
                              ? C.accent
                              : C.muted,
                        ),
                        const SizedBox(width: 10),
                        const Text('كل المشاريع',
                            style: TextStyle(fontSize: 14)),
                      ]),
                    ),
                    PopupMenuItem<ProjectsFilterMode>(
                      value: ProjectsFilterMode.appOnly,
                      child: Row(children: <Widget>[
                        Icon(
                          _mode == ProjectsFilterMode.appOnly
                              ? Icons.check_circle_rounded
                              : Icons.radio_button_unchecked_rounded,
                          size: 18,
                          color: _mode == ProjectsFilterMode.appOnly
                              ? C.accent
                              : C.muted,
                        ),
                        const SizedBox(width: 10),
                        const Text('المرفوعة عبر التطبيق فقط',
                            style: TextStyle(fontSize: 14)),
                      ]),
                    ),
                  ],
                ),
              ],
            ),
            const ConnectionBanner(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: TextField(
                controller: _searchCtrl,
                contextMenuBuilder: arContextMenu,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'ابحث باسم المشروع...',
                  hintStyle: const TextStyle(color: C.dim, fontSize: 14),
                  prefixIcon: const Icon(Icons.search_rounded, color: C.muted),
                  suffixIcon: _searchCtrl.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.close_rounded,
                              color: C.muted, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() {});
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: C.surface,
                  border: ob,
                  enabledBorder: ob,
                  focusedBorder: obFocus,
                  contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 12),
                ),
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(
                      child: CircularProgressIndicator(
                          strokeWidth: 2.4, color: C.accent),
                    )
                  : _error != null
                      ? Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              ErrorBanner(message: _error!),
                              const SizedBox(height: 14),
                              OButton(
                                label: 'تحديث',
                                icon: Icons.refresh_rounded,
                                height: 44,
                                onPressed: () => _load(),
                              ),
                            ],
                          ),
                        )
                      : RefreshIndicator(
                          color: C.accent,
                          backgroundColor: C.surface,
                          onRefresh: () => _load(),
                          child: visible.isEmpty
                              ? ListView(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  children: <Widget>[
                                    const SizedBox(height: 80),
                                    const Icon(Icons.folder_off_outlined,
                                        color: C.dim, size: 46),
                                    const SizedBox(height: 12),
                                    Text(
                                      _mode == ProjectsFilterMode.appOnly
                                          ? 'لا توجد مشاريع مرفوعة عبر التطبيق'
                                          : 'لا توجد مشاريع مطابقة',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                          fontSize: 15, color: C.muted),
                                    ),
                                  ],
                                )
                              : ListView.separated(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 6, 16, 20),
                                  itemCount: visible.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 10),
                                  itemBuilder: (_, i) {
                                    final repo = visible[i];
                                    final shown = displayName(repo.name);
                                    final updated =
                                        formatRelativeTime(repo.updatedAt);
                                    return Material(
                                      color: Colors.transparent,
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(14),
                                        onTap: () => Navigator.push<void>(
                                          context,
                                          smooth(ProjectScreen(
                                            token: widget.token,
                                            repo: repo,
                                            buildOnly: false,
                                            onUnauthorized: () async {
                                              if (mounted) {
                                                Navigator.pop(context);
                                              }
                                              await widget.onUnauthorized();
                                            },
                                          )),
                                        ),
                                        child: Container(
                                          padding: const EdgeInsets.all(14),
                                          decoration: boxDeco(C.surface,
                                              raised: true),
                                          child: Row(children: <Widget>[
                                            Container(
                                              width: 40,
                                              height: 40,
                                              decoration: boxDeco(C.bg),
                                              child: Icon(
                                                repo.isPrivate
                                                    ? Icons.lock_outline_rounded
                                                    : Icons.public_rounded,
                                                color: C.accent,
                                                size: 20,
                                              ),
                                            ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: <Widget>[
                                                  Text(
                                                    shown,
                                                    textDirection:
                                                        TextDirection.ltr,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      fontSize: 15.5,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 4),
                                                  Row(children: <Widget>[
                                                    Text(
                                                      'الفرع: ${repo.defaultBranch}',
                                                      style: const TextStyle(
                                                        fontSize: 12,
                                                        color: C.muted,
                                                      ),
                                                    ),
                                                    if (updated.isNotEmpty) ...<Widget>[
                                                      const Text(' • ',
                                                          style: TextStyle(
                                                              color: C.dim)),
                                                      Text(
                                                        updated,
                                                        style: const TextStyle(
                                                          fontSize: 12,
                                                          color: C.dim,
                                                        ),
                                                      ),
                                                    ],
                                                  ]),
                                                ],
                                              ),
                                            ),
                                            const Icon(
                                              Icons.chevron_left_rounded,
                                              color: C.muted,
                                            ),
                                          ]),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
            ),
          ],
        ),
      ),
    );
  }
}
