import StoreKit
import SwiftUI

struct LoginForm: View {
    @EnvironmentObject var app: Session
    @Environment(\.verticalSizeClass) private var height
    @State private var action = "login"
    @State private var name = ""
    @State private var password = ""
    @State private var recovery = ""
    @State private var agree = false
    private var valid: Bool {
        (4...32).contains(name.count) && (12...72).contains(password.utf8.count) &&
        (action != "register" || agree) && (action != "recover" || !recovery.isEmpty)
    }
    private func send() {
        guard valid else { return }
        let pass = password, key = recovery
        password = ""
        recovery = ""
        Task { await app.perform { try await app.authenticate(action,handle:name,password:pass,recovery:key) } }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:height == .compact ? 8:14) {
            if action != "recover" && !app.hasLink {
                Picker(app.t("ATTA account","حساب ATTA"), selection:$action) {
                    Text(app.t("Sign in","دخول")).tag("login")
                    Text(app.t("Create account","حساب جديد")).tag("register")
                }.pickerStyle(.segmented)
            } else {
                Text(action == "recover" ? app.t("Reset your password","تغيير كلمة السر"):app.t("Confirm your account","تأكيد الحساب")).font(.headline)
            }
            Notice()
            if action=="login" {SocialButtons()}
            TextField(app.t("ATTA username","اسم مستخدم ATTA"),text:$name,prompt:Text(app.t("ATTA username","اسم مستخدم ATTA")).foregroundColor(.quiet))
                .textContentType(.username).keyboardType(.asciiCapable).field().disabled(app.hasLink)
            if action == "register" {
                Text(app.t("4–32 English letters, digits or . _ -  •  Password of at least 12 characters.",
                           "من ٤ إلى ٣٢ حرفًا إنجليزيًا أو رقمًا أو . _ - وكلمة سر من ١٢ حرفًا على الأقل."))
                    .font(.footnote).foregroundStyle(Color.quiet)
            }
            if action == "recover" {
                SecureField(app.t("Recovery key","مفتاح الاسترداد"),text:$recovery).keyboardType(.asciiCapable).field()
            }
            let hint = action == "recover" ? app.t("New password","كلمة السر الجديدة"):app.t("Password","كلمة السر")
            SecureField(hint,text:$password,prompt:Text(hint).foregroundColor(.quiet))
                .textContentType(action == "login" ? .password:.newPassword).field().onSubmit(send)
            if action == "register" {
                Toggle(isOn:$agree) {
                    Text(app.t("I agree to the terms and have read the privacy notice.","أوافق على شروط الاستخدام وقرأت سياسة الخصوصية.")).font(.footnote)
                }
            }
            Button(action:send) {
                Text(action == "login" ? app.t("Sign in","تسجيل الدخول"):action == "register" ? app.t("Create free account","إنشاء حساب مجاني"):app.t("Reset password","حفظ كلمة السر"))
            }.buttonStyle(BlueButton()).disabled(!valid || app.working)
            if action != "register" {
                Button(action == "recover" ? app.t("Back to sign in","رجوع لتسجيل الدخول"):app.t("Forgot your password?","نسيت كلمة السر؟")) {
                    action = action == "recover" ? "login":"recover"
                }.font(.subheadline).foregroundStyle(Color.ice).frame(maxWidth:.infinity,minHeight:36)
            }
            if app.hasLink && !app.active {
                Button(app.t("Retry connection","إعادة الاتصال")) { Task { await app.check(force:true) } }.buttonStyle(BlueButton(plain:true))
                Button(app.t("Unlink and switch accounts","فصل الجهاز وتغيير الحساب")) {
                    Task { await app.perform { try await app.signOut() } }
                }.foregroundStyle(.orange).font(.footnote)
            }
        }.panel().onAppear { if !app.title.isEmpty { name = app.title } }
            .onChange(of:action) { _,_ in app.notice = ""; password = ""; recovery = ""; agree = false }
    }
}

