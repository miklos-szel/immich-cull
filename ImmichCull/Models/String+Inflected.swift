import Foundation

extension String {
    /// Text with `^[…](inflect: true)` plurals applied. `String(localized:)`
    /// leaves that markup in the result; only `Text` and `AttributedString`
    /// process it.
    ///
    /// The value is parsed as Markdown, which would eat characters of an album
    /// or tag name. Build strings that contain one with `String(localized:)`
    /// around an inflected part.
    init(inflected value: String.LocalizationValue) {
        self = String(AttributedString(localized: value).characters)
    }
}
