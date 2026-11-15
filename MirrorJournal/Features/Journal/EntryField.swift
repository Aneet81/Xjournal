import Foundation

enum EntryField: Int, CaseIterable, Identifiable {
    case wakeUp
    case studyHours
    case workHours
    case didRight
    case learned
    case forTomorrow
    case journal
    case didWrong
    case bedtime
    case rating

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .wakeUp: "Wake-up time"
        case .studyHours: "Study hours"
        case .workHours: "Work hours"
        case .didRight: "Things I did right"
        case .learned: "What I learned"
        case .forTomorrow: "For tomorrow"
        case .journal: "Journal"
        case .didWrong: "Things I did wrong"
        case .bedtime: "Bedtime"
        case .rating: "Overall day rating"
        }
    }

    var prompt: String {
        switch self {
        case .wakeUp: "I woke up at"
        case .studyHours: "Focused time"
        case .workHours: "Time at work"
        case .didRight: "What went well?"
        case .learned: "What did I learn?"
        case .forTomorrow: "What matters tomorrow?"
        case .journal: "My day, in my words"
        case .didWrong: "What could I do differently?"
        case .bedtime: "I went to sleep at"
        case .rating: "How was my day?"
        }
    }

    var isLongForm: Bool {
        switch self {
        case .didRight, .learned, .forTomorrow, .journal, .didWrong: true
        default: false
        }
    }

    var supportsVoice: Bool {
        switch self {
        case .wakeUp, .studyHours, .workHours, .bedtime, .rating: false
        default: true
        }
    }

    var isTimeInput: Bool {
        switch self {
        case .wakeUp, .bedtime: true
        default: false
        }
    }

    var isHoursInput: Bool {
        switch self {
        case .studyHours, .workHours: true
        default: false
        }
    }

    var keyPath: ReferenceWritableKeyPath<DailyEntry, String>? {
        switch self {
        case .wakeUp: \DailyEntry.wakeUp
        case .studyHours: \DailyEntry.studyHours
        case .workHours: \DailyEntry.workHours
        case .didRight: \DailyEntry.didRight
        case .learned: \DailyEntry.learned
        case .forTomorrow: \DailyEntry.forTomorrow
        case .journal: \DailyEntry.journal
        case .didWrong: \DailyEntry.didWrong
        case .bedtime: \DailyEntry.bedtime
        case .rating: nil
        }
    }
}