struct RecoveryView: View {
    @EnvironmentObject var app: Session
    @Environment(\.scenePhase) var phase
    @State private var stored = false
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                BrandBar()
                Image(systemName:"key.fill").font(.largeTitle).foregroundStyle(Color.ice).padding(.top,16)
                Text(verbatim:app.title).font(.headline.monospaced()).textSelection(.enabled)
                    .environment(\.layoutDirection,.leftToRight)
                Text(app.t("Save your recovery key","احفظ مفتاح الاسترداد")).font(.title.bold())
                Text(app.t("Keep it in your password manager. It is shown once and is the only way to reset your password. Never share it.",
                           "احفظه في مدير كلمات السر. المفتاح بيظهر مرة واحدة وهو وسيلتك لاسترداد الحساب. متشاركوش مع أي حد."))
                    .foregroundStyle(Color.quiet)
                Text(verbatim:phase == .active ? app.backup : "••••••••••••••••")
                    .font(.body.monospaced()).textSelection(.enabled).privacySensitive()
                    .environment(\.layoutDirection,.leftToRight).frame(maxWidth:.infinity).panel()
                Toggle(app.t("I saved my recovery key","حفظت مفتاح الاسترداد"),isOn:$stored)
                Button(app.t("Continue to account","متابعة إلى الحساب")) {
                    app.backup = ""
                }.disabled(!stored).buttonStyle(BlueButton())
            }.frame(maxWidth:510).padding(22).frame(maxWidth:.infinity)
        }
    }
}

