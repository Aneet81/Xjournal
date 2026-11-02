import SwiftUI

enum RatingLevel: Int, CaseIterable, Identifiable {
    case one = 1
    case two = 2
    case three = 3
    case four = 4
    case five = 5

    var id: Int { rawValue }

    /// Imported legacy zero remains zero in storage; it shares the lowest (red) color.
    static func storedLevel(for value: Int) -> RatingLevel? {
        value == 0 ? .one : RatingLevel(rawValue: value)
    }

    var color: Color {
        switch self {
        case .one: .red
        case .two: .orange
        case .three: .yellow
        case .four: Color(red: 0.58, green: 0.80, blue: 0.10)
        case .five: .green
        }
    }
}

