import Foundation

/// The project a command runs in: the nearest parent of `cwd` holding `.git`, else `cwd` itself.
public struct Project: Sendable, Equatable {
    /// The root, with symlinks resolved.
    public let root: String

    /// The root folder's name, shown in banners.
    public var name: String { PathTools.lastComponent(root) }

    public init(root: String) {
        self.root = root
    }

    /// Finds the project of a working directory.
    public static func detect(cwd: String, fileSystem: some FileSystemProbe) -> Project {
        let start: String = PathTools.resolve(PathTools.normalize(cwd), in: fileSystem)
        var candidate: String = start
        while true {
            if fileSystem.kind(of: candidate == "/" ? "/.git" : candidate + "/.git") != nil {
                return Project(root: candidate)
            }
            if candidate == "/" { return Project(root: start) }
            candidate = PathTools.parent(of: candidate)
        }
    }
}
