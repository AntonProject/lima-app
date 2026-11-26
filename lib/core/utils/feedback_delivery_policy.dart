/// Decides whether a failed feedback request should be kept for retry.
///
/// Network failures have no response status. Server failures are treated as
/// transient; client failures need correction and must be shown to the user.
bool shouldQueueFeedbackFailure({required int? statusCode}) =>
    statusCode == null || statusCode >= 500;
