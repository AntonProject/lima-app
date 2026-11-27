import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lima/core/i18n/app_i18n.dart';
import 'package:lima/core/models/models.dart';
import 'package:lima/core/theme/app_theme.dart';
import 'package:lima/core/utils/swallowed.dart';
import 'package:open_filex/open_filex.dart';
import 'package:pdfx/pdfx.dart';
import 'package:share_plus/share_plus.dart';
import '../providers/material_viewer_provider.dart';
import '../presentation/view_models/material_viewer_view_model.dart';
import 'package:video_player/video_player.dart';
import 'package:webview_flutter/webview_flutter.dart';

// ── File type helpers ──────────────────────────────────────────────────────

enum _MediaType { image, video, pdf, document }

_MediaType _mediaTypeOf(String url, String? fileType, String? fileName) {
  final ft = (fileType ?? '').toLowerCase().trim();
  if ({'image', 'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp'}.contains(ft)) {
    return _MediaType.image;
  }
  if (ft == 'video' ||
      ft.startsWith('video/') ||
      ft.contains('видео') ||
      {'mp4', 'mov', 'avi', 'mkv', 'webm', 'm4v'}.contains(ft)) {
    return _MediaType.video;
  }
  if (ft == 'pdf') return _MediaType.pdf;

  // Fall back to file_name extension
  final nameExt = (fileName ?? '').split('.').last.toLowerCase();
  if ({'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp'}.contains(nameExt)) {
    return _MediaType.image;
  }
  if ({'mp4', 'mov', 'avi', 'mkv', 'webm', 'm4v'}.contains(nameExt)) {
    return _MediaType.video;
  }
  if (nameExt == 'pdf') return _MediaType.pdf;

  // Fall back to URL extension (usually no extension for uid-based URLs)
  final ext = Uri.tryParse(url)?.path.split('.').last.toLowerCase() ?? '';
  if ({'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp'}.contains(ext)) {
    return _MediaType.image;
  }
  if ({'mp4', 'mov', 'avi', 'mkv', 'webm', 'm4v'}.contains(ext)) {
    return _MediaType.video;
  }
  if (ext == 'pdf') return _MediaType.pdf;
  return _MediaType.document;
}

IconData _iconOf(_MediaType t) {
  switch (t) {
    case _MediaType.image:
      return Icons.image_rounded;
    case _MediaType.video:
      return Icons.play_circle_rounded;
    case _MediaType.pdf:
      return Icons.picture_as_pdf_rounded;
    case _MediaType.document:
      return Icons.description_rounded;
  }
}

// ── Screen ─────────────────────────────────────────────────────────────────

class MaterialViewerScreen extends ConsumerStatefulWidget {
  final int drugId;
  final int initialIndex;
  final bool reportViewedDocuments;

  const MaterialViewerScreen({
    super.key,
    required this.drugId,
    this.initialIndex = 0,
    this.reportViewedDocuments = false,
  });

  @override
  ConsumerState<MaterialViewerScreen> createState() =>
      _MaterialViewerScreenState();
}

class _MaterialViewerScreenState extends ConsumerState<MaterialViewerScreen> {
  final _pageController = PageController();
  final _videoControllers = <int, VideoPlayerController>{};
  final _pdfControllers = <int, PdfControllerPinch>{};
  final _documentControllers = <int, WebViewController>{};
  // One silent re-download per material before the error is shown: a stale
  // or broken local copy is the usual reason a file does not open.
  final Set<int> _autoRetried = {};
  bool _initialPageApplied = false;
  bool _isExporting = false;
  final Map<int, int> _videoRetryAttempts = {};
  final Set<int> _viewedDocumentIds = {};

  void _markDocumentViewed(int index) {
    if (!widget.reportViewedDocuments ||
        index < 0 ||
        index >= _viewState.materials.length) {
      return;
    }
    final material = _viewState.materials[index];
    final id = material.documentId ?? material.id;
    if (id > 0) _viewedDocumentIds.add(id);
  }

  void _close() {
    if (widget.reportViewedDocuments) {
      context.pop(_viewedDocumentIds.toList(growable: false));
    } else {
      context.pop();
    }
  }

  MaterialViewerKey get _providerKey =>
      (drugId: widget.drugId, initialIndex: widget.initialIndex);

