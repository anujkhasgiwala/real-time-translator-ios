import Foundation
import Testing
import TranslatorCore

@Suite struct ProvisioningProfileTests {
    /// Binary bytes around an XML property list, like the CMS envelope Xcode embeds.
    private func envelope(_ plist: String) -> Data {
        Data([0x30, 0x80, 0x06, 0x09, 0x2A, 0x86]) + Data(plist.utf8) + Data([0xA0, 0x82, 0x00, 0x00, 0x31, 0x00])
    }

    private func plist(_ body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \(body)
        </dict>
        </plist>
        """
    }

    @Test func readsTheExpirationDate() throws {
        let data = envelope(plist("""
            <key>Name</key><string>iOS Team Provisioning Profile: com.example.translator</string>
            <key>ExpirationDate</key><date>2026-11-24T00:44:33Z</date>
            """))
        let profile = try #require(ProvisioningProfile(data: data))
        #expect(profile.expiration == ISO8601DateFormatter().date(from: "2026-11-24T00:44:33Z"))
    }

    @Test func isNilWithoutAPropertyList() {
        #expect(ProvisioningProfile(data: Data([0x30, 0x80, 0x01, 0x02])) == nil)
        #expect(ProvisioningProfile(data: Data()) == nil)
    }

    @Test func isNilWithoutAnExpirationDate() {
        #expect(ProvisioningProfile(data: envelope(plist("<key>Name</key><string>x</string>"))) == nil)
    }

    @Test func isNilWhenThePropertyListIsCutOff() {
        let cut = plist("<key>ExpirationDate</key><date>2026-11-24T00:44:33Z</date>")
            .replacingOccurrences(of: "</plist>", with: "")
        #expect(ProvisioningProfile(data: envelope(cut)) == nil)
    }

    @Test func warnsOnlyInTheLastTwoDays() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let hour: TimeInterval = 3600
        func warning(_ left: TimeInterval) -> String? {
            ProvisioningProfile(expiration: now + left).warning(now: now)
        }
        #expect(warning(48 * hour) == nil)
        #expect(warning(48 * hour - 1)?.hasPrefix("Translator stops opening in 1 day.") == true)
        #expect(warning(24 * hour)?.hasPrefix("Translator stops opening in 1 day.") == true)
        #expect(warning(24 * hour - 1)?.hasPrefix("Translator stops opening in 23 hours.") == true)
        #expect(warning(hour + 1)?.hasPrefix("Translator stops opening in 1 hour.") == true)
        #expect(warning(hour - 1)?.hasPrefix("Translator stops opening in under an hour.") == true)
        #expect(warning(0)?.hasPrefix("Translator's signature ran out") == true)
        #expect(warning(-5 * hour)?.hasPrefix("Translator's signature ran out") == true)
    }

    @Test func everyWarningSaysHowToRenew() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        for left: TimeInterval in [47 * 3600, 5 * 3600, 60, -60] {
            let text = ProvisioningProfile(expiration: now + left).warning(now: now)
            #expect(text?.hasSuffix("so it can renew the signature.") == true)
        }
    }
}
