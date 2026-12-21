import SwiftUI

// LUL-81 stub: the tests come first; the rules land in the next commit.
enum BottleFollowUp {
    enum Answer: String { case all, less, none }
    static func bottle(events: [EventDTO], now: Date) -> EventDTO? { nil }
    static func didntFinish(_ e: EventDTO) -> Bool { false }
    static func replans(offered: Double, taken: Double) -> Bool { false }
    static func replans(_ e: EventDTO) -> Bool { false }
    static func answered(_ e: EventDTO, _ a: Answer, offered: Int? = nil, took: Int? = nil) -> EventDTO { e }
    static func title(_ e: EventDTO, calendar: Calendar) -> String { "" }
    static func detail(_ e: EventDTO, unit: VolumeUnit) -> String { "" }
    static func movedText(next: Date?, calendar: Calendar) -> String { "" }
}

struct TookLessDraft: Equatable {
    var offered = 0, took = 0
    init(event: EventDTO) {}
    var canSave: Bool { false }
    mutating func stepOffered(by delta: Double, unit: VolumeUnit) {}
    mutating func stepTook(by delta: Double, unit: VolumeUnit) {}
}

struct BottleFollowUpCard: Equatable {
    enum Phase: Equatable { case asking, noted, updating, moved(String) }
    var event: EventDTO
    var phase: Phase
}

extension AppStore {
    func bottleFollowUp(now: Date) -> BottleFollowUpCard? { nil }
    func answerBottle(_ e: EventDTO, _ answer: BottleFollowUp.Answer, offered: Int? = nil, took: Int? = nil) {}
}
