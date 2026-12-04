import Foundation

/// Persists the last-used `ExportOptions` so new exports start with the previous choices.
/// `UserDefaults` is documented as thread-safe, hence `@unchecked Sendable`.
public struct ExportOptionsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "exportOptions.v1") {
        self.defaults = defaults
        self.key = key
    }

    /// Returns the saved options, or the defaults if nothing valid is saved.
    public func load() -> ExportOptions {
        guard let data = defaults.data(forKey: key),
              let options = try? JSONDecoder().decode(ExportOptions.self, from: data) else {
            return ExportOptions()
        }
        return options
    }

    public func save(_ options: ExportOptions) {
        guard let data = try? JSONEncoder().encode(options) else { return }
        defaults.set(data, forKey: key)
    }
}
