import SwiftUI

enum ReportReason:String,CaseIterable,Identifiable {
    case unsafe,hate,sexual,privacy,incorrect,other
    var id:String { rawValue }
    func name(_ ar:Bool) -> String {
        switch self {
        case .unsafe:ar ? "محتوى ضار":"Harm or danger"
        case .hate:ar ? "كراهية أو إساءة":"Hate or harassment"
        case .sexual:ar ? "محتوى جنسي":"Sexual content"
        case .privacy:ar ? "خصوصية":"Privacy"
        case .incorrect:ar ? "معلومة خاطئة":"Inaccurate"
        case .other:ar ? "سبب آخر":"Other"
        }
    }
}

enum AssistantReport {
    static func excerpt(_ raw:String) -> String {
        var value = raw.replacingOccurrences(of:#"[\p{Cc}\p{Cf}\p{Z}]+"#,with:" ",options:.regularExpression)
            .trimmingCharacters(in:.whitespacesAndNewlines)
        for pattern in [#"(?i)(?:https?://|www\.|atta://|file://|content://)\S+"#,
                       #"[\w.+-]+@[\w.-]+\.[a-zA-Z]{2,}"#,
                       #"(?i)\b(?:bearer|api[_ -]?key|authorization|password|pass|passwd|token|username)\b\s*[:=]?\s*\S+"#,
                       #"[a-zA-Z0-9_+/=-]{25,}|\d{7,}"#] {
            value = value.replacingOccurrences(of:pattern,with:"[redacted]",options:.regularExpression)
        }
        return String(value.unicodeScalars.prefix(900))
    }
}

struct ReportAnswer:View {
    @EnvironmentObject var app:Session
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ReportReason.unsafe
    @State private var excerpt:String
    @State private var progress = false
    @State private var problem = false
    @State private var reference = ""
    @FocusState private var focus:Bool
    private let scope:Extras.Scope
    init(text:String,scope:Extras.Scope) {
        _excerpt = State(initialValue:AssistantReport.excerpt(text))
        self.scope = scope
    }

    private func send() {
        guard scope == app.extraScope,!progress,reference.isEmpty else { return }
        focus = false
        let text = AssistantReport.excerpt(excerpt)
        guard !text.isEmpty else { return }
        if text != excerpt { excerpt = text;return }
        progress = true;problem = false
        Task {
            defer { progress = false }
            do { reference = try await app.sendFlag(text,reason:reason,scope:scope);excerpt = "" }
            catch { problem = true }
        }
    }

    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    if reference.isEmpty {
                        Text(app.t("ATTA will receive only the category and excerpt below for safety review. Remove personal details before sending. Reports expire after 30 days.",
                                   "هنرسل لـ ATTA فئة البلاغ والنص اللي تحت فقط لمراجعة الأمان. احذف أي تفاصيل شخصية قبل الإرسال. تنتهي صلاحية البلاغ بعد ٣٠ يومًا."))
                            .font(.callout).foregroundStyle(Color.quiet)
                        Picker(app.t("Reason","السبب"),selection:$reason) {
                            ForEach(ReportReason.allCases) { option in
                                Text(option.name(app.arabic)).tag(option)
                            }
                        }.pickerStyle(.menu).tint(Color.ice)
                        TextEditor(text:$excerpt).focused($focus).frame(minHeight:110)
                            .padding(8).scrollContentBackground(.hidden)
                            .background(.white.opacity(0.08),in:.rect(cornerRadius:12))
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .accessibilityLabel(app.t("Excerpt to send","النص المُرسل"))
                            .onChange(of:excerpt) { _,now in
                                if now.unicodeScalars.count>900 { excerpt = String(now.unicodeScalars.prefix(900)) }
                            }
                        if problem {
                            Text(app.t("We couldn’t confirm delivery. Check your device access and network.","لم نقدر نؤكد الإرسال. راجع تسجيل الجهاز واتصالك."))
                                .foregroundStyle(.orange)
                        }
                        Button { send() } label:{
                            if progress { ProgressView() }
                            else if AssistantReport.excerpt(excerpt) != excerpt {
                                Label(app.t("Review protected text","مراجعة النص بعد إخفاء البيانات"),systemImage:"eye")
                            } else { Label(app.t("Send report","إرسال البلاغ"),systemImage:"paperplane") }
                        }.buttonStyle(BlueButton()).disabled(progress || excerpt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    } else {
                        Label(app.t("Report received","استلمنا البلاغ"),systemImage:"checkmark.shield").font(.headline).foregroundStyle(.mint)
                        Text(verbatim:reference).font(.body.monospaced()).textSelection(.enabled)
                            .environment(\.layoutDirection,.leftToRight)
                    }
                }.padding(20).frame(maxWidth:640,alignment:.leading)
            }.scrollDismissesKeyboard(.interactively)
            .navigationTitle(app.t("Report answer","إبلاغ عن الإجابة"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button(reference.isEmpty ? app.t("Cancel","إلغاء"):app.t("Done","تم")){dismiss()}.disabled(progress)
                }
                ToolbarItemGroup(placement:.keyboard) {
                    Spacer()
                    Button(app.t("Done","تم")) { focus = false }
                }
            }
        }.interactiveDismissDisabled(progress).preferredColorScheme(.dark)
    }
}
