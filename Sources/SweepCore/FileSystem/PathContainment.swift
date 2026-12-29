import Foundation

/// Compares paths by their bytes, as the file system does. Swift joins "/" with a combining character
/// after it, so `hasPrefix(folder + "/")` misses a file whose name starts with one.
enum PathContainment {
    /// True for anything below `folder`, at any depth, but not for `folder` itself.
    static func isInside(_ path: String, folder: String) -> Bool {
        let path = normalized(path), folder = normalized(folder)
        let prefix = folder.utf8.last == separator ? folder : folder + "/"
        return path.utf8.count > prefix.utf8.count && path.utf8.starts(with: prefix.utf8)
    }

    static func components(of path: String) -> [String] {
        path.utf8.split(separator: separator).map { String(decoding: $0, as: UTF8.self) }
    }

    private static let separator = UInt8(ascii: "/")

    /// "é" can be stored as one character or as two. APFS treats both as the same name.
    private static func normalized(_ path: String) -> String { path.precomposedStringWithCanonicalMapping }
}
