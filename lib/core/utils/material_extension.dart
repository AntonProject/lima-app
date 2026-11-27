/// File extension for a downloaded material, chosen from its file name, then
/// its type, then its URL. Players and viewers pick the format by extension,
/// so a guess here decides whether the file opens at all.
String materialExtension(String? fileName, String url, String fileType) {
  final name = (fileName ?? '').trim();
  if (name.contains('.')) {
    final named = _clean(name.split('.').last);
    if (named != null) return named;
  }
  final type = fileType.trim().toLowerCase();
  if (type.contains('mp4') ||
      type.contains('video') ||
      type.contains('видео')) {
    return 'mp4';
  }
  if (type.contains('pdf')) return 'pdf';
  final known = _clean(type);
  if (known != null && _knownExtensions.contains(known)) return known;
  final path = Uri.tryParse(url)?.path ?? url.split('?').first;
  final last = path.split('/').last;
  if (last.contains('.')) {
    final fromUrl = _clean(last.split('.').last);
    if (fromUrl != null && _knownExtensions.contains(fromUrl)) return fromUrl;
  }
  return 'bin';
}

/// Lower-case extension of [path], or null when it has none.
String? extensionOfPath(String path) {
  final last = path.split('/').last;
  if (!last.contains('.')) return null;
  return _clean(last.split('.').last);
}

String? _clean(String value) {
  final normalized = value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  if (normalized.isEmpty || normalized.length > 5) return null;
  return normalized;
}

const _knownExtensions = {
  'mp4', 'mov', 'avi', 'mkv', 'webm', 'm4v', //
  'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic', //
  'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'key', 'pages', //
  'numbers', 'txt', 'rtf', 'csv',
};
