import Foundation
import AppKit
import Combine

/// Looks at the GitHub releases of the project and offers a newer build.
final class Updater: ObservableObject {
    static let shared = Updater()
    @Published var status = ""
    @Published var latest: String?
    @Published var downloadURL: URL?
    @Published var pageURL: URL?
    @Published var busy = false

    /// "1.2.10" is newer than "1.2.9"; a leading "v" is ignored
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    func checkOnLaunch() {
        guard UserDefaults.standard.bool(forKey: K.autoCheckUpdates) else { return }
        let last = UserDefaults.standard.double(forKey: K.lastUpdateCheck)
        if Date().timeIntervalSince1970 - last < 20 * 3600 { return }
        check(manual: false)
    }

    func check(manual: Bool) {
        guard !busy, let url = URL(string: "https://api.github.com/repos/\(updateRepo)/releases/latest") else { return }
        busy = true
        if manual { status = "Checking…" }
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            var tag: String?, asset: URL?, page: URL?, message = ""
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let data, code == 200, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                tag = obj["tag_name"] as? String
                page = (obj["html_url"] as? String).flatMap(URL.init(string:))
                if let assets = obj["assets"] as? [[String: Any]] {
                    let zip = assets.first { (($0["name"] as? String) ?? "").lowercased().hasSuffix(".zip") } ?? assets.first
                    asset = (zip?["browser_download_url"] as? String).flatMap(URL.init(string:))
                }
            } else if code == 404 {
                message = "No release has been published yet."
            } else {
                message = "The update check did not work" + (error.map { ": \($0.localizedDescription)" } ?? " (HTTP \(code)).")
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: K.lastUpdateCheck)
                if let tag {
                    if Updater.isNewer(tag, than: appVersion) {
                        self.latest = tag; self.downloadURL = asset; self.pageURL = page
                        self.status = "Version \(tag) is available (you have \(appVersion))."
                        if !manual { PlayerController.shared.message = "Max Player \(tag) is available: Settings > Updates." }
                    } else {
                        self.latest = nil
                        self.status = "You have the latest version (\(appVersion))."
                    }
                } else { self.status = manual ? message : "" }
            }
        }.resume()
    }

    /// Downloads the release zip to Downloads and shows it in Finder.
    func download() {
        guard let u = downloadURL, !busy else { if let p = pageURL { NSWorkspace.shared.open(p) }; return }
        busy = true
        status = "Downloading…"
        URLSession.shared.downloadTask(with: u) { [weak self] tmp, _, error in
            var result: URL?
            if let tmp {
                let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
                let dest = dir.appendingPathComponent(u.lastPathComponent)
                try? FileManager.default.removeItem(at: dest)
                if (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil { result = dest }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if let result {
                    self.status = "Downloaded to Downloads: \(result.lastPathComponent). Quit Max Player, unzip it and replace the app."
                    NSWorkspace.shared.activateFileViewerSelecting([result])
                } else {
                    self.status = "The download did not work" + (error.map { ": \($0.localizedDescription)" } ?? ".")
                }
            }
        }.resume()
    }
}
