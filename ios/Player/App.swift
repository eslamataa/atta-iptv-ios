import SwiftUI

@main
@MainActor
struct AttaApplication: App {
    @StateObject private var session = Session()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ZStack {
                Color.page.ignoresSafeArea()
                if session.starting {
                    VStack(spacing:24) { ATTAWordmark(maxWidth:264); ProgressView().tint(.white) }
                } else if session.libraryAvailable {
                    LibraryView().proSheet(session,.library)
                } else {
                    VStack(spacing:18) {
                        ATTAWordmark(maxWidth:220)
                        Notice()
                        Button(session.t("Open my local library","افتح مكتبتي المحلية")) {
                            Task { await session.perform { try await session.openLocalLibrary() } }
                        }.buttonStyle(BlueButton())
                        Button(session.t("Use a guest library","استخدم مكتبة الضيف")) {
                            Task { await session.perform { try await session.resetToGuest() } }
                        }.buttonStyle(BlueButton(plain:true))
                    }.frame(maxWidth:500).padding(24)
                }
                if session.working && !session.libraryAvailable {
                    Color.black.opacity(0.22).ignoresSafeArea()
                    ProgressView().tint(.white).padding(24).background(.ultraThinMaterial, in:.rect(cornerRadius:20))
                }
            }
            .animation(.snappy(duration:0.25), value:session.starting)
            .fullScreenCover(item:$session.playing,onDismiss:{session.presentAccountIfNeeded()}) { value in
                FilmView(item:value).proSheet(session,.movie).language(session)
            }
            .task(id:session.proMonitorKey) {
                if session.active { await session.relay.monitor(session) }
            }
            .overlay { if session.route == nil && session.playing == nil { IncomingTransfer(app:session,agent:session.relay) } }
            .task {
                WideScreen.preferLandscape()
                await session.start()
                #if DEBUG && targetEnvironment(simulator)
                try? await Task.sleep(for:.milliseconds(650))
                session.recordGeometry()
                await session.captureGallery()
                #endif
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.seconds(15)) } catch { return }
                    if phase == .active { await session.check() }
                }
            }
            .onChange(of:phase) { _,newPhase in
                if newPhase == .active { Task { await session.check(force:true) } }
            }
            .environmentObject(session)
            .environment(\.locale, Locale(identifier:session.arabic ? "ar_EG":"en_US"))
            .environment(\.layoutDirection, session.arabic ? .rightToLeft:.leftToRight)
            .preferredColorScheme(.dark)
            .tint(Color.brand)
        }
    }
}

extension Color {
    static let page = Color(red:0.022,green:0.042,blue:0.085)
    static let surface = Color(red:0.054,green:0.095,blue:0.162)
    static let quiet = Color(red:0.67,green:0.76,blue:0.88)
    static let brand = Color(red:0.27,green:0.60,blue:1.0)
    static let electric = Color(red:0.14,green:0.39,blue:0.93)
    static let ice = Color(red:0.37,green:0.88,blue:1.0)
}

extension View {
    @MainActor func language(_ session:Session) -> some View {
        environmentObject(session)
            .environment(\.locale,Locale(identifier:session.arabic ? "ar_EG":"en_US"))
            .environment(\.layoutDirection,session.arabic ? .rightToLeft:.leftToRight)
            .preferredColorScheme(.dark).tint(Color.brand)
    }
    func panel() -> some View {
        padding(20).background(Color.surface,in:.rect(cornerRadius:23))
            .overlay(RoundedRectangle(cornerRadius:23).stroke(.white.opacity(0.1),lineWidth:1))
    }
    func field() -> some View {
        autocorrectionDisabled().textInputAutocapitalization(.never)
            .padding(.horizontal,16).frame(minHeight:53)
            .background(Color.page.opacity(0.88),in:.rect(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).stroke(.white.opacity(0.13),lineWidth:1))
            .environment(\.layoutDirection,.leftToRight)
    }
}

struct BlueButton: ButtonStyle {
    var plain = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).multilineTextAlignment(.center)
            .foregroundStyle(.white).padding(.horizontal,12).padding(.vertical,11)
            .frame(maxWidth:.infinity,minHeight:52)
            .background(plain ? Color.white.opacity(0.078) : .electric,in:.rect(cornerRadius:15))
            .overlay(RoundedRectangle(cornerRadius:15).stroke(.white.opacity(0.13),lineWidth:1))
            .opacity(enabled ? (configuration.isPressed ? 0.75:1):0.5)
    }
}

