import Foundation

/// The delay before the next retry: 2, 4, 8, 16, 32, then 60 seconds, times a jitter (0.8 to 1.2) so phones do not retry together.
enum Backoff {
    static func delay(attempt: Int, jitter: Double = Double.random(in: 0.8...1.2)) -> TimeInterval {
        min(60, 2 * pow(2, Double(min(attempt, 10)))) * jitter
    }
}
