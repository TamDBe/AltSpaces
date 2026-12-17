import Foundation

/// A Mission Control Space as reported by the window server.
struct SpaceInfo: Identifiable, Hashable {
    enum Kind: Hashable {
        case desktop      // a normal user Space
        case fullscreen   // a fullscreen / split-view app Space
        case other(Int)
    }

    /// Window-server id. Changes across logins and when Spaces are reordered.
    let id: SkyLight.SpaceID
    /// Stable UUID for the Space; this is what AltSpaces keys names on.
    let uuid: String
    let kind: Kind
    let displayUUID: String
    /// 1 for the main display (the one with the menu bar in System Settings),
    /// then the others from left to right.
    let displayNumber: Int
    /// macOS's own desktop number ("Desktop N", Ctrl+N): 1-based, counted across
    /// all displays. 0 for other kinds.
    let index: Int
    var isCurrent: Bool
    /// For fullscreen / split-view Spaces: the apps that own them, left to right.
    var appPIDs: [pid_t] = []
}

extension SpaceInfo.Kind {
    init(rawType: Int) {
        switch rawType {
        case 0: self = .desktop
        case 4: self = .fullscreen
        default: self = .other(rawType)
        }
    }
}
