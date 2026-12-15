import SwiftUI

struct AISettings: View {
    @EnvironmentObject var app: Session
    @State private var target: ModelRoute = .gemini
    @State private var secret = ""
    @State private var model = ""
    @State private var saved = false
    @State private var message = ""
    @State private var consent = false
    @State private var testing = false
    @State private var removal = false
    private var mode: ModelRoute { ModelRoute(rawValue:app.library.settings.aiMode) ?? .local }
    private var allowed: Bool { app.library.settings.aiAllowed.contains(target.rawValue) }
    private func reload() {
        message = ""
        secret = ""
        consent = allowed
        saved = ((try? target.read(app.mediaScope)) ?? "").isEmpty == false
        model = app.library.settings.aiModels?[target.rawValue] ?? target.defaultModel
    }
    private func update(_ edit:@escaping (inout WatchSettings)->Void) {
        Task { await app.perform { try await app.updatePreferences(edit) } }
    }
    private func save() {
        let provider = target, value = secret.trimmingCharacters(in:.whitespacesAndNewlines),currentModel = model
        let approved = consent
        Task { await app.perform {
            guard provider.valid(currentModel),saved || !value.isEmpty else { throw Problem("ai") }
            let scope = app.mediaScope
            if !value.isEmpty { try provider.setKey(value,scope:scope) }
            try await app.updatePreferences { prefs in
                prefs.aiAllowed.removeAll { $0 == provider.rawValue }
                if approved { prefs.aiAllowed.append(provider.rawValue) }
                if !approved && prefs.aiMode == provider.rawValue { prefs.aiMode = "local" }
                var models = prefs.aiModels ?? [:]
                models[provider.rawValue] = currentModel
                prefs.aiModels = models
            }
            await AssistantEngine.shared.reset(scope)
            reload()
            message = approved ? app.t("Saved. Select this service or Automatic above.","تم الحفظ. اختر الخدمة أو التلقائي من أعلى."):app.t("Saved with network access off.","تم الحفظ مع إيقاف الإرسال.")
        } }
    }
    private func test() {
        guard app.allow(.ai) else {return}
        guard allowed,saved,!testing else { return }
        let provider = target
        testing = true
        message = ""
        Task {
            defer { testing = false }
            do {
                let verified = app.library.settings.aiModels?[provider.rawValue] ?? provider.defaultModel
                guard let key = try provider.read(app.mediaScope) else { throw Problem("ai") }
                let request = try provider.request(key:key,model:verified,prompt:"Reply with OK.")
                guard let obj = try await MediaHTTP.json(request,limit:1_500_000) as? JSONObject else { throw Problem("ai") }
                _ = try provider.parse(obj)
                message = app.t("Connection verified. No title was sent.","تم التحقق من الاتصال بدون إرسال اسم أي عمل.")
            } catch { message = app.t("Test failed. Check the saved key, model and quota.","تعذّر الاختبار. راجع المفتاح المحفوظ والنموذج والرصيد.") }
        }
    }
    private var providerForm: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(app.t("Connect your service","اربط خدمتك")).font(.headline)
            Picker(app.t("Service","الخدمة"),selection:$target) {
                ForEach(ModelRoute.cloud) { value in Text(verbatim:value.name(app.arabic)).tag(value) }
            }.pickerStyle(.menu)
            Text(app.t("Your own key is stored in this device’s Keychain for this profile. Your provider may charge for requests. No key ships with the app.",
                       "مفتاحك يُحفظ لهذا الملف في سلسلة مفاتيح الجهاز. قد تحسب خدمتك رسوم استخدام. التطبيق ييجي من غير أي مفاتيح.")).font(.footnote).foregroundStyle(Color.quiet)
            SecureField(saved ? app.t("Saved • Enter a replacement","محفوظ • أدخل بديلًا"):app.t("API key","مفتاح API"),text:$secret).field().privacySensitive()
            TextField(app.t("Model","النموذج"),text:$model).field()
            Button(app.t("Use default model","استخدام النموذج الافتراضي")) { model = target.defaultModel }.font(.footnote)
            Toggle(isOn:$consent) {
                Text(app.t("Allow ","اسمح لـ")+target.name(app.arabic)+app.t(" to receive my selected title, year, description, question and any web or subtitle excerpts I explicitly include. My playlist, playback URL and login details are excluded.",
                       " باستلام العنوان المختار والسنة والوصف والسؤال وأي مقتطفات ويب أو ترجمة أختار إرفاقها. لن أرسل قائمة التشغيل أو رابط الفيديو أو بيانات الدخول.")).font(.callout)
            }
            Button(app.t("Save service","حفظ الخدمة")) { save() }.buttonStyle(BlueButton()).disabled((secret.isEmpty && !saved) || !target.valid(model))
            if saved {
                if allowed {
                    Button(app.t("Test saved connection • sends “OK” prompt","اختبار الاتصال المحفوظ • يرسل طلب OK")) { test() }
                        .buttonStyle(BlueButton(plain:true)).disabled(!secret.isEmpty || !consent)
                }
                Button(app.t("Delete saved key","حذف المفتاح المحفوظ"),role:.destructive) { removal = true }.frame(minHeight:44)
            }
            if !message.isEmpty { Text(verbatim:message).foregroundStyle(Color.ice).font(.callout) }
        }.onChange(of:target) { _,_ in reload() }.onAppear { reload() }
            .onDisappear { secret = "" }
            .disabled(testing)
            .confirmationDialog(app.t("Delete this key from the device?","حذف المفتاح من هذا الجهاز؟"),isPresented:$removal,titleVisibility:.visible) {
                Button(app.t("Delete","حذف"),role:.destructive) {
                    let provider = target
                    Task { await app.perform {
                        try provider.setKey(nil,scope:app.mediaScope)
                        try await app.updatePreferences { settings in
                            settings.aiAllowed.removeAll { $0 == provider.rawValue }
                            settings.aiModels?.removeValue(forKey:provider.rawValue)
                            if settings.aiMode == provider.rawValue { settings.aiMode = "local" }
                        }
                        reload()
                    } }
                }
            }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Label(app.t("Assistant","المساعد"),systemImage:"sparkles").font(.title3.bold()).foregroundStyle(Color.ice)
            HStack {
                Text(app.t("Answer with","الإجابة باستخدام"))
                Spacer()
                Picker("",selection:Binding(get:{mode},set:{ next in update { $0.aiMode = next.rawValue } })) {
                    ForEach(ModelRoute.allCases.filter { !$0.remote || app.library.settings.aiAllowed.contains($0.rawValue) }) { route in
                        Text(route.name(app.arabic)).tag(route)
                    }
                }.labelsHidden()
            }
            Text(AssistantEngine.supportsLocal ? app.t("Apple Intelligence is ready on this device.","Apple Intelligence متاح على الجهاز."):
                    app.t("On-device mode can search, show a local summary and find dialogue. Generative answers need an available system model or a service you enable.",
                          "وضع الجهاز يتيح البحث وعرض الملخص المحلي والعثور على الحوار. الإجابة التوليدية تحتاج نموذج النظام لو متاح أو خدمة تختارها."))
                .foregroundStyle(Color.quiet).font(.footnote)
            if mode == .auto {
                Picker(app.t("Priority","الأولوية"),selection:Binding(get:{app.library.settings.aiOrder ?? "quality"},set:{ v in update { $0.aiOrder = v } })) {
                    Text(app.t("Quality","الجودة")).tag("quality")
                    Text(app.t("Device first","الجهاز أولًا")).tag("local")
                    Text(app.t("Free routes","المسارات المجانية")).tag("free")
                }.pickerStyle(.segmented)
                let order = ModelRoute.order(for:app.library.settings).map { $0.name(app.arabic) }.joined(separator:app.arabic ? " ← ":" → ")
                Text(verbatim:order).font(.caption.bold()).foregroundStyle(Color.ice)
            }
            Toggle(app.t("Offer web matching by default","اقتراح مطابقة الويب افتراضيًا"),isOn:Binding(get:{app.library.settings.aiWeb},set:{ flag in update { $0.aiWeb = flag } }))
            Divider()
            DisclosureGroup(app.t("Manage services & keys","إدارة الخدمات والمفاتيح")) { providerForm.padding(.top,12) }
        }.panel()
    }
}
