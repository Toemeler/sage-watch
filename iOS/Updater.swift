import Foundation
import UIKit

/// Over-the-air updates for the test build: the newest CI release on GitHub, installed through SideStore's
/// install link (it downloads, re-signs and replaces the app; the app's data stays). The watch app follows by itself.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    @Published private(set) var latestBuild: Int?
    @Published private(set) var latestURL: URL?
    @Published private(set) var status: String?
    @Published private(set) var checking = false

    static let repo = "Toemeler/sage-watch"

    var installedBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    var updateAvailable: Bool { (latestBuild ?? 0) > installedBuild && latestURL != nil }

    /// the newest release ("v0.5.0-build.150") and its Sage.ipa
    func check() async {
        checking = true
        defer { checking = false }
        guard let api = URL(string: "https://api.github.com/repos/\(Self.repo)/releases?per_page=5") else { return }
        var request = URLRequest(url: api)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let releases = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                status = "GitHub answered without releases."
                return
            }
            var best: (Int, URL)?
            for r in releases {
                guard let tag = r["tag_name"] as? String, let build = Self.build(ofTag: tag),
                      let assets = r["assets"] as? [[String: Any]],
                      // named after the bundle id: SideStore checks the file name against the app it installs
                      let ipa = assets.first(where: { ($0["name"] as? String) == "dev.sage.companion.ipa" }),
                      let link = ipa["browser_download_url"] as? String, let url = URL(string: link) else { continue }
                if best.map({ build > $0.0 }) ?? true { best = (build, url) }
            }
            latestBuild = best?.0
            latestURL = best?.1
            if let b = best?.0 {
                status = b > installedBuild ? "Build \(b) is ready (installed: \(installedBuild))." : "Up to date (build \(installedBuild))."
            } else {
                status = "No release with Sage.ipa found."
            }
        } catch {
            status = "Update check failed: \(error.localizedDescription)"
        }
    }

    /// hands the IPA link to SideStore (AltStore as a fallback)
    func install() {
        guard let ipa = latestURL else { return }
        let encoded = ipa.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ipa.absoluteString
        let links = ["sidestore://install?url=\(encoded)", "altstore://install?url=\(encoded)"].compactMap(URL.init(string:))
        Task {
            for link in links {
                if await UIApplication.shared.open(link) {
                    status = "Opened SideStore: it installs build \(latestBuild ?? 0) and keeps your data."
                    return
                }
            }
            status = "SideStore did not open. Is it installed?"
        }
    }

    /// "v0.5.0-build.150" -> 150
    nonisolated static func build(ofTag tag: String) -> Int? {
        guard let r = tag.range(of: "build.") else { return nil }
        return Int(tag[r.upperBound...])
    }
}
