import Foundation

/// The app group that the app and its share extension share on iOS, where the extension leaves
/// the links shared to Dolphin and both keep the download options.
///
/// Its identifier is the one in the entitlements files, `group.dev.ettlin.nicolas.dolphin`, in
/// builds that Apple signs: from Xcode, TestFlight and AltStore PAL. AltStore Classic (and
/// SideStore, which is built on it) installs the app with the user's own Apple ID instead. Bundle
/// IDs and app group IDs are unique across all teams, so it registers its own, with the user's team
/// ID added, such as `dev.ettlin.nicolas.dolphin.ABCDE12345` and
/// `group.dev.ettlin.nicolas.dolphin.ABCDE12345`, signs the app with those, and lists the groups in
/// the Info.plist of the app and of each extension, as `ALTAppGroups`. With the original identifier,
/// `containerURL(forSecurityApplicationGroupIdentifier:)` would find no container there, and the
/// share extension would have nowhere to leave links.
///
/// So the identifier is, in order: the group AltStore lists, the group in the provisioning profile
/// embedded in the bundle (which development builds and other ways of sideloading have, and App
/// Store builds don't), or the original.
nonisolated enum AppGroup {
    static let original = "group.dev.ettlin.nicolas.dolphin"

    static let identifier: String = {
        if let groups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
           let group = matching(groups) {
            return group
        }
        if let groups = provisionedGroups(), let group = matching(groups) {
            return group
        }
        return original
    }()

    /// The group that stands for the original among a bundle's groups: the original itself, or
    /// else the shortest that contains it, as AltStore picks a group for a file provider.
    static func matching(_ groups: [String]) -> String? {
        if groups.contains(original) {
            return original
        }
        return groups.filter { $0.contains(original) }.min { $0.count < $1.count }
    }

    /// The app groups that the provisioning profile embedded in the bundle allows, if it has one.
    /// The profile is a signed message (CMS) whose content is a property list in XML.
    private static func provisionedGroups() -> [String]? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.endIndex),
              let profile = try? PropertyListSerialization.propertyList(
                  from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let entitlements = profile["Entitlements"] as? [String: Any]
        else { return nil }
        return entitlements["com.apple.security.application-groups"] as? [String]
    }
}
