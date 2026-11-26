import 'dart:io';

Future<List<String>> persistFeedbackPhotos(
  List<String> photoPaths, {
  required Directory destination,
}) async {
  for (final sourcePath in photoPaths) {
    if (!await File(sourcePath).exists()) {
      throw FileSystemException('Feedback photo is missing', sourcePath);
    }
  }
  if (!destination.existsSync()) {
    await destination.create(recursive: true);
  }

  final persistedPaths = <String>[];
  for (var index = 0; index < photoPaths.length; index++) {
    final sourcePath = photoPaths[index];
    final source = File(sourcePath);
    final extension = _extensionOf(sourcePath);
    final fileName =
        '${DateTime.now().microsecondsSinceEpoch}_$index$extension';
    final target = File('${destination.path}/$fileName');
    await source.copy(target.path);
    if (!await target.exists()) {
      throw FileSystemException('Feedback photo copy failed', target.path);
    }
    persistedPaths.add(target.path);
  }

  return List.unmodifiable(persistedPaths);
}

String _extensionOf(String path) {
  final name = path.split(Platform.pathSeparator).last;
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return '';
  return name.substring(dot);
}
