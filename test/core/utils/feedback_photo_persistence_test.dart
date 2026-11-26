import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/utils/feedback_photo_persistence.dart';

void main() {
  late Directory root;
  late Directory destination;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('feedback-photos-test-');
    destination = Directory('${root.path}/pending_feedback');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('copies every selected photo into persistent storage', () async {
    final first = File('${root.path}/first.jpg')..writeAsStringSync('one');
    final second = File('${root.path}/second.png')..writeAsStringSync('two');

    final paths = await persistFeedbackPhotos([
      first.path,
      second.path,
    ], destination: destination);

    expect(paths, hasLength(2));
    expect(await File(paths[0]).readAsString(), 'one');
    expect(await File(paths[1]).readAsString(), 'two');
    expect(paths[0], endsWith('.jpg'));
    expect(paths[1], endsWith('.png'));
  });

  test('fails before copying when any selected photo is missing', () async {
    final available = File('${root.path}/available.jpg')
      ..writeAsStringSync('photo');

    await expectLater(
      persistFeedbackPhotos([
        available.path,
        '${root.path}/missing.jpg',
      ], destination: destination),
      throwsA(isA<FileSystemException>()),
    );
    expect(destination.existsSync(), isFalse);
  });
}