struct AccountView: View {
    @EnvironmentObject var app: Session
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false
    @State private var password = ""
    @State private var removeID: String?
    @State private var appleSheet = false
    @State private var consent = false
    @State private var importGuest=false
    @State private var availableGuest=false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    BrandBar()
                    HStack {
                        VStack(alignment:.leading,spacing:6) {
                            Text(verbatim:app.title.isEmpty ? app.t("Guest library","مكتبة الضيف"):app.title).font(.title2.bold())
                            if let grant = app.license {
                                Text(grant.plan == "trial" ? app.t("ATTA Pro trial","تجربة ATTA Pro"):app.t("ATTA Pro annual","اشتراك ATTA Pro السنوي")).foregroundStyle(Color.ice)
                                Text(app.t("Access through ","ساري حتى ") + app.date(grant.until)).foregroundStyle(Color.quiet).font(.footnote)
                            }else{
                                Text(app.t("Free playback · Optional Pro","مشاهدة مجانية · مزايا Pro اختيارية")).foregroundStyle(Color.ice)
                            }
                        }
                        Spacer()
                        Image(systemName:"person.crop.circle.fill").font(.system(size:46)).foregroundStyle(Color.brand)
                    }.panel()
                    if !app.active {
                        Text(app.t("Playback, favorites, progress and your library are free. Pro adds AI, sharing, playback handoff, downloads, screenshots, and video or audio recording where permitted.",
                                   "المشاهدة والمفضلة والاستكمال والمكتبة مجانية. تضيف Pro الذكاء الاصطناعي ومشاركة البث ونقل التشغيل والتحميل والتقاط الصور وتسجيل الصوت أو الفيديو للمحتوى المسموح به."))
                            .foregroundStyle(Color.quiet).font(.subheadline)
                    }
                    if app.hasSession {
                        Notice()
                        if let user = app.account {
                            if !app.active && user.offer != .ended {
                                if user.offer == .eligible {
                                    Text(app.t("7 days free on up to 3 devices. No card and no automatic charge. Your trial starts only when you choose to start it.",
                                               "٧ أيام مجانية على ٣ أجهزة كحد أقصى. بدون بطاقة أو خصم تلقائي. التجربة تبدأ فقط لما تختار تبدأها."))
                                        .font(.subheadline)
                                }
                                Button(user.offer == .eligible ? app.t("Start 7 free days of Pro","ابدأ تجربة Pro لمدة ٧ أيام"):
                                           app.t("Link this device","ربط هذا الجهاز")) { Task { await app.perform { try await app.enter() } } }
                                    .buttonStyle(BlueButton())
                            }
                            if availableGuest && app.library.collections.isEmpty {
                                Button(app.t("Copy my guest playlists","نسخ قوائم الضيف الخاصة بي")){importGuest=true}.buttonStyle(BlueButton(plain:true))
                            }
                            devices(user)
                            plan(user)
                            if let login=user.signIn { IdentityControls(options:login) }
                        }
                        Button(app.t("Sign out and unlink","خروج وفصل الجهاز")) { Task { await app.perform { try await app.signOut() } } }
                            .buttonStyle(BlueButton(plain:true))
                        Button(app.t("Delete account","حذف الحساب"),role:.destructive) { confirming = true }
                            .frame(maxWidth:.infinity,minHeight:44)
                    } else {
                        Text(app.t("Sign in to manage Pro. Signing in is free and never starts the trial. Each account has its own local library.",
                                   "الدخول لإدارة Pro مجاني ولا يبدأ التجربة. لكل حساب مكتبة محلية منفصلة."))
                            .font(.subheadline).foregroundStyle(Color.quiet)
                        LoginForm()
                        if !app.guestLibrary && !app.hasLink {
                            Button(app.t("Return to guest library","العودة لمكتبة الضيف")) {
                                Task {await app.perform {try await app.signOut()}}
                            }.buttonStyle(BlueButton(plain:true))
                        }
                    }
                    LegalLinks()
                }.padding(20).frame(maxWidth:620).frame(maxWidth:.infinity)
            }
            .background(Color.page)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) { Button(app.t("Done","تم")) { dismiss() } }
            }
            .disabled(app.working)
            .overlay { if app.working { ProgressView().padding(30).background(.thinMaterial,in:.rect(cornerRadius:16)) } }
            .manageSubscriptionsSheet(isPresented:$appleSheet)
            .onChange(of:app.product?.displayPrice){_,_ in consent=false}
            .onChange(of:app.purchaseOption){_,_ in consent=false}
            .task(id:app.account?.library) {
                consent=false
                availableGuest=false
                if app.hasSession {
                    availableGuest=await app.guestPlaylistsAvailable()
                    try? await app.loadOffer()
                }
            }
            .alert(app.t("Copy guest playlists to this account?","نسخ قوائم الضيف إلى هذا الحساب؟"),isPresented:$importGuest){
                Button(app.t("Cancel","إلغاء"),role:.cancel){}
                Button(app.t("Copy on this device","نسخ على هذا الجهاز")){Task{await app.perform{try await app.importGuestPlaylists()}}}
            }message:{
                Text(app.t("Copies playlists including provider sign-in details, favorites and playback progress locally. Guest originals remain separate. Device links and AI keys are excluded.",
                           "سيتم نسخ القوائم وبيانات دخول المزوّد والمفضلة وتقدم المشاهدة محليًا. تبقى نسخة الضيف منفصلة. لا يتم نقل روابط الأجهزة أو مفاتيح الذكاء الاصطناعي."))
            }
            .confirmationDialog(app.t("Remove this device?","فصل هذا الجهاز؟"),isPresented:Binding(get:{removeID != nil},set:{ if !$0 {removeID = nil} }),titleVisibility:.visible,presenting:removeID) { id in
                Button(app.t("Remove","فصل"), role:.destructive) { Task { await app.perform { try await app.remove(id) } } }
            }
            .alert(app.t("Delete this account permanently?","حذف هذا الحساب نهائيًا؟"),isPresented:$confirming) {
                if app.account?.signIn?.password != false {
                    SecureField(app.t("Password","كلمة السر"),text:$password)
                }
                Button(app.t("Cancel","إلغاء"),role:.cancel) { password = "" }
                Button(app.t("Delete","حذف"),role:.destructive) {
                    let pass = password
                    password = ""
                    Task { await app.perform { try await app.deleteAccount(password:pass) } }
                }
            } message: {
                Text(app.t("This removes all device links and this local library. Deleting this account does not cancel subscriptions. Manage renewal in the store where you subscribed.",
                           "هتتفصل كل الأجهزة وتتمسح مكتبة الحساب على الجهاز ده. حذف الحساب مش بيلغي التجديد. راجع اشتراكك في المتجر اللي اشتركت منه."))
            }
        }
    }

    private func devices(_ account: Account) -> some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(app.t("Linked devices","الأجهزة المرتبطة")).font(.headline)
                Spacer()
                Text(verbatim:"\(account.devices.count) / 3").monospacedDigit().foregroundStyle(Color.ice)
                    .environment(\.layoutDirection,.leftToRight)
            }
            ForEach(account.devices) { item in
                HStack(spacing:12) {
                    Image(systemName:["Android","iOS"].contains(item.platform) ? "iphone":"desktopcomputer").frame(width:24).foregroundStyle(Color.brand)
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:item.label).font(.body.weight(.semibold))
                        Text(item.id == app.linkedID ? app.t("This device","هذا الجهاز"):app.date(item.last_seen))
                            .foregroundStyle(Color.quiet).font(.caption)
                    }
                    Spacer()
                    Button(app.t("Remove","فصل")) { removeID = item.id }.foregroundStyle(.orange).frame(minHeight:44)
                }
            }
        }.panel()
    }

    private func plan(_ account: Account) -> some View {
        VStack(alignment:.leading,spacing:13) {
            Text(app.t("ATTA Pro • Annual • 3 devices","اشتراك ATTA Pro سنوي • ٣ أجهزة")).font(.headline)
            if let product = app.product, app.eligibleToBuy, let choice=app.purchaseOption {
                if app.storeChannel == .sandbox {
                    Text(app.t("Apple Sandbox · Test purchase only. No real charge.", "بيئة اختبار Apple · عملية شراء تجريبية من غير خصم حقيقي."))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Color.ice)
                }
                if choice == .introductoryWeek {
                    Text(app.t("7 free days, then your first paid year. Cancel through Apple before the trial ends to avoid renewal.",
                               "٧ أيام مجانًا وبعدها تبدأ أول سنة مدفوعة. تقدر تلغي من اشتراكات Apple قبل نهاية التجربة."))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Color.ice)
                } else {
                    Text(app.t("The first payment is due when you confirm.","أول دفعة عند تأكيد الشراء."))
                        .font(.subheadline).foregroundStyle(Color.ice)
                }
                Text(app.t("\(product.displayPrice) per year, billed to your Apple Account. Renews automatically until canceled. Cancel in your Apple subscriptions at least 24 hours before renewal. No content included.",
                           "\(product.displayPrice) سنويًا من حساب Apple. يتجدد تلقائيًا حتى الإلغاء. ألغِ الاشتراك من حساب Apple قبل التجديد بـ٢٤ ساعة على الأقل. لا يتضمن محتوى."))
                    .font(.subheadline).foregroundStyle(Color.quiet)
                Toggle(app.t("I agree to annual renewal","أوافق على التجديد السنوي"),isOn:$consent).font(.subheadline)
                Button(choice == .introductoryWeek
                    ? app.t("Subscribe · 7 free days","اشترك مع ٧ أيام مجانية")
                    : app.t("Subscribe for \(product.displayPrice)","اشتراك مقابل \(product.displayPrice)")) {
                    consent = false
                    Task { await app.perform { try await app.buy() } }
                }.buttonStyle(BlueButton()).disabled(!consent)
            } else if account.paidUntil > account.now {
                Text(app.t("Active through ","ساري حتى ") + app.date(account.paidUntil)).foregroundStyle(Color.ice)
            } else if let due=account.pro?.scheduledDebit(now:account.now,trial:account.trialEnd,paid:account.paidUntil,store:account.store) {
                Text(app.t("First annual payment on ","أول دفعة سنوية يوم ") + app.date(due) +
                     app.t(". Manage renewal where you subscribed.",". راجع التجديد من المكان اللي اشتركت منه."))
                    .font(.subheadline).foregroundStyle(Color.ice)
            } else if let until = account.trialEnd, until > account.now, account.store=="Apple" {
                Text(app.t("Apple trial through ","تجربة Apple حتى ") + app.date(until) +
                     app.t(". Review renewal in Apple subscriptions.",". راجع التجديد في اشتراكات Apple."))
                    .font(.subheadline).foregroundStyle(Color.ice)
            } else if let until = account.trialEnd, until > account.now, account.store=="GooglePlay" {
                Text(app.t("Trial ends ","تنتهي التجربة في ") + app.date(until) +
                     app.t(". Manage renewal where you subscribed.",". راجع التجديد في المتجر اللي اشتركت منه."))
                    .font(.subheadline).foregroundStyle(Color.ice)
            } else if let until = account.trialEnd, until > account.now {
                Text(app.t("No payment during the trial. Apple purchases are available after it ends. You can keep watching for free.","مفيش دفع أثناء التجربة. الشراء عن طريق Apple متاح بعد انتهائها، وتقدر تكمّل المشاهدة مجانًا.")).font(.subheadline)
            } else if !app.storeEnabled || (app.eligibleToBuy && app.product == nil) {
                Text(app.t("Purchases are not available yet. No charge was made.","الشراء غير متاح حاليًا. لم يُخصم أي مبلغ.")).font(.subheadline).foregroundStyle(Color.quiet)
            }
            Button(app.t("Restore purchases","استعادة المشتريات")) { Task { await app.perform { try await app.restore(sync:true) } } }
                .frame(minHeight:40)
            Button(app.t("Manage Apple subscriptions","إدارة اشتراكات Apple")) { appleSheet = true }
                .frame(minHeight:40)
        }.panel()
    }
}
