// XCross Mobile additions. Distributed under the repository's AGPL-3.0 license.
import Foundation

enum XCrossText {
    static var isSpanish: Bool {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("es") == true
    }

    static func text(_ spanish: String, _ english: String) -> String {
        isSpanish ? spanish : english
    }
}