struct Mark: View {
    var size: CGFloat = 44
    var body: some View {
        Image("ATTA").resizable().aspectRatio(contentMode:.fit).frame(width:size,height:size)
            .clipShape(.rect(cornerRadius:size*0.238)).accessibilityHidden(true)
    }
}

/// Keep the Latin domain and play triangle fixed while surrounding controls follow Arabic.
struct ATTAWordmark: View {
    var maxWidth: CGFloat = 212

    var body: some View {
        Image("ATTAWordmark")
            .resizable()
            .scaledToFit()
            .frame(maxWidth:maxWidth, maxHeight:maxWidth * 372 / 1964)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityLabel(Text(verbatim:"ATTA AI IPTV"))
    }
}

struct BrandBar: View {
    @EnvironmentObject var app: Session
    var body: some View {
        HStack(spacing:10) {
            ATTAWordmark().offset(y:-3)
            Spacer(minLength:1)
            Button { app.arabic.toggle() } label: {
                HStack(spacing:6) {
                    Image(systemName:"globe")
                    Text(verbatim:app.t("العربية","English"))
                }.font(.subheadline.weight(.medium)).padding(.horizontal,12).frame(minHeight:44)
                    .background(Color.white.opacity(0.07), in: Capsule())
            }.foregroundStyle(.white).layoutPriority(1).accessibilityIdentifier("switch-language")
        }
    }
}

