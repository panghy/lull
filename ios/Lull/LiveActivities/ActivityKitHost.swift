import ActivityKit
import Foundation

/// One running Live Activity, as the manager sees it. Behind a protocol so the tests can run the manager without ActivityKit.
@MainActor protocol LiveActivityHandle: AnyObject {
    var activityId: String { get }
    var babyId: String { get }
    /// The state on the card now (`activity.content.state`).
    var state: LullActivityAttributes.ContentState { get }
    /// The activity's push token now (`activity.pushToken`), read without waiting for its stream: a silent wake can send it at once.
    var pushToken: String? { get }
    func update(_ state: LullActivityAttributes.ContentState, staleDate: Date?) async
    func end(immediately: Bool) async
}

/// Lull's Live Activities on this phone: the running ones, starting one, and the token streams.
@MainActor protocol LiveActivityHost: AnyObject {
    /// iOS Settings → Lull → Live Activities.
    var areActivitiesEnabled: Bool { get }
    var running: [LiveActivityHandle] { get }
    /// The push-to-start token now (`Activity.pushToStartToken`), read without waiting for its stream.
    var pushToStartToken: String? { get }
    func request(babyId: String, state: LullActivityAttributes.ContentState, staleDate: Date?) throws -> LiveActivityHandle
    /// Starts the streams: the push-to-start token, each activity's push token, and the activities that end.
    func observe(startToken: @escaping (String) -> Void, pushToken: @escaping (_ activityId: String, _ babyId: String, _ token: String) -> Void,
                 ended: @escaping (_ activityId: String) -> Void)
}

extension Data {
    var hexToken: String { map { String(format: "%02x", $0) }.joined() }
}

/// The real ActivityKit.
@MainActor final class ActivityKitHost: LiveActivityHost {
    final class Handle: LiveActivityHandle {
        /// ActivityKit's own class is safe to use from any thread; it is not marked `Sendable`.
        nonisolated(unsafe) let activity: Activity<LullActivityAttributes>
        init(_ a: Activity<LullActivityAttributes>) { activity = a }
        var activityId: String { activity.id }
        var babyId: String { activity.attributes.babyId }
        var state: LullActivityAttributes.ContentState { activity.content.state }
        var pushToken: String? { activity.pushToken?.hexToken }
        func update(_ state: LullActivityAttributes.ContentState, staleDate: Date?) async {
            await activity.update(ActivityContent(state: state, staleDate: staleDate))
        }
        func end(immediately: Bool) async {
            await activity.end(nil, dismissalPolicy: immediately ? .immediate : .default)
        }
    }

    private var onPushToken: ((String, String, String) -> Void)?
    private var onEnded: ((String) -> Void)?
    private var watched: Set<String> = []
    private var observing = false

    var areActivitiesEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }
    var pushToStartToken: String? { Activity<LullActivityAttributes>.pushToStartToken?.hexToken }

    var running: [LiveActivityHandle] {
        Activity<LullActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }.map(Handle.init)
    }

    func request(babyId: String, state: LullActivityAttributes.ContentState, staleDate: Date?) throws -> LiveActivityHandle {
        let attributes = LullActivityAttributes(babyId: babyId), content = ActivityContent(state: state, staleDate: staleDate)
        let a: Activity<LullActivityAttributes>
        do { a = try Activity.request(attributes: attributes, content: content, pushType: .token) }
        // a build without push (no aps-environment, push turned off): a card the app keeps up to date is still better than none
        catch { a = try Activity.request(attributes: attributes, content: content, pushType: nil) }
        watch(a)
        return Handle(a)
    }

    func observe(startToken: @escaping (String) -> Void, pushToken: @escaping (String, String, String) -> Void, ended: @escaping (String) -> Void) {
        onPushToken = pushToken; onEnded = ended
        guard !observing else { return }
        observing = true
        Task { for await data in Activity<LullActivityAttributes>.pushToStartTokenUpdates { startToken(data.hexToken) } }
        Task { [weak self] in for await a in Activity<LullActivityAttributes>.activityUpdates { self?.watch(a) } }
        for a in Activity<LullActivityAttributes>.activities { watch(a) }
    }

    private func watch(_ a: Activity<LullActivityAttributes>) {
        guard watched.insert(a.id).inserted else { return }
        let id = a.id, baby = a.attributes.babyId
        Task { [weak self] in for await t in a.pushTokenUpdates { self?.onPushToken?(id, baby, t.hexToken) } }
        Task { [weak self] in
            for await s in a.activityStateUpdates where s == .ended || s == .dismissed {
                self?.watched.remove(id)
                self?.onEnded?(id)
                return
            }
        }
    }
}

/// No Live Activities (the unit tests' host app, and a phone that cannot show them).
@MainActor final class NoLiveActivityHost: LiveActivityHost {
    var areActivitiesEnabled: Bool { false }
    var running: [LiveActivityHandle] { [] }
    var pushToStartToken: String? { nil }
    struct Unavailable: Error {}
    func request(babyId: String, state: LullActivityAttributes.ContentState, staleDate: Date?) throws -> LiveActivityHandle { throw Unavailable() }
    func observe(startToken: @escaping (String) -> Void, pushToken: @escaping (String, String, String) -> Void, ended: @escaping (String) -> Void) {}
}
