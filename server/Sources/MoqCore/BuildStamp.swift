// Release builds overwrite this file with scripts/stamp-build-info.sh before compiling.
// Source builds keep both values nil and report themselves as unreleased.

/// The release a binary was built from, shared by `moqserver`, `moq-author` and `moq-mcp`.
public enum BuildStamp {
    /// The release tag (bare SemVer), or `nil` for a build from source.
    public static let version: String? = nil
    /// The commit a release was built from, or `nil` for a build from source.
    public static let commit: String? = nil
}
