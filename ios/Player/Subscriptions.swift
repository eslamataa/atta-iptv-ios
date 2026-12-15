import SwiftUI

struct SubscriptionHub: View {
    @EnvironmentObject var app: Session
    @State private var adding = false
    @State private var name = ""
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var reveal: UUID?
    @State private var deleting: CollectionItem?
    @State private var editing: CollectionItem?
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Label(app.t("Provider accounts","حسابات المزوّد"),systemImage:"person.text.rectangle.fill").font(.title2.bold())
            Text(app.t("Only connect sources you are allowed to use. These accounts are separate from your ATTA license. Your credentials stay encrypted on this device and go directly to your server over HTTPS.",
                       "أضف المصادر المصرح لك بها فقط. الحسابات هنا مستقلة عن ترخيص ATTA. بياناتك محفوظة مشفرة على جهازك وتُرسل مباشرة لخادمك عبر HTTPS."))
                .font(.callout).foregroundStyle(Color.quiet)
            if adding || app.library.collections.isEmpty { form }
            else {
                Button { editing = nil; adding = true } label:{ Label(app.t("Connect Xtream account","أضف حساب Xtream"),systemImage:"plus.circle") }.buttonStyle(BlueButton())
            }
            Button { app.route = .sources } label:{ Label(app.t("Import a playlist or a direct link","استيراد قائمة أو رابط مباشر"),systemImage:"rectangle.stack.badge.plus") }.buttonStyle(BlueButton(plain:true))
            ForEach(app.library.collections) { list in card(list) }
        }.confirmationDialog(app.t("Remove this source and watch history for all profiles?","حذف المصدر وسجل مشاهدته من كل الملفات؟"),
            isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting = nil }}),titleVisibility:.visible,presenting:deleting) { list in
            Button(app.t("Remove","حذف"),role:.destructive) { Task { await app.perform { try await app.removeCollection(list.id) } } }
        }
    }
    private func endEditing() {
        adding = false; editing = nil; address = ""; name = ""; username = ""; password = ""
    }
    private var form: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(editing == nil ? app.t("Xtream over HTTPS","اتصال Xtream آمن"):app.t("Update login","تحديث بيانات الدخول")).font(.headline)
            TextField(app.t("Display name","الاسم"),text:$name).field()
            TextField("https://example.com",text:$address).keyboardType(.URL).field().privacySensitive().disabled(editing != nil)
            SecureField(app.t("Provider username","اسم المستخدم عند المزوّد"),text:$username).field().privacySensitive().disabled(editing != nil)
            SecureField(app.t("Provider password","كلمة سر المزوّد"),text:$password).field().privacySensitive()
            Button(app.t("Check & load library","تحقق وحمّل المكتبة")) {
                Task { await app.perform {
                    let source = try ProviderSource(address:address.trimmingCharacters(in:.whitespacesAndNewlines),
                                                  username:username.trimmingCharacters(in:.whitespacesAndNewlines),password:password)
                    let label = name.trimmingCharacters(in:.whitespacesAndNewlines)
                    let existing = editing ?? app.library.collections.first { $0.provider?.root == source.root && $0.provider?.username == source.username }
                    var list = existing ?? CollectionItem(name:"",remote:nil,items:[])
                    list.name = String((label.isEmpty ? (source.root.host ?? "Xtream"):label).prefix(64))
                    let scope = app.mediaScope
                    let updated = try await source.fetchLibrary(list)
                    guard app.mediaScope == scope else { throw Problem("storage") }
                    try await app.add(updated)
                    try await app.useSource(list.id)
                    endEditing()
                } }
            }.buttonStyle(BlueButton()).disabled(address.isEmpty || username.isEmpty || password.isEmpty)
            if adding { Button(app.t("Cancel","إلغاء")) { endEditing() }.buttonStyle(BlueButton(plain:true)) }
        }.panel()
    }
    private func statistic(_ title:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).font(.caption).foregroundStyle(Color.quiet)
            Text(verbatim:value.isEmpty ? "—":value).font(.callout.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(10).background(Color.page.opacity(0.8),in:.rect(cornerRadius:12))
    }
    private func stats(_ state: ProviderSummary, list: CollectionItem) -> some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Image(systemName:state.playable ? "checkmark.circle.fill":"exclamationmark.circle.fill")
                Text(verbatim:state.state.isEmpty ? "—":state.state).bold()
                if state.trial { Text(app.t("Trial","تجربة")).font(.caption) }
                Spacer()
                Text(state.fetched,style:.relative).font(.caption.monospacedDigit())
            }.foregroundStyle(state.playable ? Color.ice:.orange)
            LazyVGrid(columns:[GridItem(.adaptive(minimum:143),spacing:10)],alignment:.leading,spacing:10) {
                statistic(app.t("Expires","انتهاء الاشتراك"),state.expires.map(app.date) ?? "—")
                statistic(app.t("Created","تاريخ التسجيل"),state.created.map(app.date) ?? "—")
                statistic(app.t("Connections / limit","الاتصالات / الحد"),TimeLabel.isolated((state.connections.map(String.init) ?? "—")+" / "+(state.capacity.map(String.init) ?? "—")))
                statistic(app.t("Server time zone","توقيت الخادم"),state.serverTimeZone)
                statistic(app.t("Formats","الصيغ"),state.formats.joined(separator:" · "))
                if !state.reportedIP.isEmpty {
                    Button { reveal = reveal == list.id ? nil:list.id } label:{
                        statistic(app.t("Reported IP · tap","عنوان IP · اضغط"),reveal == list.id ? state.reportedIP:"•••.•••.•••.•••")
                    }.buttonStyle(.plain).privacySensitive()
                }
            }
            Text(state.busy ? app.t("All connections are in use. Stop the other player before starting a stream.","الحد مكتمل. أوقف المشغل الآخر قبل بدء البث."):app.t("The count comes from the provider. It can lag behind playback and does not identify devices.","العدد يرد من المزوّد وقد يتأخر في التحديث ولا يحدد هوية الأجهزة."))
                .font(.footnote).foregroundStyle(state.busy ? .orange:Color.quiet)
        }
    }
    private func card(_ list:CollectionItem) -> some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(verbatim:list.name).font(.title3.bold())
                Spacer()
                if app.library.activeSource == list.id { Image(systemName:"checkmark.seal.fill").foregroundStyle(Color.ice) }
                Menu {
                    if let source = list.provider {
                        Button(app.t("Change password","تغيير كلمة المرور المحفوظة")) {
                            editing = list; adding = true; name = list.name; address = source.root.absoluteString
                            username = source.username; password = ""
                        }
                    }
                    Button(app.t("Remove","حذف"),role:.destructive) { deleting = list }
                } label:{ Image(systemName:"gearshape").frame(width:44,height:44) }
            }
            Text(list.items.count.formatted()+" · "+list.updated.formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(Color.quiet)
            if let summary = list.snapshot { stats(summary,list:list) }
            if list.provider != nil {
                Button { Task { await app.perform { try await app.reloadSource(list,summaryOnly:true) } } } label:{
                    Label(app.t("Refresh subscription details","تحديث بيانات الاشتراك"),systemImage:"arrow.clockwise")
                }.buttonStyle(BlueButton(plain:true))
            }
            if list.provider != nil || list.remote != nil {
                Button(app.t("Refresh catalogue","تحديث الكتالوج")) { Task { await app.perform { try await app.reloadSource(list,summaryOnly:false) } } }.buttonStyle(BlueButton(plain:true))
            }
            Button(app.t("Open this library","فتح هذه المكتبة")) { Task { await app.perform { try await app.useSource(list.id); app.route = nil } } }.buttonStyle(BlueButton())
        }.panel()
    }
}
