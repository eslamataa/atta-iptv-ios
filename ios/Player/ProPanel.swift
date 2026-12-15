import SwiftUI

enum ProHost { case library, destination, movie }

extension Session {
    var visibleHost: ProHost {
        if playing != nil {return .movie}
        return route == nil ? .library:.destination
    }
    func presentAccountIfNeeded() {
        guard accountRequested else {return}
        if playing != nil {playing=nil;return}
        if route != nil {route=nil;return}
        accountRequested=false
        showingAccount=true
    }
}

extension View {
    // Only the topmost presenter owns the sheet, even when a library screen is
    // full-screen and a player is already covering it.
    @MainActor func proSheet(_ app:Session,_ host:ProHost) -> some View {
        sheet(item:Binding(get:{ app.visibleHost == host ? app.proRequest:nil },
                           set:{ if app.visibleHost == host {app.proRequest=$0} }),
              onDismiss:{ app.presentAccountIfNeeded() }){ feature in
            ProPanel(feature:feature).language(app)
        }
    }
}

struct ProInvitation:View {
    @EnvironmentObject private var app:Session
    let feature:ProFeature
    var body:some View {
        Button { app.allow(feature) } label:{
            Label(feature.title(app.arabic)+" · Pro",systemImage:feature.symbol)
                .frame(maxWidth:.infinity,minHeight:42)
        }.buttonStyle(BlueButton(plain:true))
    }
}

private struct ProPanel:View {
    @EnvironmentObject private var app:Session
    @Environment(\.dismiss) private var dismiss
    let feature:ProFeature

    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                HStack {
                    Label("ATTA Pro",systemImage:"sparkles").font(.headline).foregroundStyle(Color.ice)
                    Spacer()
                    Button {dismiss()} label:{ Image(systemName:"xmark.circle.fill").font(.title2).frame(width:44,height:44) }
                        .foregroundStyle(Color.quiet).accessibilityLabel(app.t("Close","إغلاق"))
                }
                Text(feature.title(app.arabic)).font(.largeTitle.bold()).fixedSize(horizontal:false,vertical:true)
                Text(app.t("Playback, your library and watch progress stay free. Pro adds these tools on up to three devices.",
                           "المشاهدة ومكتبتك وتقدّم المشاهدة مجانًا دائمًا. تضيف Pro هذه المزايا لما يصل إلى ٣ أجهزة."))
                    .foregroundStyle(Color.quiet)
                LazyVGrid(columns:[GridItem(.adaptive(minimum:186),alignment:.leading)],alignment:.leading,spacing:16) {
                    ForEach(ProFeature.allCases) { row in
                        Label(row.title(app.arabic),systemImage:row.symbol)
                            .font(.subheadline.weight(.medium)).foregroundStyle(row == feature ? Color.ice:.white)
                    }
                }.panel()
                Text(app.t("Try Pro for 7 days if eligible, with no card or automatic charge. Signing in does not start the trial. Media rights and device support still apply.",
                           "جرّب Pro لمدة ٧ أيام إذا كنت مؤهلًا، بدون بطاقة أو خصم تلقائي. تسجيل الدخول لا يبدأ التجربة. تخضع بعض المزايا لحقوق المحتوى ودعم الجهاز."))
                    .font(.footnote).foregroundStyle(Color.quiet)
                Button(app.playing == nil ? app.t("View plan and devices","عرض الاشتراك والأجهزة"):
                       app.t("Close video and view plan","أغلق الفيديو واعرض الاشتراك")) {
                    app.accountRequested=true
                    dismiss()
                }.buttonStyle(BlueButton())
                Button(app.t("Continue free","متابعة مجانًا")) {dismiss()}.buttonStyle(BlueButton(plain:true))
            }.frame(maxWidth:600).padding(22).frame(maxWidth:.infinity)
        }.background(Color.page).presentationDragIndicator(.visible)
    }
}

struct AccountDeck: View {
    @EnvironmentObject private var app:Session
    var body:some View {
        Group {
            if !app.backup.isEmpty {RecoveryView()}
            else if let provider=app.pendingIdentity {ChooseIdentity(provider:provider)}
            else {AccountView()}
        }
        .background(Color.page.ignoresSafeArea())
        .interactiveDismissDisabled(app.working || !app.backup.isEmpty || app.pendingIdentity != nil)
        .task { await app.loadSignInOptions() }
    }
}
