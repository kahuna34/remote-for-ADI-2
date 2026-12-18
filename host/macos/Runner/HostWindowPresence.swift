// Each engine currently has its own process. Track windows within that process
// so hiding its main window cannot remove another process's Dock entry.
func hostProcessOwnsTray(_ arguments: [String]) -> Bool {
  !arguments.contains(where: { $0.hasPrefix("--window=") })
}

struct HostWindowPresence<ID: Hashable> {
  private var presented: [ID] = []

  var regular: Bool { !presented.isEmpty }
  var lastPresented: ID? { presented.last }

  mutating func present(_ id: ID) {
    presented.removeAll { $0 == id }
    presented.append(id)
  }

  mutating func hide(_ id: ID) {
    presented.removeAll { $0 == id }
  }
}
