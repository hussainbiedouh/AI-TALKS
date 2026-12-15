
class RetryBackoff {
  static const int baseSeconds = 5;
  static const int stepSeconds = 5;
  static const int maxSeconds = 60;

  int _consecutiveFailures = 0;

  int get consecutiveFailures => _consecutiveFailures;

  /// Delay after [failures] consecutive failures:
  /// 5, 10, 15, ... capped at 60 seconds; 0 when none.
  static int delayFor(int failures) {
    if (failures < 1) return 0;
    final delay = baseSeconds + stepSeconds * (failures - 1);
    return delay > maxSeconds ? maxSeconds : delay;
  }

  /// Increments the failure count and returns the delay to wait.
  int recordFailure() {
    _consecutiveFailures++;
    return delayFor(_consecutiveFailures);
  }

  void reset() {
    _consecutiveFailures = 0;
  }
}
