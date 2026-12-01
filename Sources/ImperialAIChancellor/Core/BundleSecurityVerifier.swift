import Darwin
import Foundation
import Security

/// Verifies that an auto-executed vendor CLI resides inside its parent `.app` bundle
/// and carries a valid macOS code signature from the expected Apple Developer Team ID.
enum BundleSecurityVerifier {
    private struct CacheKey: Hashable {
        let execPath: String
        let teamID: String
    }

    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let changeSeconds: Int
        let changeNanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            let status = url.withUnsafeFileSystemRepresentation { path in
                guard let path else { return Int32(-1) }
                return lstat(path, &info)
            }
            guard status == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            changeSeconds = info.st_ctimespec.tv_sec
            changeNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private static let cacheLock = NSLock()
    private nonisolated(unsafe) static var verifiedCache: [CacheKey: FileIdentity] = [:]

    /// Fast path check (safe on any thread): confirms the symlink-resolved executable strictly lies inside `appURL`.
    static func isExecutableContained(_ executable: URL, inside appURL: URL) -> Bool {
        isResolvedExecutableContained(
            executable.resolvingSymlinksInPath().standardizedFileURL,
            inside: appURL.resolvingSymlinksInPath().standardizedFileURL
        )
    }

    private static func isResolvedExecutableContained(_ executable: URL, inside app: URL) -> Bool {
        let prefix = app.path.hasSuffix("/") ? app.path : app.path + "/"
        return executable.path.hasPrefix(prefix) && FileManager.default.isExecutableFile(atPath: executable.path)
    }

    /// Cryptographically verifies the executable (and parent bundle Team ID) off the main thread
    /// without parsing multi-hundred-MB Electron `CodeResources` XML plists in-process.
    /// Callers should spawn the returned symlink-resolved `URL` to prevent symlink swaps after verification.
    static func verifiedVendorBundleExecutable(
        appURL: URL,
        containing executable: URL,
        expectedTeamID: String
    ) -> URL? {
        let resolvedApp = appURL.resolvingSymlinksInPath().standardizedFileURL
        let resolvedExec = executable.resolvingSymlinksInPath().standardizedFileURL
        guard isResolvedExecutableContained(resolvedExec, inside: resolvedApp),
              verifyBundleTeamOnly(at: resolvedApp, expectedTeamID: expectedTeamID),
              verifyExecutable(at: resolvedExec, expectedTeamID: expectedTeamID) else { return nil }
        return resolvedExec
    }

    static func verifyVendorBundle(
        appURL: URL,
        containing executable: URL,
        expectedTeamID: String
    ) -> Bool {
        verifiedVendorBundleExecutable(appURL: appURL, containing: executable, expectedTeamID: expectedTeamID) != nil
    }

    /// Verifies a vendor CLI that is installed on its own rather than inside an `.app` bundle
    /// (for example the native Claude Code installer's `~/.local/bin/claude`). Callers must spawn the
    /// returned symlink-resolved path, so a symlink swapped after this check is never executed.
    static func verifiedStandaloneExecutable(_ executable: URL, expectedTeamID: String) -> URL? {
        let resolvedExec = executable.resolvingSymlinksInPath().standardizedFileURL
        guard FileManager.default.isExecutableFile(atPath: resolvedExec.path),
              verifyExecutable(at: resolvedExec, expectedTeamID: expectedTeamID) else { return nil }
        return resolvedExec
    }

    private static func verifyExecutable(at url: URL, expectedTeamID: String) -> Bool {
        guard let identity = FileIdentity(url) else { return false }
        let key = CacheKey(execPath: url.path, teamID: expectedTeamID)
        if cacheLock.withLock({ verifiedCache[key] == identity }) { return true }

        // Reuse only successful checks of the same file. An updater can preserve the modification
        // date when changing a binary, so use file identity and change time instead.
        guard verifySignedMachO(at: url, expectedTeamID: expectedTeamID),
              FileIdentity(url) == identity else { return false }
        cacheLock.withLock { verifiedCache[key] = identity }
        return true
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

}
