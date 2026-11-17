import Foundation

/// When the app's signature runs out, read from its `embedded.mobileprovision`.
///
/// A free Apple ID signs the app for 7 days. After that iOS won't open it until it's
/// installed again with a new profile, which `scripts/renew.sh` does from the Mac.
public struct ProvisioningProfile: Sendable, Equatable {
    public let expiration: Date

    public init(expiration: Date) {
        self.expiration = expiration
    }

    /// Reads a profile file: a signed CMS envelope around an XML property list. The
    /// property list is found by its markers. The envelope's signature isn't checked,
    /// which iOS did when it installed the app.
    public init?(data: Data) {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil
              ) as? [String: Any],
              let expiration = plist["ExpirationDate"] as? Date
        else { return nil }
        self.expiration = expiration
    }

    /// How long before the signature runs out the warning shows.
    public static let warningLead: TimeInterval = 2 * 24 * 3600

    /// A warning for the Start screen in the signature's last 2 days and after it ran out,
    /// or nil before then.
    public func warning(now: Date) -> String? {
        let left = expiration.timeIntervalSince(now)
        guard left < Self.warningLead else { return nil }
        let renew = "Connect your iPhone to your Mac, by cable or on the same Wi-Fi, so it can renew the signature."
        guard left > 0 else {
            return "Translator's signature ran out, so it won't open again once it's closed. \(renew)"
        }
        let when: String
        if left < 3600 {
            when = "in under an hour"
        } else if left < 24 * 3600 {
            let hours = Int(left / 3600)
            when = hours == 1 ? "in 1 hour" : "in \(hours) hours"
        } else {
            when = "in 1 day"
        }
        return "Translator stops opening \(when). \(renew)"
    }
}
