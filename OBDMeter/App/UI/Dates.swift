import Foundation

extension Date {
    /// Day, short month name and time: English like the rest of the app, whatever the phone's language, but in the phone's own order
    /// of day and month and its 12- or 24-hour setting. The year only when it is not this one.
    var shortText: String {
        var parts = Locale.Components(locale: .current)
        parts.languageComponents = Locale.Language.Components(languageCode: .english, region: Locale.current.region)
        parts.hourCycle = Locale.current.hourCycle
        var style = Date.FormatStyle(locale: Locale(components: parts)).day().month(.abbreviated).hour().minute()
        if !Calendar.current.isDate(self, equalTo: .now, toGranularity: .year) { style = style.year() }
        return formatted(style)
    }
}