  MaterialViewerViewModel get _viewModel =>
      ref.read(materialViewerViewModelProvider(_providerKey).notifier);

  MaterialViewerViewState get _viewState =>
      ref.read(materialViewerViewModelProvider(_providerKey));

  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    _pageController.dispose();
    for (final c in _videoControllers.values) {
      c.dispose();
    }
    for (final c in _pdfControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  _MediaType _typeAt(int index) {
    final m = _viewState.materials[index];
    return _mediaTypeOf(m.url, m.fileType, m.fileName);
  }

  String _cacheKey(String purpose, int index, {int attempt = 0}) {
    final material = _viewState.materials[index];
    final identity = '${material.documentId ?? material.id}:${material.url}';
    var hash = 0x811c9dc5;
    for (final unit in identity.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    final documentId = material.documentId ?? material.id;
    return 'lima_${purpose}_${widget.drugId}_${documentId}_${hash.toRadixString(16)}_r$attempt';
  }

  final Set<int> _preparing = {};

  Future<void> _prepare(int index) async {
    if (index >= _viewState.materials.length || !_preparing.add(index)) return;
    try {
      await _prepareOnce(index);
    } finally {
      _preparing.remove(index);
    }
  }

  Future<void> _prepareOnce(int index) async {
    final type = _typeAt(index);

    switch (type) {
      case _MediaType.image:
        await _downloadToLocal(index);
      case _MediaType.video:
        await _initVideo(index);
      case _MediaType.pdf:
        await _initPdf(index);
      case _MediaType.document:
        // iOS renders Office and iWork files in a web view; Android has no
        // built-in renderer, so there the file opens in an installed app.
        if (Platform.isIOS) await _initDocument(index);
    }
  }

  /// Re-downloads once and tries again; shows the error on a second failure.
  Future<void> _retryOnceOrFail(
    int index,
    Future<void> Function() again,
  ) async {
    if (!mounted) return;
    if (_autoRetried.add(index)) {
      _viewModel.discardLocal(index);
      await again();
      return;
    }
    _viewModel.markFailed(index);
  }

  Future<void> _initPdf(int index) async {
    if (_pdfControllers.containsKey(index)) return;
    final savePath = await _viewModel.ensureLocal(
      index,
      cacheName: _cacheKey(
        'pdf',
        index,
        attempt: _autoRetried.contains(index) ? 1 : 0,
      ),
    );
    if (savePath == null || !mounted) return;
    try {
      final document = await PdfDocument.openFile(savePath);
      if (!mounted) {
        await document.close();
        return;
      }
      _markDocumentViewed(index);
      setState(() {
        _pdfControllers[index] = PdfControllerPinch(
          document: Future.value(document),
        );
      });
    } catch (error) {
      logSwallowed(error, 'MaterialViewerScreen.initPdf');
      await _retryOnceOrFail(index, () => _initPdf(index));
    }
  }

  Future<void> _initDocument(int index) async {
    if (_documentControllers.containsKey(index)) return;
    final savePath = await _viewModel.ensureLocal(
      index,
      cacheName: _cacheKey('doc', index),
    );
    if (savePath == null || !mounted) return;
    try {
      final controller = WebViewController()
        ..setBackgroundColor(const Color(0xFF0B0E17));
      await controller.loadFile(savePath);
      if (!mounted) return;
      _markDocumentViewed(index);
      setState(() => _documentControllers[index] = controller);
    } catch (error) {
      logSwallowed(error, 'MaterialViewerScreen.initDocument');
      await _retryOnceOrFail(index, () => _initDocument(index));
    }
  }

  Future<void> _downloadToLocal(int index) async {
    final path = await _viewModel.ensureLocal(
      index,
      cacheName: _cacheKey('img', index),
    );
    if (path != null) _markDocumentViewed(index);
  }

  Future<void> _initVideo(int index) async {
    if (_videoControllers.containsKey(index)) return;
    final savePath = await _viewModel.ensureLocal(
      index,
      cacheName: _cacheKey(
        'vid',
        index,
        attempt: _videoRetryAttempts[index] ?? 0,
      ),
    );
    if (savePath == null) return;

    final controller = VideoPlayerController.file(File(savePath));
    try {
      await controller.initialize();
      _markDocumentViewed(index);
      if (!mounted) {
        controller.dispose();
        return;
      }
      setState(() => _videoControllers[index] = controller);
    } catch (error) {
      logSwallowed(error, 'MaterialViewerScreen.initVideo');
      controller.dispose();
      _videoRetryAttempts.update(
        index,
        (attempt) => attempt + 1,
        ifAbsent: () => 1,
      );
      await _retryOnceOrFail(index, () => _initVideo(index));
    }
  }

  Future<void> _saveToFiles(int index) async {
    if (index >= _viewState.materials.length || _isExporting) return;
    setState(() => _isExporting = true);
    try {
      final material = _viewState.materials[index];
      final fileName = _exportFileName(material, index);
      final savePath =
          _viewState.localPaths[index] ??
          await _viewModel.ensureLocal(
            index,
            cacheName: _cacheKey('download', index),
          );
      if (savePath == null || !(await File(savePath).exists())) {
        throw StateError('Material file was not downloaded');
      }

      final exportedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Сохранить файл',
        fileName: fileName,
        bytes: await File(savePath).readAsBytes(),
      );
      if (exportedPath != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.t('exportFileSaved', args: {'path': exportedPath}),
            ),
          ),
        );
      }
    } catch (error) {
      logSwallowed(error, 'MaterialViewerScreen.saveToFiles');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.l10n.t('failedToLoad'))));
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  String _exportFileName(DrugMaterial material, int index) {
    final source = (material.fileName?.trim().isNotEmpty ?? false)
        ? material.fileName!
        : (material.title.isEmpty ? 'file_$index' : material.title);
    final safe = source.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_');
    if (RegExp(r'\.[a-zA-Z0-9]{1,8}$').hasMatch(safe)) return safe;
    return switch (_typeAt(index)) {
      _MediaType.image => '$safe.jpg',
      _MediaType.video => '$safe.mp4',
      _MediaType.pdf => '$safe.pdf',
      _MediaType.document => safe,
    };
  }

  Future<void> _shareExternal(String savePath, DrugMaterial material) {
    return Share.shareXFiles(
      [XFile(savePath)],
      text: material.title,
      subject: material.title,
    );
  }

  Future<void> _previewExternal(int index) async {
    if (index >= _viewState.materials.length) return;
    final material = _viewState.materials[index];
    final savePath =
        _viewState.localPaths[index] ??
        await _viewModel.ensureLocal(
          index,
          cacheName: _cacheKey('preview', index),
        );
    if (savePath == null) return;
    _markDocumentViewed(index);

    try {
      final result = await OpenFilex.open(savePath);
      if (result.type != ResultType.done && mounted) {
        await _shareExternal(savePath, material);
      }
    } catch (error) {
      logSwallowed(error, 'MaterialViewerScreen.previewExternal');
      if (mounted) await _shareExternal(savePath, material);
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewState = ref.watch(materialViewerViewModelProvider(_providerKey));
    if (viewState.isLoading) {
      return const Scaffold(
        backgroundColor: Color(0xFF0B0E17),
        body: Center(child: CircularProgressIndicator()),
      );
    }

    if (viewState.drug == null || viewState.materials.isEmpty) {
      return Scaffold(
        backgroundColor: const Color(0xFF0B0E17),
        body: SafeArea(
          child: Column(
            children: [
              _buildHeader(
                viewState.drug?.name ?? '',
                showDownload: viewState.materials.isNotEmpty,
              ),
              Expanded(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.insert_drive_file_outlined,
                        size: 64,
                        color: Colors.white38,
                      ),
                      const SizedBox(height: 18),
                      Text(
                        context.l10n.t('materialsNotFound'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 18,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _close,
                    child: Text(context.l10n.t('close')),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (!_initialPageApplied) {
      _initialPageApplied = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_pageController.hasClients) return;
        _pageController.jumpToPage(viewState.currentIndex);
        _prepare(viewState.currentIndex);
      });
    }

    return Scaffold(
      backgroundColor: const Color(0xFF0B0E17),
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(viewState.drug!.name),
            Expanded(
              child: PageView.builder(
                controller: _pageController,
                itemCount: viewState.materials.length,
                onPageChanged: (i) {
                  // Pause previous video
                  _videoControllers[viewState.currentIndex]?.pause();
                  _viewModel.setCurrentIndex(i);
                  _prepare(i);
                },
                itemBuilder: (_, index) => _buildPreview(index),
              ),
            ),
            _buildBottomBar(),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(String drugName, {bool showDownload = true}) {
    return Container(
      color: const Color(0xFF111421),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Row(
        children: [
          _TopBtn(icon: Icons.close_rounded, onTap: _close),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.t('documents'),
                  style: GoogleFonts.manrope(
                    color: Colors.white54,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (drugName.isNotEmpty)
                  Text(
                    drugName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.manrope(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
          ),
          if (showDownload)
            _TopBtn(
              icon: Icons.download_rounded,
              isBusy: _isExporting,
              onTap: () => _saveToFiles(_viewState.currentIndex),
            ),
        ],
      ),
    );
  }

  Widget _buildPreview(int index) {
    final type = _typeAt(index);
    final state = _viewState;
    final isLoading = state.isDownloading(index);
    final hasErr = state.hasFailed(index);

    switch (type) {
      case _MediaType.image:
        final localPath = state.localPaths[index];
        if (isLoading) {
          return _loadingPlaceholder(context.l10n.t('loadingImage'));
        }
        if (hasErr || localPath == null) return _errorPlaceholder(index);
        return Stack(
          children: [
            InteractiveViewer(
              child: Center(
                child: Image.file(
                  File(localPath),
                  fit: BoxFit.contain,
                  errorBuilder: (_, e, s) => _errorPlaceholder(index),
                ),
              ),
            ),
            _fullscreenBtn(index),
          ],
        );

      case _MediaType.video:
        final controller = _videoControllers[index];
        if (isLoading) {
          return _loadingPlaceholder(context.l10n.t('loadingVideo'));
        }
        if (hasErr) return _errorPlaceholder(index);
        if (controller == null) {
          return _loadingPlaceholder(context.l10n.t('loadingVideo'));
        }
        return Stack(
          alignment: Alignment.center,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: controller.value.aspectRatio,
                child: VideoPlayer(controller),
              ),
            ),
            // Play/pause overlay
            GestureDetector(
              onTap: () {
                setState(() {
                  controller.value.isPlaying
                      ? controller.pause()
                      : controller.play();
                });
              },
              child: AnimatedOpacity(
                opacity: controller.value.isPlaying ? 0.0 : 1.0,
                duration: const Duration(milliseconds: 200),
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.play_arrow_rounded,
                    color: Colors.white,
                    size: 40,
                  ),
                ),
              ),
            ),
            // Progress bar at bottom
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: VideoProgressIndicator(
                controller,
                allowScrubbing: true,
                colors: const VideoProgressColors(
                  playedColor: AppColors.primary,
                  bufferedColor: Colors.white24,
                  backgroundColor: Colors.white10,
                ),
              ),
            ),
            _fullscreenBtn(index),
          ],
        );

      case _MediaType.pdf:
        if (isLoading) return _loadingPlaceholder(context.l10n.t('loadingDoc'));
        if (hasErr) return _errorPlaceholder(index);
        final pdf = _pdfControllers[index];
        if (pdf == null) {
          return _loadingPlaceholder(context.l10n.t('loadingDoc'));
        }
        return Stack(
          children: [
            PdfViewPinch(
              controller: pdf,
              backgroundDecoration: const BoxDecoration(color: Colors.white),
            ),
            _fullscreenBtn(index),
          ],
        );

      case _MediaType.document:
        if (isLoading) return _loadingPlaceholder(context.l10n.t('loadingDoc'));
        if (Platform.isIOS) {
          if (hasErr) return _errorPlaceholder(index);
          final document = _documentControllers[index];
          if (document == null) {
            return _loadingPlaceholder(context.l10n.t('loadingDoc'));
          }
          return Stack(
            children: [
              WebViewWidget(controller: document),
              _fullscreenBtn(index),
            ],
          );
        }
        final mat = state.materials[index];
        final cachedDoc = mat.cachedPath ?? '';
        final isDocCached =
            cachedDoc.isNotEmpty && File(cachedDoc).existsSync();
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  color: Colors.white12,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Icon(_iconOf(type), color: Colors.white70, size: 40),
              ),
              const SizedBox(height: 16),
              Text(
                mat.title,
                style: GoogleFonts.manrope(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isDocCached
                        ? Icons.offline_pin_rounded
                        : Icons.cloud_outlined,
                    color: isDocCached ? AppColors.success : Colors.white38,
                    size: 14,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    isDocCached
                        ? context.l10n.t('availableOffline')
                        : context.l10n.t('opensInExtApp'),
                    style: GoogleFonts.manrope(
                      color: isDocCached ? AppColors.success : Colors.white54,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              GestureDetector(
                onTap: () => _previewExternal(index),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    context.l10n.t('open'),
                    style: GoogleFonts.manrope(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
    }
  }

  Widget _buildBottomBar() {
    return Container(
      color: const Color(0xFF111421),
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        MediaQuery.of(context).padding.bottom + 12,
      ),
      child: Column(
        children: [
          SizedBox(
            height: 80,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _viewState.materials.length,
              separatorBuilder: (_, i) => const SizedBox(width: 8),
              itemBuilder: (_, index) {
                final state = _viewState;
                final mat = state.materials[index];
                final selected = index == state.currentIndex;
                final type = _typeAt(index);
                return GestureDetector(
                  onTap: () {
                    _videoControllers[state.currentIndex]?.pause();
                    _pageController.animateToPage(
                      index,
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOut,
                    );
                    _prepare(index);
                  },
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        width: 80,
                        decoration: BoxDecoration(
                          color: selected
                              ? const Color(0xFF1E2235)
                              : Colors.white12,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: selected
                                ? AppColors.primary
                                : Colors.transparent,
                            width: 1.5,
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              _iconOf(type),
                              color: selected
                                  ? AppColors.primary
                                  : Colors.white54,
                              size: 22,
                            ),
                            const SizedBox(height: 6),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Text(
                                mat.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: GoogleFonts.manrope(
                                  fontSize: 10,
                                  color: selected
                                      ? Colors.white
                                      : Colors.white54,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (selected)
                        Positioned(
                          top: -4,
                          right: -4,
                          child: Container(
                            width: 18,
                            height: 18,
                            decoration: const BoxDecoration(
                              color: AppColors.success,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.check_rounded,
                              color: Colors.white,
                              size: 12,
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: ElevatedButton(
              onPressed: () => context.pop(),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: Text(
                context.l10n.t('close'),
                style: GoogleFonts.manrope(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _loadingPlaceholder(String msg) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const CircularProgressIndicator(
          strokeWidth: 2,
          color: AppColors.primary,
        ),
        const SizedBox(height: 12),
        Text(
          msg,
          style: GoogleFonts.manrope(color: Colors.white54, fontSize: 13),
        ),
      ],
    ),
  );

  Widget _errorPlaceholder(int index) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(
          Icons.error_outline_rounded,
          color: Colors.white38,
          size: 48,
        ),
        const SizedBox(height: 12),
        Text(
          context.l10n.t('failedToLoad'),
          style: GoogleFonts.manrope(color: Colors.white54, fontSize: 13),
        ),
        const SizedBox(height: 16),
        TextButton(
          onPressed: () {
            _autoRetried.remove(index);
            _viewModel.retry(index);
            _prepare(index);
          },
          child: Text(
            context.l10n.t('retry'),
            style: GoogleFonts.manrope(color: AppColors.primary, fontSize: 13),
          ),
        ),
      ],
    ),
  );

  Widget _fullscreenBtn(int index) => Positioned(
    right: 12,
    bottom: 12,
    child: GestureDetector(
      onTap: () => _previewExternal(index),
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: AppColors.primary,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.3),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: const Icon(
          Icons.fullscreen_rounded,
          color: Colors.white,
          size: 22,
        ),
      ),
    ),
  );
}

class _TopBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final bool isBusy;

  const _TopBtn({required this.icon, required this.onTap, this.isBusy = false});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: isBusy ? null : onTap,
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(12),
        ),
        child: isBusy
            ? const Padding(
                padding: EdgeInsets.all(10),
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : Icon(icon, color: Colors.white, size: 22),
      ),
    );
  }
}
