import Foundation
import Security

/// Verifies that an auto-executed vendor CLI resides inside its parent `.app` bundle
/// and carries a valid macOS code signature from the expected Apple Developer Team ID.
enum BundleSecurityVerifier {
    private struct CacheKey: Hashable {
        let appPath: String
        let execPath: String
        let teamID: String
        let execMtime: Date?
    }

    private static let cacheLock = NSLock()
    private nonisolated(unsafe) static var verifiedCache: [CacheKey: Bool] = [:]

    /// Fast path check (safe on any thread): confirms the symlink-resolved executable strictly lies inside `appURL`.
    static func isExecutableContained(_ executable: URL, inside appURL: URL) -> Bool {
        let resolvedApp = appURL.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedExec = executable.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = resolvedApp.hasSuffix("/") ? resolvedApp : (resolvedApp + "/")
        guard resolvedExec.hasPrefix(prefix) else { return false }
        return FileManager.default.isExecutableFile(atPath: resolvedExec)
    }

    /// Cryptographically verifies the executable (and parent bundle Team ID) off the main thread
    /// without parsing multi-hundred-MB Electron `CodeResources` XML plists in-process.
    static func verifyVendorBundle(
        appURL: URL,
        containing executable: URL,
        expectedTeamID: String
    ) -> Bool {
        guard isExecutableContained(executable, inside: appURL) else { return false }

        let resolvedApp = appURL.resolvingSymlinksInPath().standardizedFileURL
        let resolvedExec = executable.resolvingSymlinksInPath().standardizedFileURL
        let key = CacheKey(
            appPath: resolvedApp.path,
            execPath: resolvedExec.path,
            teamID: expectedTeamID,
            execMtime: modDate(of: resolvedExec)
        )

        cacheLock.lock()
        if let cached = verifiedCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        // Strictly validate the exact executable binary we are about to spawn, and confirm its Team ID.
        // Also confirm the parent `.app` bundle is signed by the same vendor Team ID (without hashing
        // unrelated Electron resources, which avoids both ~20 MB in-process memory spikes and Electron
        // auto-updater nested-resource false failures).
        let execValid = verifySignedMachO(at: resolvedExec, expectedTeamID: expectedTeamID)
        let parentMatchesTeam = verifyBundleTeamOnly(at: resolvedApp, expectedTeamID: expectedTeamID)
        let valid = execValid && parentMatchesTeam

        cacheLock.lock()
        verifiedCache[key] = valid
        cacheLock.unlock()
        return valid
    }

    /// Verifies a vendor CLI that is installed on its own rather than inside an `.app` bundle
    /// (for example the native Claude Code installer's `~/.local/bin/claude`). Callers must spawn the
    /// returned symlink-resolved path, so a symlink swapped after this check is never executed.
    static func verifiedStandaloneExecutable(_ executable: URL, expectedTeamID: String) -> URL? {
        let resolvedExec = executable.resolvingSymlinksInPath().standardizedFileURL
        guard FileManager.default.isExecutableFile(atPath: resolvedExec.path) else { return nil }

        let key = CacheKey(
            appPath: "",
            execPath: resolvedExec.path,
            teamID: expectedTeamID,
            execMtime: modDate(of: resolvedExec)
        )

        cacheLock.lock()
        if let cached = verifiedCache[key] {
            cacheLock.unlock()
            return cached ? resolvedExec : nil
        }
        cacheLock.unlock()

        let valid = verifySignedMachO(at: resolvedExec, expectedTeamID: expectedTeamID)

        cacheLock.lock()
        verifiedCache[key] = valid
        cacheLock.unlock()
        return valid ? resolvedExec : nil
    }

    private static func verifySignedMachO(at binaryURL: URL, expectedTeamID: String) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(binaryURL as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else {
            return false
        }

        let strictFlags = SecCSFlags(rawValue: kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(code, strictFlags, nil) == errSecSuccess else {
            return false
        }

        return extractTeamID(from: code) == expectedTeamID
    }

    private static func verifyBundleTeamOnly(at appURL: URL, expectedTeamID: String) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else {
            return false
        }

        let fastFlags = SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSDoNotValidateExecutable)
        guard SecStaticCodeCheckValidity(code, fastFlags, nil) == errSecSuccess else {
            return false
        }

        return extractTeamID(from: code) == expectedTeamID
    }

    private static func extractTeamID(from code: SecStaticCode) -> String? {
        var infoRef: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef) == errSecSuccess,
              let info = infoRef as? [String: Any],
              let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String else {
            return nil
        }
        return teamID
    }

    private static func modDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }
}
