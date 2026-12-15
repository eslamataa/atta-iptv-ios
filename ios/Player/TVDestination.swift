import SwiftUI

enum TVInvitation {
    static func validate(_ raw:String,expires:Date?,now:Date = .now) throws -> NetworkCode {
        if let expires,expires <= now { throw Problem("invalid_qr") }
        let value = try NetworkCode.parse(raw)
        guard case .view = value else { throw Problem("invalid_qr") }
        return value
    }
}

/// This routes only the guest HLS URL issued by an ATTA hub. In particular there is no
/// fallback to a playlist URL, source username or provider token when the invitation expires.
@MainActor
struct TVDestination:View {
    static let shared = ATTATVRoute()
    @EnvironmentObject var app:Session
    @State private var showNotice = false
    @State private var pending = false
    @State private var failed = false
    @State private var task:Task<Void,Never>?
    private let code:String
    private let expires:Date?
    private let consumed:@MainActor () async -> Void
    init(code:String = "",expires:Date? = nil,consumed:@escaping @MainActor () async -> Void = {}) {
        self.code = code;self.expires = expires;self.consumed = consumed
    }
    private var route:ATTATVRoute { Self.shared }
    private func choose() {
        guard app.active,route.enable() else { failed = true;return }
        failed = false
        route.choose()
    }
    private func send() {
        guard !pending,!route.pending,route.connected,app.active else { return }
        failed = false;pending = true
        let owner = app.extraScope
        task = Task { @MainActor in
            defer { pending = false }
            do {
                let ticket = try TVInvitation.validate(code,expires:expires)
                let guest = try await ticket.join()
                try Task.checkCancellation()
                guard app.active,app.extraScope == owner,route.connected else { return }
                let address = try ticket.mediaURL(guest.url.absoluteString)
                let accepted = route.sendGuest(address)
                await consumed()
                if !accepted { failed = true }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
    var body:some View {
        TimelineView(.periodic(from:.now,by:1)) { mark in
            let available = (try? TVInvitation.validate(code,expires:expires,now:mark.date)) != nil
            VStack(alignment:.leading,spacing:10) {
                Button {
                    if route.active { choose() } else { showNotice = true }
                } label:{
                    HStack {
                        Image(systemName:route.connected ? "tv.fill":"tv")
                        VStack(alignment:.leading,spacing:3) {
                            Text("Google Cast").font(.headline)
                            Text(verbatim:route.connected ? route.receiver:app.t("Select a TV on Wi-Fi","اختار تلفزيون على الواي فاي"))
                                .font(.caption).lineLimit(2)
                        }
                        Spacer()
                        if route.pending || pending { ProgressView() }
                        else { Image(systemName:"chevron.forward") }
                    }.frame(minHeight:46)
                }.buttonStyle(.borderless).tint(Color.ice).disabled(pending || route.pending)
                if route.connected {
                    if available && !route.ownMedia {
                        Button { send() } label:{
                            Label(app.t("Send this broadcast to TV","ابعت البث ده للتلفزيون"),systemImage:"play.tv")
                        }.buttonStyle(BlueButton()).disabled(pending || route.pending)
                    } else if !route.ownMedia && !route.pending {
                        Text(app.t("Scan a viewing code or start Wi-Fi sharing in the player.","امسح كود مشاهدة أو ابدأ مشاركة الواي فاي من المشغّل."))
                            .font(.caption).foregroundStyle(Color.quiet)
                    }
                    if route.ownMedia {
                        HStack {
                            Button { route.toggle() } label:{
                                Label(route.paused ? app.t("Resume","استكمال"):app.t("Pause","إيقاف مؤقت"),systemImage:route.paused ? "play.fill":"pause.fill")
                            }
                            Button { route.stopVideo() } label:{ Label(app.t("Stop","إيقاف"),systemImage:"stop.fill") }
                        }.buttonStyle(.bordered)
                    }
                }
                if failed || route.result < 0 {
                    Text(app.t("Check the TV and use a fresh viewing code.","راجع التلفزيون وجرّب كود مشاهدة جديد."))
                        .font(.footnote).foregroundStyle(.orange)
                }
                if route.active {
                    Button(app.t("Disconnect Google Cast","فصل Google Cast")) {
                        task?.cancel();pending = false;failed = false;route.disconnect()
                    }.font(.callout).frame(minHeight:42).tint(Color.ice)
                }
            }
        }
        .alert(app.t("Use Google Cast?","تشغيل Google Cast؟"),isPresented:$showNotice) {
            Button(app.t("Choose TV","اختيار التلفزيون")) { choose() }
            Button(app.t("Cancel","إلغاء"),role:.cancel) {}
        } message:{
            Text(app.t("Google Cast finds TVs on your Wi-Fi. Google may process approximate location, diagnostics, performance and interactions. The TV receives a temporary local address. Guest video is not encrypted. Only share permitted media on trusted Wi-Fi.",
                       "Google Cast بيبحث عن الشاشات على الواي فاي. ممكن تعالج Google موقعك التقريبي وبيانات التشخيص والأداء والتفاعل. التلفزيون هيستلم رابط محلي مؤقت. بث الضيف مش مشفّر. شارك المحتوى المسموح فقط على شبكة موثوقة."))
        }.onDisappear { task?.cancel() }
    }
}
