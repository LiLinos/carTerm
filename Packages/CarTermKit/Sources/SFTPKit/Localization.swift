import Foundation

/// This module's user-visible text (technical-design.md §9.8): the Chinese original is the
/// key, the module's String Catalog holds the English. Inside the app it follows the app's
/// language; in other processes (unit tests, command line tools) it is the Chinese original,
/// so tests do not depend on the machine's language.
func L(_ key: String.LocalizationValue) -> String {
    // POSIX: numbers as written (ports and PIDs without grouping), §9.8.
    String(localized: key, bundle: localizationBundle, locale: Locale(identifier: "en_US_POSIX"))
}

private let localizationBundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .module : .main
