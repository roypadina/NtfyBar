public enum ConnectionResult: Equatable, Sendable {
    case ok
    case refused
    case forbidden
    case unreachable
    case redirected
    case invalidURL
    case httpError(Int)

    public var message: String {
        switch self {
        case .ok: localized("The server answered and accepted the sign-in.")
        case .refused: localized("The server refused the sign-in. Check the username and password, or the token.")
        case .forbidden: localized("This sign-in may not read the topic. Check the topic name, or ask whoever runs the server.")
        case .unreachable: localized("No answer from the server. Check the address and your connection.")
        case .redirected: localized("The server sends us to another address. Enter that one, for example https instead of http.")
        case .invalidURL: localized("That is not a server address. Example: https://ntfy.example")
        case let .httpError(status): localized("The server answered with an error (HTTP \(status)). Is it an ntfy server?")
        }
    }
}
