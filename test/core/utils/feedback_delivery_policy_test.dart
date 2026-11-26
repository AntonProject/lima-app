import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/utils/feedback_delivery_policy.dart';

void main() {
  test('queues failures without a response and server errors', () {
    expect(shouldQueueFeedbackFailure(statusCode: null), isTrue);
    expect(shouldQueueFeedbackFailure(statusCode: 500), isTrue);
    expect(shouldQueueFeedbackFailure(statusCode: 503), isTrue);
  });

  test('does not queue client errors that need user correction', () {
    expect(shouldQueueFeedbackFailure(statusCode: 400), isFalse);
    expect(shouldQueueFeedbackFailure(statusCode: 422), isFalse);
  });
}