struct LegalLinks: View {
    @EnvironmentObject var app: Session
    var body: some View {
        HStack(spacing:22) {
            Link(app.t("Privacy","الخصوصية"), destination:URL(string:"https://attaiptv.com/ios.html?lang="+(app.arabic ? "ar":"en")+"#privacy")!)
            Link(app.t("Terms of use","شروط الاستخدام"),destination:URL(string:"https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
            Link(app.t("Support","الدعم"),destination:URL(string:"mailto:admin@attaproductlabs.com")!)
        }.font(.footnote.weight(.medium)).foregroundStyle(Color.ice).frame(maxWidth:.infinity,minHeight:44)
    }
}

struct Notice: View {
    @EnvironmentObject var app: Session
    private var value: String {
        let t = app.t
        switch app.notice {
        case "credentials": return t("Check your name and password or recovery key.","راجع اسم الحساب وكلمة السر أو مفتاح الاسترداد.")
        case "password": return t("Use 12–72 bytes for the password.","استخدم كلمة سر من ١٢ إلى ٧٢ بايت.")
        case "unavailable","handle": return t("Choose a different username with 4–32 English letters, numbers or . _ -","اختر اسمًا آخر من ٤ إلى ٣٢ حرفًا إنجليزيًا أو رقمًا أو . _ -")
        case "rate_limit": return t("Please wait before trying again.","انتظر قليلًا قبل إعادة المحاولة.")
        case "offline","service": return t("Connect to the internet and try again.","اتصل بالإنترنت وأعد المحاولة.")
        case "csrf","sign_in": return t("Please sign in again.","سجّل الدخول من جديد.")
        case "clock","license","device": return t("Check the device date and time, then retry verification.","راجع تاريخ ووقت الجهاز وأعد التحقق.")
        case "expired","trial_used": return t("Pro has ended. Playback and your library stay free.","انتهت مزايا Pro. المشاهدة ومكتبتك مجانًا دائمًا.")
        case "identity_expired","identity_invalid","identity_cancelled","identity_changed":return t("Sign-in did not finish. Please try again.","تسجيل الدخول ما اكتملش. حاول مرة تانية.")
        case "identity_unavailable":return t("This sign-in method is not available yet.","طريقة تسجيل الدخول دي لسه مش متاحة.")
        case "identity_taken":return t("That sign-in is already associated with an account.","طريقة الدخول دي مرتبطة بحساب بالفعل.")
        case "reauthenticate":return t("Verify your identity again.","أكّد هويتك تاني.")
        case "add_password":return t("Set a password first.","عيّن كلمة سر الأول.")
        case "revoked": return t("This device was removed from your account.","تم فصل هذا الجهاز من الحساب.")
        case "linked_elsewhere": return t("Unlink this device from the previous account first.","افصل هذا الجهاز من الحساب السابق أولًا.")
        case "devices_full": return t("All three slots are in use. Remove a device to continue.","استخدمت الأجهزة الثلاثة. افصل جهازًا للمتابعة.")
        case "list_network": return t("Your server could not return this playlist. Check the direct URL.","تعذّر استلام القائمة من خادمك. راجع الرابط المباشر.")
        case "storage": return t("Could not access protected storage. Unlock this device and try again.","تعذّر الوصول للتخزين الآمن. افتح قفل الجهاز وحاول مجددًا.")
        case "https","use_remote": return t("Enter the original HTTPS address of your stream.","اكتب رابط البث الأصلي الذي يبدأ بـ HTTPS.")
        case "list_size": return t("Use up to 12 lists, 12 MB and 30,000 entries per list, 50,000 in total.","الحد ١٢ قائمة، و١٢ ميجابايت و٣٠ ألف عنوان للقائمة، و٥٠ ألف عنوان إجمالًا.")
        case "list_format": return t("No playable HTTPS entries. Check the M3U file and UTF-8 encoding.","لم نجد بثًا صالحًا عبر HTTPS. راجع ملف M3U وترميزه UTF-8.")
        case "transaction","product","store_disabled": return t("We couldn't verify this subscription. Try Restore purchases or contact support.","تعذّر التحقق من الاشتراك. جرّب استعادة المشتريات أو تواصل مع الدعم.")
        case "nothing_to_restore": return t("No active purchase was found on this Apple Account.","لم نجد مشتريات سارية على حساب Apple الحالي.")
        case "pending": return t("Apple is waiting for purchase approval.","الشراء في انتظار الموافقة لدى Apple.")
        case "profile": return t("Choose a unique name. You can have up to 8 local profiles.","اختَر اسمًا جديدًا. الحد ٨ ملفات على الجهاز.")
        case "link": return t("Check the desktop, Wi-Fi and device permission. Reconnect if the desktop certificate changed.","راجع الكمبيوتر والواي فاي وإذن الشبكة المحلية. أعد الربط لو شهادة الكمبيوتر اتغيرت.")
        case "invalid_qr": return t("Use a new ATTA code from your own Wi-Fi network.","استخدم رمز ATTA جديدًا من شبكة الواي فاي عندك.")
        case "episodes": return t("No episodes returned. Your saved list is unchanged.","المصدر لم يُرجع حلقات. احتفظنا بالقائمة المحفوظة.")
        case "provider_denied": return t("The source denied access. Check the subscription, address and connection limit.","المصدر رفض الاتصال. راجع الاشتراك والعنوان وحد الأجهزة.")
        case "busy": return t("Pause downloads or finish playback before starting this action.","أوقف التحميل أو أنهِ المشاهدة أولًا للحفاظ على اتصال واحد.")
        case "broadcast": return t("Check the video format and your desktop link.","راجع صيغة الفيديو والربط بالكمبيوتر.")
        case "capture": return t("This media is unavailable for capture. Check permission and content rights.","تعذّر حفظ اللقطة. راجع الإذن وحقوق المحتوى.")
        case "subtitle": return t("Choose a UTF-8 SRT or VTT subtitle file up to 3 MB.","اختار ملف ترجمة SRT أو VTT بترميز UTF-8 حتى ٣ ميجابايت.")
        case "refused": return t("The model declined this request. Try a different question.","النموذج رفض الطلب. جرّب سؤالًا آخر.")
        case "destination": return t("Leave enough free space and use an authorized video or audio file.","وفّر مساحة كافية واستخدم ملف صوت أو فيديو مصرحًا به.")
        case "ai": return t("No verified answer. Try local mode or check the selected provider.","ملقيناش إجابة مؤكدة. جرّب الوضع المحلي أو راجع الخدمة المختارة.")
        case "cancel_first","checkout_open","already_subscribed": return t("Check your existing subscription or pending payment before continuing.","راجع الاشتراك الحالي أو عملية الدفع المعلقة قبل المتابعة.")
        case "trial_active": return t("Your free trial is still active.","تجربتك المجانية لا تزال سارية.")
        default: return t("We couldn't finish. Check your connection and try again.","تعذّر إكمال الخطوة. راجع اتصالك وحاول مجددًا.")
        }
    }
    var body: some View {
        if !app.notice.isEmpty {
            HStack(alignment:.center, spacing:10) {
                Image(systemName:"info.circle")
                Text(value).frame(maxWidth:.infinity,alignment:.leading)
                Button { app.notice = "" } label: { Image(systemName:"xmark").frame(width:34,height:38) }
                    .accessibilityLabel(app.t("Dismiss","إغلاق"))
            }
            .font(.subheadline.weight(.medium)).foregroundStyle(Color(red:1,green:0.8,blue:0.6))
            .padding(.horizontal,13).padding(.vertical,6).background(.orange.opacity(0.11),in:.rect(cornerRadius:14))
        }
    }
}
