import 'package:material_ui/material_ui.dart';

import 'build_tab.dart';
import 'config.dart';
import 'files_tab.dart';
import 'github_service.dart';
import 'theme.dart';

// ───────── شاشة المشروع بتبويبين (الملفات | البناء) أو وضع بناء فقط ─────────
class ProjectScreen extends StatefulWidget {
  const ProjectScreen({
    super.key,
    required this.token,
    required this.repo,
    this.buildOnly = false,
    this.initialCommitSha,
    this.hasUploadedWorkflow,
    this.uploadedCount,
    this.skippedLarge = const <String>[],
    required this.onUnauthorized,
  });

  final String token;
  final GithubRepo repo;
  final bool buildOnly;
  final String? initialCommitSha;
  final bool? hasUploadedWorkflow;
  final int? uploadedCount;
  final List<String> skippedLarge;
  final Future<void> Function() onUnauthorized;

  @override
  State<ProjectScreen> createState() => _ProjectScreenState();
}

class _ProjectScreenState extends State<ProjectScreen> {
  final GlobalKey<BuildTabState> _buildTabKey = GlobalKey<BuildTabState>();
  late int _tabIndex;

  @override
  void initState() {
    super.initState();
    _tabIndex = widget.buildOnly ? 1 : 0;
  }

  void _onZipUploaded(UploadResult result) {
    setState(() => _tabIndex = 1);
    _buildTabKey.currentState?.trackNewCommit(
      result.commitSha,
      hasUploadedWorkflow: result.hasUploadedWorkflow,
      uploadedCount: result.uploadedCount,
      skippedLarge: result.skippedLarge,
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = displayName(widget.repo.name);
    final buildVisible = widget.buildOnly || _tabIndex == 1;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Header(
              title: title,
              back: true,
              ltrTitle: true,
            ),
            const ConnectionBanner(),
            if (!widget.buildOnly)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                child: ProjectTabSwitcher(
                  index: _tabIndex,
                  onChanged: (i) => setState(() => _tabIndex = i),
                ),
              ),
            Expanded(
              child: widget.buildOnly
                  ? BuildTab(
                      key: _buildTabKey,
                      token: widget.token,
                      repo: widget.repo,
                      isVisible: true,
                      initialCommitSha: widget.initialCommitSha,
                      hasUploadedWorkflow: widget.hasUploadedWorkflow,
                      uploadedCount: widget.uploadedCount,
                      skippedLarge: widget.skippedLarge,
                      onUnauthorized: widget.onUnauthorized,
                    )
                  : IndexedStack(
                      index: _tabIndex,
                      children: <Widget>[
                        FilesTab(
                          token: widget.token,
                          repo: widget.repo,
                          onUnauthorized: widget.onUnauthorized,
                          onZipUploaded: _onZipUploaded,
                          active: _tabIndex == 0,
                        ),
                        BuildTab(
                          key: _buildTabKey,
                          token: widget.token,
                          repo: widget.repo,
                          isVisible: buildVisible,
                          initialCommitSha: widget.initialCommitSha,
                          hasUploadedWorkflow: widget.hasUploadedWorkflow,
                          uploadedCount: widget.uploadedCount,
                          skippedLarge: widget.skippedLarge,
                          onUnauthorized: widget.onUnauthorized,
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
