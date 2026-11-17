import Foundation
import TranslatorCore

/// The profile this copy of the app was installed with. A free Apple ID's lasts 7 days;
/// on the Mac, `scripts/renew.sh` installs a new one before then.
enum Signing {
    /// Nil without a profile, as in the Simulator.
    static let profile: ProvisioningProfile? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return ProvisioningProfile(data: data)
    }()

    /// When the signature runs out, for Settings and the launch log.
    static var expirationText: String? {
        profile?.expiration.formatted(date: .abbreviated, time: .shortened)
    }

    /// A "[perf]" line saying when the signature runs out.
    static func noteAtLaunch() {
        PerfLog.note(expirationText.map { "signed until \($0)" } ?? "no provisioning profile")
    }
}
