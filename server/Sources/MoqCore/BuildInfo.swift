/// How a binary names the release it was built from.
public enum BuildInfo {
    /// What `--version` prints: the release and a short commit, or `unreleased build`.
    public static var versionDescription: String {
        guard let version = BuildStamp.version else { return "unreleased build" }
        guard let commit = BuildStamp.commit else { return version }
        return "\(version) (\(commit.prefix(12)))"
    }
}
