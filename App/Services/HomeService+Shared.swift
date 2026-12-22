extension HomeService {
    /// The Home service that iMCP serves, which asks in a window before each change.
    ///
    /// It's declared apart from `HomeService`
    /// because the tests compile `Home.swift` without iMCP's windows.
    static let shared = HomeService(confirmer: MacOutboundConfirmer())
}
