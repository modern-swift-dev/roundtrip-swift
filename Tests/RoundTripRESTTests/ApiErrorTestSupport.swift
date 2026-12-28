import RoundTrip

extension ApiError? {
    var isCancelled: Bool {
        if case .cancelled = self {
            return true
        }
        return false
    }
}
