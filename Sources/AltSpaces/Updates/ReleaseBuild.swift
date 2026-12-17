import Foundation
import Security

enum ReleaseBuild {
    /// Whether this copy is signed with a Developer ID (Apple's certificate
    /// chain), as released builds are. Local builds signed with "AltSpaces
    /// Local Signing" or ad-hoc are not.
    static let isDeveloperIDSigned: Bool = {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess
        else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }()
}
