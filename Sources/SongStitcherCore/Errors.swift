import Foundation

/// Everything that can stop a join, with a message fit to show the user.
public enum StitchError: Error, LocalizedError, Equatable {
    case notEnoughTracks
    case unreadable(file: String, reason: String)
    case unsupportedFormat(file: String, reason: String)
    case incompatible(file: String, reason: String)
    case trackTooShort(file: String)
    case outputExists(path: String)
    case encodingFailed(String)
    case writingFailed(String)
    case invalidFile(String)

    public var errorDescription: String? {
        switch self {
        case .notEnoughTracks:
            return "Add at least two tracks to join."
        case let .unreadable(file, reason):
            return "Can't read \(file): \(reason)"
        case let .unsupportedFormat(file, reason):
            return "\(file) isn't supported: \(reason)"
        case let .incompatible(file, reason):
            return "\(file) can't be joined to track 1: \(reason)"
        case let .trackTooShort(file):
            return "\(file) is too short to join after trimming."
        case let .outputExists(path):
            return "\(path) already exists."
        case let .encodingFailed(reason):
            return "Encoding the join failed: \(reason)"
        case let .writingFailed(reason):
            return "Writing the joined file failed: \(reason)"
        case let .invalidFile(reason):
            return "The file's structure is unexpected: \(reason)"
        }
    }
}
