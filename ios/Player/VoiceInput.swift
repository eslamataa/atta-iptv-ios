import SwiftUI
@preconcurrency import AVFoundation
@preconcurrency import Speech

// Keep Apple audio objects on their own queues. Only immutable text is handed back to the UI.
private final class VoiceBuffer:@unchecked Sendable {
    let request:SFSpeechAudioBufferRecognitionRequest
    private let lock = NSLock()
    private var closed = false
    init() {
        request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .search
    }
    func append(_ buffer:AVAudioPCMBuffer) {
        lock.lock();defer { lock.unlock() }
        if !closed { request.append(buffer) }
    }
    func finish() {
        lock.lock();defer { lock.unlock() }
        if !closed { closed = true;request.endAudio() }
    }
}

@MainActor
private final class VoiceQuery:ObservableObject {
    @Published var pending = false
    @Published var listening = false
    @Published var hint = ""
    private var source:AVAudioEngine?
    private var capture:SFSpeechRecognitionTask?
    private var recognizer:SFSpeechRecognizer?
    private var data:VoiceBuffer?
    private var launch:Task<Void,Never>?
    private var timeout:Task<Void,Never>?
    private var id = UUID()
    private var sessionActive = false
    private var startCategory:AVAudioSession.Category = .soloAmbient
    private var startMode:AVAudioSession.Mode = .default
    private var startOptions:AVAudioSession.CategoryOptions = []

    func use(ar:Bool,found:@escaping (String)->Void) {
        if listening || pending { stop();return }
        let value = UUID()
        id = value
        let locales = ar ? ["ar_EG","ar_SA","ar_AE"]:["en_US","en_GB"]
        guard let speech = locales.compactMap({ SFSpeechRecognizer(locale:Locale(identifier:$0)) })
            .first(where:{ $0.isAvailable && $0.supportsOnDeviceRecognition }) else {
            hint = ar ? "الإملاء المحلي مش متاح للغة دي على الجهاز. جرّب الكتابة أو زر الإملاء في لوحة المفاتيح.":"On-device recognition is unavailable for this language. Type or use keyboard dictation."
            return
        }
        pending = true
        launch = Task { [weak self] in
            let authorized:Bool = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { permission in continuation.resume(returning:permission == .authorized) }
            }
            guard let self,id == value,!Task.isCancelled else { return }
            let audioAllowed:Bool
            if authorized { audioAllowed = await AVAudioApplication.requestRecordPermission() }
            else { audioAllowed = false }
            guard id == value,!Task.isCancelled else { return }
            guard audioAllowed else {
                hint = ar ? "فعّل إذن الميكروفون والتعرّف على الكلام للبحث الصوتي من الإعدادات.":"Allow Microphone and Speech Recognition in Settings for voice search."
                stop();return
            }
            do {
                guard speech.isAvailable,speech.supportsOnDeviceRecognition else { throw Problem("voice") }
                let session = AVAudioSession.sharedInstance()
                startCategory = session.category;startMode = session.mode;startOptions = session.categoryOptions
                try session.setCategory(.record,mode:.measurement)
                sessionActive = true
                try session.setActive(true)
                let engine = AVAudioEngine()
                let buffer = VoiceBuffer()
                let input = engine.inputNode
                let format = input.outputFormat(forBus:0)
                guard format.sampleRate > 0,format.channelCount > 0 else { throw Problem("voice") }
                input.installTap(onBus:0,bufferSize:1024,format:format) { samples,_ in buffer.append(samples) }
                source = engine;data = buffer;recognizer = speech
                capture = speech.recognitionTask(with:buffer.request) { [weak self] result,error in
                    let text = String((result?.bestTranscription.formattedString ?? "").prefix(380))
                    let final = result?.isFinal == true || error != nil
                    Task { @MainActor in
                        guard let self,self.id == value else { return }
                        if !text.isEmpty { found(text) }
                        if final { self.stop() }
                    }
                }
                engine.prepare();try engine.start()
                listening = true;pending = false
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for:.seconds(12)) } catch { return }
                    if self?.id == value { self?.stop() }
                }
            } catch {
                stop()
                hint = ar ? "تعذّر تشغيل البحث الصوتي. جرّب الكتابة.":"Voice input is unavailable. You can still type."
            }
        }
    }
    func stop() {
        id = UUID()
        launch?.cancel();launch = nil;timeout?.cancel();timeout = nil
        source?.stop();source?.inputNode.removeTap(onBus:0);source = nil
        data?.finish();data = nil
        capture?.cancel();capture = nil;recognizer = nil
        if sessionActive {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false,options:.notifyOthersOnDeactivation)
            try? session.setCategory(startCategory,mode:startMode,options:startOptions)
            sessionActive = false
        }
        listening = false;pending = false
    }
}

struct VoiceInput:View {
    @EnvironmentObject var app:Session
    @Environment(\.scenePhase) private var phase
    @Binding var text:String
    @StateObject private var voice = VoiceQuery()
    var body:some View {
        Button { voice.use(ar:app.arabic) { text = $0 } } label:{
            Group {
                if voice.pending { ProgressView().controlSize(.small) }
                else { Image(systemName:voice.listening ? "stop.circle.fill":"mic.fill").font(.headline) }
            }.foregroundStyle(voice.listening ? Color.red:Color.ice)
                .frame(width:44,height:44).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(voice.listening ? app.t("Stop listening","إيقاف الاستماع"):app.t("Voice search on this device","بحث صوتي على الجهاز"))
            .onDisappear { voice.stop() }
            .onChange(of:phase) { _,state in if state == .background { voice.stop() } }
            .onChange(of:app.playing?.id) { _,_ in voice.stop() }
            .onChange(of:app.route?.id) { _,_ in voice.stop() }
            .alert(app.t("Voice search","بحث صوتي"),isPresented:Binding(get:{!voice.hint.isEmpty},set:{ if !$0 { voice.hint = "" } })) {
                Button(app.t("OK","تمام"),role:.cancel) { voice.hint = "" }
            } message:{ Text(verbatim:voice.hint) }
    }
}
