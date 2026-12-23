import Foundation

public struct AppSettings<Profile: UpdateConfiguration> {
    public let environment: [String: String]
    public let home: URL

    public init(environment: [String: String] = ProcessInfo.processInfo.environment,
         home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.environment = environment
        self.home = home
    }

    public subscript(_ key: String) -> String? {
        if let value = environment["XPIN_" + key], !value.isEmpty { return value }
        return nil
    }

    public func existingFiles(_ relativePath: String) -> [URL] {
        let file = home.appendingPathComponent("Library/Application Support/\(Profile.application)/\(relativePath)")
        return FileManager.default.fileExists(atPath: file.path) ? [file] : []
    }
}
