@main
enum WindowPresenceTest {
  static func main() {
    precondition(hostProcessOwnsTray(["host"]))
    precondition(hostProcessOwnsTray(["host", "--autostart"]))
    for kind in ["device", "eq", "analyzer", "player"] {
      precondition(!hostProcessOwnsTray([
        "host", "--window=\(kind)", "--device=second", "--window-id=child"
      ]))
    }
    var host = HostWindowPresence<String>()
    precondition(!host.regular && host.lastPresented == nil)
    for kind in ["main", "device", "start", "eq", "analyzer", "player"] {
      host.present(kind)
      precondition(host.regular && host.lastPresented == kind)
      host.hide(kind)
      precondition(!host.regular && host.lastPresented == nil)
    }

    host.present("main")
    host.present("eq")
    host.present("analyzer")
    host.present("eq") // Refocusing makes this the Dock reopen target.
    precondition(host.lastPresented == "eq")
    host.hide("eq")
    precondition(host.regular && host.lastPresented == "analyzer")
    host.hide("main")
    precondition(host.regular && host.lastPresented == "analyzer")
    host.hide("analyzer")
    host.hide("analyzer") // Repeated close/hide is harmless.
    precondition(!host.regular && host.lastPresented == nil)

    var auxiliary = HostWindowPresence<String>()
    auxiliary.present("device")
    host.present("start")
    host.hide("start")
    precondition(!host.regular && auxiliary.regular)
    auxiliary.hide("device")
    precondition(!auxiliary.regular)
    print("Window presence checks passed")
  }
}
