
import 'package:ai_talks/retry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RetryBackoff', () {
    test('grows by 5s per failure and caps at 60s', () {
      final backoff = RetryBackoff();
      final delays = [for (var i = 0; i < 12; i++) backoff.recordFailure()];
      expect(delays, [5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60]);
      expect(backoff.recordFailure(), 60);
      expect(backoff.consecutiveFailures, 13);
    });

    test('delayFor matches the recorded sequence', () {
      expect(RetryBackoff.delayFor(0), 0);
      expect(RetryBackoff.delayFor(1), 5);
      expect(RetryBackoff.delayFor(3), 15);
      expect(RetryBackoff.delayFor(99), 60);
    });

    test('reset restarts the sequence at 5s', () {
      final backoff = RetryBackoff();
      backoff.recordFailure();
      backoff.recordFailure();
      backoff.reset();
      expect(backoff.consecutiveFailures, 0);
      expect(backoff.recordFailure(), 5);
    });
  });
}
