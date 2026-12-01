import Foundation

extension FileManager {
    /// True when `path` names a file, not a folder, and this process can read it.
    func isReadableRegularFile(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue && isReadableFile(atPath: path)
    }

    /// True when `path` names a folder.
    func isDirectory(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

extension Data {
    /// True when the data holds a zero byte near its start: binary, not text in any charset Bee reads.
    var looksBinary: Bool { prefix(1024).contains(0) }
}
