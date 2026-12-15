import SwiftUI
import VisionKit
import Vision
import AVFoundation
import AVKit

struct ScannerCamera: UIViewControllerRepresentable {
    let complete: (String?) -> Void
    final class Delegate: NSObject, DataScannerViewControllerDelegate {
        let complete:(String?) -> Void
        var finished = false
        init(_ complete:@escaping (String?) -> Void) { self.complete = complete }
        func dataScanner(_ dataScanner:DataScannerViewController,didAdd addedItems:[RecognizedItem],allItems:[RecognizedItem]) {
            for item in addedItems {
                guard !finished, case .barcode(let code) = item,let value = code.payloadStringValue else { continue }
                finished = true
                dataScanner.stopScanning()
                complete(value)
                return
            }
        }
        func dataScanner(_ dataScanner:DataScannerViewController,becameUnavailableWithError error:DataScannerViewController.ScanningUnavailable) {
            if !finished { finished = true; complete(nil) }
        }
    }
    func makeCoordinator() -> Delegate { Delegate(complete) }
    func makeUIViewController(context:Context) -> DataScannerViewController {
        let view = DataScannerViewController(recognizedDataTypes:[.barcode(symbologies:[.qr])],qualityLevel:.balanced,recognizesMultipleItems:false,
                                              isHighFrameRateTrackingEnabled:false,isHighlightingEnabled:true)
        view.delegate = context.coordinator
        DispatchQueue.main.async {
            do { try view.startScanning() } catch { complete(nil) }
        }
        return view
    }
    func updateUIViewController(_ vc:DataScannerViewController,context:Context) {}
    static func dismantleUIViewController(_ vc:DataScannerViewController,coordinator:Delegate) {
        coordinator.finished = true
        vc.stopScanning()
        vc.delegate = nil
    }
}

struct AirPlayPicker: UIViewRepresentable {
    var tint: UIColor = .white
    func makeUIView(context:Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.activeTintColor = .systemCyan
        view.tintColor = tint
        return view
    }
    func updateUIView(_ view:AVRoutePickerView,context:Context) { view.tintColor = tint }
}

struct RelayStatus: View {
    @EnvironmentObject var app: Session
    @ObservedObject var agent: TransferCoordinator
    var description:String {
        switch agent.status {
        case "waiting":app.t("Waiting for the other device to accept.","في انتظار موافقة الجهاز الآخر.")
        case "accept":app.t("Waiting for the first stream to close.","بنستنى إغلاق البث على الجهاز الأول.")
        case "done":app.t("Playback transferred.","تم نقل المشاهدة.")
        case "busy":app.t("The connection is busy. Waiting for a free slot.","الاتصال مشغول. ننتظر توفر اتصال.")
        case "failed":app.t("Transfer ended. Check both devices and try again.","انتهت المحاولة. راجع الجهازين وحاول تاني.")
        default:""
        }
    }
    var body: some View {
        HStack {
            Circle().fill(agent.connected ? Color.mint:.orange).frame(width:9,height:9)
            Text(agent.connected ? app.t("Desktop connected","الكمبيوتر متصل"):app.t("Waiting for desktop","في انتظار الكمبيوتر"))
            if !description.isEmpty { Text(description).foregroundStyle(Color.ice) }
        }.font(.footnote.weight(.medium))
    }
}

