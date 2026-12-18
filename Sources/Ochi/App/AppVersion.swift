import Foundation

enum AppVersion {
    static let marketing: String? = string(for: "CFBundleShortVersionString")

    static let build: String? = string(for: "CFBundleVersion")

    static var displayString: String? {
        guard let marketing else { return nil }
        guard let build, build != marketing else { return marketing }
        return "\(marketing) (\(build))"
    }

    private static func string(for key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        return value
    }
}
