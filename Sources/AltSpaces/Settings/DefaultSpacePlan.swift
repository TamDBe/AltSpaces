/// Matches the default Spaces list with the desktops there are, display by
/// display: the first default of a display belongs to its first desktop, and
/// so on. Defaults of a display that isn't connected are left out.
struct DefaultSpacePlan {
    /// Which default (position in the list) each existing desktop gets.
    private(set) var pairs: [(entry: Int, desktop: Int)] = []
    /// How many desktops to add, by display number.
    private(set) var missing: [Int: Int] = [:]
    /// Displays that have defaults but aren't connected.
    private(set) var absent: [Int] = []

    /// - entries: the display number of each default, in list order.
    /// - desktops: the display number of each desktop, in macOS's order.
    /// - connected: the display numbers there are.
    init(entries: [Int], desktops: [Int], connected: Set<Int>) {
        let requests = Dictionary(grouping: entries.indices) { entries[$0] }
        let available = Dictionary(grouping: desktops.indices) { desktops[$0] }
        for display in requests.keys.sorted() {
            guard connected.contains(display) else { absent.append(display); continue }
            let wanted = requests[display, default: []]
            let existing = available[display, default: []]
            pairs += zip(wanted, existing).map { (entry: $0, desktop: $1) }
            if wanted.count > existing.count { missing[display] = wanted.count - existing.count }
        }
    }
}