struct DevicesPage: View {
    @EnvironmentObject var app: Session
    @ObservedObject var agent: TransferCoordinator
    @State private var section = 0
    @State private var scan = false
    @State private var raw = ""
    @State private var source: UUID?
    @State private var name = "ATTA iOS"
    @State private var result = ""
    @State private var disconnect = false
    @State private var consent = false
    private var selection: UUID? { source ?? app.library.activeSource ?? app.library.collections.first?.id }
    private var scanningAvailable: Bool { DataScannerViewController.isSupported }
    private func camera() {
        Task {
            guard scanningAvailable,await AVCaptureDevice.requestAccess(for:.video), DataScannerViewController.isAvailable else {
                result = app.t("Camera unavailable. Paste an ATTA link instead.","الكاميرا غير متاحة. الصق الرابط يدويًا.")
                return
            }
            scan = true
        }
    }
    private func handle(_ input:String) {
        app.notice = ""; result = ""
        do {
            let code = try NetworkCode.parse(input)
            raw = input
            switch code {
            case .pair: section = 2
            case .view: section = 0
            }
        } catch { raw = ""; app.show(error) }
    }
    private func connect() {
        let input = raw, selected = selection, pairing = section == 2
        Task { await app.perform {
            let code = try NetworkCode.parse(input)
            switch code {
            case .view:
                guard app.allow(.broadcast) else {return}
                guard !pairing else { throw Problem("invalid_qr") }
                let channel = try await code.join()
                raw = ""
                app.openTitle(channel,within:[channel])
            case .pair:
                guard pairing, let selected, consent else { throw Problem("invalid_qr") }
                try await app.pair(code,source:selected,label:name)
                raw = ""
                result = app.t("Linked. Sync when you are ready.","تم الربط. ابدأ المزامنة وقت ما تحب.")
            }
        } }
    }
    private var entry:some View {
        VStack(alignment:.leading,spacing:13) {
            if scanningAvailable {
                Button { camera() } label:{ Label(app.t("Scan QR code","مسح رمز QR"),systemImage:"qrcode.viewfinder") }.buttonStyle(BlueButton(plain:true))
            }
            SecureField(app.t("Paste the one-use link","الصق رابط الاستخدام الواحد"),text:$raw).field().privacySensitive()
            Button(section == 2 ? app.t("Link this profile","ربط هذا الملف"):app.t("Join broadcast","مشاهدة البث")) { connect() }
                .buttonStyle(BlueButton()).disabled(raw.isEmpty || (section == 2 && (selection == nil || !consent)))
        }
    }
    @ViewBuilder private var pairPanel:some View {
        if let link = app.library.link {
            if app.active { RelayStatus(agent:agent) } else { ProInvitation(feature:.handoff) }
            if let list = app.library.collections.first(where:{ $0.id == link.source }) {
                Label(list.name,systemImage:"rectangle.stack.fill").font(.headline)
            }
            if let synced = link.synced {
                Text(app.t("Last sync  ","آخر مزامنة  ")+synced.formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(Color.quiet)
            }
            Button { Task { await app.perform {
                let count = try await app.syncDesktop()
                result = app.t("Matched titles  ","العناوين المطابقة  ")+count.formatted()
            } } } label:{ Label(app.t("Sync favorites & watch history","مزامنة المفضلة وتقدم المشاهدة"),systemImage:"arrow.triangle.2.circlepath") }.buttonStyle(BlueButton())
            Button { Task { await app.perform {
                let ms = try await link.health()
                result = app.t("Desktop responded in ","استجابة الكمبيوتر في ")+TimeLabel.isolated("\(ms) ms")
            } } } label:{ Label(app.t("Check connection","فحص الاتصال"),systemImage:"waveform.path.ecg") }.buttonStyle(BlueButton(plain:true))
            ForEach(agent.peers) { peer in
                Label(peer.name,systemImage:peer.playing ? "play.circle.fill":"desktopcomputer").foregroundStyle(Color.ice)
            }
            Button(app.t("Unlink desktop","فصل الربط"),role:.destructive) { disconnect = true }.frame(minHeight:44)
        } else {
            Text(app.t("On your computer, choose Devices & sharing → Link & sync. Pick the matching source here. Scan the pairing QR shown on your own computer.",
                       "من «الأجهزة والمشاركة» على الكمبيوتر اختر «الربط والمزامنة». حدّد المصدر المطابق هنا وامسح رمز الربط اللي ظاهر على كمبيوترك."))
            if app.library.collections.isEmpty {
                Button(app.t("Add a source first","أضف مصدرًا أولًا")) { app.route = .provider }.buttonStyle(BlueButton())
            } else {
                TextField(app.t("Device name","اسم الجهاز"),text:$name).field()
                Picker(app.t("Source","المصدر"),selection:Binding(get:{selection},set:{source = $0})) {
                    ForEach(app.library.collections) { list in Text(list.name).tag(Optional(list.id)) }
                }.pickerStyle(.menu)
                Toggle(app.t("Allow this computer to match titles, receive progress and offer playback transfers. Sync only merges unique matches. Passwords and AI keys stay on this device.",
                             "اسمح للكمبيوتر بمطابقة العناوين واستلام تقدم المشاهدة وطلب نقل التشغيل. تدمج المزامنة التطابقات الفريدة فقط. لا تتم مشاركة كلمات السر أو مفاتيح الذكاء الاصطناعي."),isOn:$consent).font(.callout)
                entry
            }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            Picker(app.t("Sharing","المشاركة"),selection:$section) {
                Text(app.t("Receive","استقبال")).tag(0)
                Text(app.t("Send","إرسال")).tag(1)
                Text(app.t("Link & sync","ربط ومزامنة")).tag(2)
            }.pickerStyle(.segmented)
            Text(app.t("Use trusted Wi-Fi. A viewing code grants temporary playback. A pairing code links your profile until you unlink it.",
                       "استخدم واي فاي موثوق. رمز المشاهدة مؤقت. رمز الربط يربط ملفك بالكمبيوتر لحين فصله.")).foregroundStyle(Color.quiet).font(.footnote)
            if !result.isEmpty { Text(verbatim:result).foregroundStyle(Color.ice).font(.callout) }
            VStack(alignment:.leading,spacing:16) {
                if section == 2 { pairPanel }
                else if !app.active { ProInvitation(feature:.broadcast) }
                else if section == 0 {
                    Label(app.t("Watch a shared stream","مشاهدة بث مشترك"),systemImage:"rectangle.connected.to.line.below").font(.title3.bold())
                    Text(app.t("Use the viewing QR from Send. The video travels on your local network. Pause, resume or jump to live from the player.",
                               "استخدم رمز المشاهدة من «إرسال». الفيديو يُنقل عبر الشبكة المحلية. أوقفه مؤقتًا أو استكمل أو عُد للمباشر من المشغل."))
                    entry
                    TVDestination(code:raw) { raw = "" }
                } else {
                    HStack {
                        Label("AirPlay",systemImage:"airplayvideo").font(.title3.bold())
                        Spacer()
                        AirPlayPicker().frame(width:56,height:48)
                    }
                    TVDestination()
                    Text(app.t("Start a video and tap the sharing icon to choose AirPlay, send a broadcast through a linked desktop, or hand off playback to a matching device.",
                               "شغّل فيديو واضغط رمز المشاركة لاختيار AirPlay أو إرسال بث عبر الكمبيوتر المرتبط أو نقل التشغيل لجهاز عنده نفس العنوان."))
                    if app.library.link != nil { RelayStatus(agent:agent) }
                    Button(app.library.link == nil ? app.t("Link a desktop","اربط الكمبيوتر"):app.t("Connection details","تفاصيل الربط")) { section = 2 }.buttonStyle(BlueButton())
                }
            }.panel()
        }.confirmationDialog(app.t("Remove this link?","فصل هذا الربط؟"),isPresented:$disconnect,titleVisibility:.visible) {
            Button(app.t("Unlink","فصل"),role:.destructive) {
                Task { await app.perform { try await app.disconnectDesktop(); result = ""; consent = false } }
            }
        }.fullScreenCover(isPresented:$scan) {
            ZStack(alignment:.topTrailing) {
                ScannerCamera { value in
                    scan = false
                    if let value { handle(value) } else { app.notice = "invalid_qr" }
                }.ignoresSafeArea()
                Button(app.t("Cancel","إلغاء")) { scan = false }.padding().background(.regularMaterial,in:.capsule).padding()
            }
        }
    }
}
