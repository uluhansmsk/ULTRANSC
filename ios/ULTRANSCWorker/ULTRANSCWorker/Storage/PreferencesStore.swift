import Foundation

@MainActor
final class PreferencesStore: ObservableObject {
    @Published var preferences: AppPreferences { didSet { save() } }
    @Published var contexts: [SavedContext] { didSet { save() } }

    private let defaults: UserDefaults
    private let preferencesKey = "ultransc.preferences.v1"
    private let contextsKey = "ultransc.contexts.v1"
    private var isLoading = true

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferences = defaults.data(forKey: preferencesKey)
            .flatMap { try? JSONDecoder().decode(AppPreferences.self, from: $0) } ?? AppPreferences()
        contexts = defaults.data(forKey: contextsKey)
            .flatMap { try? JSONDecoder().decode([SavedContext].self, from: $0) } ?? [
                SavedContext(
                    id: "general", name: "General", language: "en-US",
                    preferredMode: .fast, vocabularyProfileID: VocabularyProfile.general.id,
                    professor: nil, titlePrefix: nil
                )
            ]
        isLoading = false
    }

    func upsert(_ context: SavedContext) {
        if let index = contexts.firstIndex(where: { $0.id == context.id }) { contexts[index] = context }
        else { contexts.append(context) }
    }

    func update<Value>(_ keyPath: WritableKeyPath<AppPreferences, Value>, to value: Value) {
        var updated = preferences
        updated[keyPath: keyPath] = value
        preferences = updated
    }

    func removeContext(id: String) {
        guard id != "general" else { return }
        contexts.removeAll { $0.id == id }
        if preferences.defaultContextID == id { update(\.defaultContextID, to: "general") }
    }

    private func save() {
        guard !isLoading else { return }
        defaults.set(try? JSONEncoder().encode(preferences), forKey: preferencesKey)
        defaults.set(try? JSONEncoder().encode(contexts), forKey: contextsKey)
    }
}
