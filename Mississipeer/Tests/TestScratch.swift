import Foundation

/// Scratch space for tests that need real files on disk.
///
/// These previously used the shared system temporary directory. A restricted
/// environment can refuse to read back, or to truncate, files there — which
/// fails tests for reasons that have nothing to do with the code under test.
/// Scratch directories therefore live under the project's gitignored `.build/`,
/// which `xcodebuild test` requires to be writable anyway, and which makes the
/// contents inspectable after a failure.
///
/// Set `MISSISSIPPEER_TEST_SCRATCH_ROOT` to redirect them elsewhere.
enum TestScratch {
    /// The project root, derived from this file's location
    /// (`<root>/Mississipeer/Tests/TestScratch.swift`).
    static let projectRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static let root: URL = {
        if let override = ProcessInfo.processInfo.environment["MISSISSIPPEER_TEST_SCRATCH_ROOT"],
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return projectRoot.appendingPathComponent(".build/test-scratch", isDirectory: true)
    }()

    /// Creates a unique, existing directory for one test to own.
    static func makeDirectory() -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            // Fall back to the system temporary directory rather than failing the
            // test on an unwritable project directory.
            let fallback = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
            return fallback
        }
        return directory
    }
}
