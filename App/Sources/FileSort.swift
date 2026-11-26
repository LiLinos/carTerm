import Foundation

/// Sort order of the files panel (technical-design.md §6.4), saved globally.
struct FileSort: Equatable {
    enum Key: String { case name, modified, size }
    var key: Key = .name
    var ascending = true

    static func load() -> FileSort {
        let d = UserDefaults.standard
        let key = d.string(forKey: "filesSort").flatMap(Key.init) ?? .name
        let asc = d.object(forKey: "filesSortAscending") as? Bool ?? true
        return FileSort(key: key, ascending: asc)
    }

    func save() {
        UserDefaults.standard.set(key.rawValue, forKey: "filesSort")
        UserDefaults.standard.set(ascending, forKey: "filesSortAscending")
    }
}
