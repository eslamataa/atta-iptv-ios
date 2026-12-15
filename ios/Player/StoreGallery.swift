#if DEBUG && targetEnvironment(simulator)
import UIKit
// Simulator-only. Exercise the actual HTTPS registration, linking, encrypted
// library and account-deletion paths with generated credentials. No test grants.
@MainActor
extension Session {
    func recordGeometry() {
        guard let window = WideScreen.scene else { return }
        let rotation:Int
        switch window.interfaceOrientation {
        case .landscapeLeft:rotation = 90
        case .landscapeRight:rotation = 270
        case .portraitUpsideDown:rotation = 180
        default:rotation = 0
        }
        try? Data(String(rotation).utf8).write(to:URL.documentsDirectory.appending(path:"FrameOrientation"),options:.atomic)
    }
    func captureGallery() async {
        guard ProcessInfo.processInfo.environment["ATTA_GALLERY"] == "1", !hasSession,
              !hasLink, !active, !starting else { return }
        let directory = URL.documentsDirectory
        func marker(_ name: String) -> URL { directory.appending(path:"Gallery-"+name) }
        func write(_ name: String) {
            try? Data("ok".utf8).write(to:marker(name),options:.atomic)
        }
        func take(_ name: String) async throws {
            try await Task.sleep(for:.seconds(name.hasSuffix("library") ? 4:2))
            guard hasSession,active,backup.isEmpty,notice.isEmpty else { throw Problem("gallery") }
            recordGeometry();write(name)
            for _ in 0..<140 {
                if FileManager.default.fileExists(atPath:marker(name+"-done").path) { return }
                try await Task.sleep(for:.milliseconds(200))
            }
            throw Problem("timeout")
        }
        let password = UUID().uuidString.lowercased()
        var complete = false
        do {
            try await authenticate("register",handle:"gallery"+UUID().uuidString.prefix(10).lowercased(),password:password,recovery:"")
            guard !backup.isEmpty,account?.trialEnd == nil else { throw Problem("register") }
            backup = ""
            try await enter()
            guard active, library.collections.isEmpty else { throw Problem("activation") }
            for lang in ["en","ar"] {
                arabic = lang == "ar"
                try await addSamples()
                let entries = library.channels
                guard entries.count == 5,entries.allSatisfy({ $0.logo?.host == "attaiptv.com" }) else { throw Problem("art") }
                try await star(entries[0])
                try await star(entries[3])
                try await star(entries[4])
                try await take(lang+"-library")
                NotificationCenter.default.post(name:.init("ATTAStoreShelf"),object:"favorites")
                try await take(lang+"-favorites")
                NotificationCenter.default.post(name:.init("ATTAStoreShelf"),object:"all")
                galleryPlayerReady = false
                openTitle(entries[0],within:entries)
                for _ in 0..<130 {
                    if galleryPlayerReady { break }
                    try await Task.sleep(for:.milliseconds(200))
                }
                guard playing?.id == entries[0].id,galleryPlayerReady else { throw Problem("media") }
                try await take(lang+"-player")
                playing = nil
                try await Task.sleep(for:.milliseconds(900))
                route = .ask(entries[0])
                try await take(lang+"-ask")
                route = nil
                try await Task.sleep(for:.milliseconds(850))
                route = .discover
                try await take(lang+"-discover")
                route = nil
                try await Task.sleep(for:.milliseconds(850))
                guard let list = library.collections.first else { throw Problem("list") }
                try await removeCollection(list.id)
            }
            complete = true
        } catch {
            complete = false
            playing = nil;route = nil
        }
        if account != nil {
            for _ in 0..<3 {
                do { try await deleteAccount(password:password);break }
                catch { try? await Task.sleep(for:.seconds(2)) }
            }
        }
        write(complete && !hasLink && !hasSession && !active ? "finished":"failed")
    }
}
#endif
