import Combine
import Foundation

@MainActor
public final class RuntimeLanguageStore: ObservableObject {
    @Published public private(set) var language: String
    private let engine: RuntimeLocalizationEngine
    private var observation: AnyCancellable?

    public init(engine: RuntimeLocalizationEngine) {
        self.engine = engine
        language = engine.language
        let center = NotificationCenter.default
        let token = center.addObserver(
            forName: engine.configuration.languageDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let updatedLanguage = self.engine.language
                if self.language != updatedLanguage { self.language = updatedLanguage }
            }
        }
        observation = AnyCancellable { center.removeObserver(token) }
    }

    public func setLanguage(_ code: String) {
        engine.setLanguage(code)
    }
}
