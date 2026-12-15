import SwiftUI
import AuthenticationServices

private struct AppleContinue: UIViewRepresentable {
    let begin: () -> Void
    func makeUIView(context:Context) -> ASAuthorizationAppleIDButton {
        let button=ASAuthorizationAppleIDButton(authorizationButtonType:.continue,authorizationButtonStyle:.white)
        button.cornerRadius=12
        button.addAction(UIAction { _ in begin() },for:.touchUpInside)
        return button
    }
    func updateUIView(_ button:ASAuthorizationAppleIDButton,context:Context){}
}

struct SocialButtons:View {
    @EnvironmentObject private var app:Session
    private func launch(_ name:String){
        Task { await app.perform { try await app.beginSignIn(name) } }
    }
    var body:some View {
        if app.socialMethods.contains("apple") {
            AppleContinue { launch("apple") }.frame(maxWidth:.infinity).frame(height:50)
            if app.socialMethods.contains("google"){
                Button { launch("google") } label:{
                    HStack(spacing:12) {
                        Image("Google").resizable().scaledToFit().frame(width:21,height:21)
                        Text(app.t("Continue with Google","المتابعة باستخدام Google")).font(.body.weight(.medium))
                    }
                    .frame(maxWidth:.infinity,minHeight:50).foregroundStyle(.black)
                    .background(.white,in:.rect(cornerRadius:12))
                }.buttonStyle(.plain)
            }
            if app.socialMethods.contains("github"){
                Button { launch("github") } label:{
                    HStack(spacing:12) {
                        Image("GitHub").resizable().scaledToFit().frame(width:21,height:21).accessibilityHidden(true)
                        Text(app.t("Continue with GitHub","المتابعة باستخدام GitHub")).font(.body.weight(.medium))
                    }
                    .frame(maxWidth:.infinity,minHeight:50).foregroundStyle(.white)
                    .background(Color(red:0.141,green:0.161,blue:0.184),in:.rect(cornerRadius:12))
                    .overlay(RoundedRectangle(cornerRadius:12).stroke(.white.opacity(0.35),lineWidth:1))
                }.buttonStyle(.plain)
            }
            HStack {
                Rectangle().fill(.white.opacity(0.15)).frame(height:1)
                Text(app.t("or use ATTA","أو بحساب ATTA")).font(.footnote).foregroundStyle(Color.quiet).fixedSize()
                Rectangle().fill(.white.opacity(0.15)).frame(height:1)
            }
        }
    }
}

struct ChooseIdentity:View {
    @EnvironmentObject private var app:Session
    let provider:String
    @State private var name=""
    @State private var password=""
    @State private var agreed=false

    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                BrandBar()
                Text(app.t("Keep your ATTA account","احتفظ بحساب ATTA")).font(.title2.bold())
                Text(app.t("Link your existing account to keep your devices and subscription. We never link accounts by matching email addresses.",
                           "اربط حسابك الحالي عشان تحتفظ بالأجهزة والاشتراك. مش بنربط الحسابات تلقائيًا عن طريق الإيميل."))
                    .font(.subheadline).foregroundStyle(Color.quiet)
                Notice()
                VStack(alignment:.leading,spacing:12) {
                    TextField(app.t("ATTA username","اسم مستخدم ATTA"),text:$name).keyboardType(.asciiCapable)
                        .textContentType(.username).field().disabled(app.hasLink)
                    SecureField(app.t("Password","كلمة السر"),text:$password).textContentType(.password).field()
                    Button(app.t("Link existing ATTA account","ربط حسابي الحالي")) {
                        let pass=password
                        password=""
                        Task {await app.perform {try await app.chooseIdentity(new:false,handle:name,password:pass)}}
                    }.buttonStyle(BlueButton()).disabled(name.isEmpty || password.isEmpty)
                }.panel()
                if !app.hasLink {
                    Toggle(app.t("For a new account, I agree to the terms and have read the privacy notice.",
                                 "لإنشاء حساب جديد، أوافق على الشروط وقرأت سياسة الخصوصية."),isOn:$agreed)
                        .font(.subheadline)
                    Button(app.t("Create a free account with ","إنشاء حساب مجاني باستخدام ")+SocialWire.title(provider)) {
                        Task {await app.perform {try await app.chooseIdentity(new:true,handle:"",password:"")}}
                    }.buttonStyle(BlueButton(plain:true)).disabled(!agreed)
                }
                Button(app.t("Cancel","إلغاء")) {
                    Task {await app.perform {await app.cancelIdentity()}}
                }.frame(maxWidth:.infinity,minHeight:46)
                LegalLinks()
            }.frame(maxWidth:580).padding(20).frame(maxWidth:.infinity)
        }
        .onAppear { if app.hasLink {name=app.title} }
        .disabled(app.working).scrollDismissesKeyboard(.interactively)
        .overlay {if app.working {ProgressView().padding(30).background(.thinMaterial,in:.rect(cornerRadius:16))}}
    }
}

struct IdentityControls:View {
    @EnvironmentObject private var app:Session
    let options:SignInOptions
    @State private var password=""
    @State private var action=""
    @State private var provider=""
    @State private var prompt=false

    private func label(_ method:String)->String{
        let name=SocialWire.title(method)
        if options.linked.contains(method) {
            return (options.password ? app.t("Disconnect ","فصل "):app.t("Verify with ","تأكيد هويتك باستخدام "))+name
        }
        return app.t("Link ","ربط ")+name
    }
    private func perform(_ value:String){
        let task=action, name=provider
        password=""
        Task {await app.perform {
            switch task {
            case "password":try await app.setPassword(value)
            case "unlink":try await app.unlinkMethod(name,password:value)
            default:try await app.beginSignIn(name,purpose:task,password:value)
            }
        }}
    }
    var body:some View {
        if options.canLink && (!app.socialMethods.isEmpty || !options.linked.isEmpty){
            VStack(alignment:.leading,spacing:12){
                Text(app.t("Sign-in methods","طرق تسجيل الدخول")).font(.headline)
                ForEach(SocialWire.methods.filter{app.socialMethods.contains($0) || (options.password && options.linked.contains($0))},id:\.self) { name in
                    Button(label(name)){
                        provider=name
                        action=options.linked.contains(name) ? (options.password ? "unlink":"verify"):"link"
                        if options.password {password="";prompt=true}
                        else {perform("")}
                    }.buttonStyle(BlueButton(plain:true))
                }
                if !options.password {
                    Button(app.t("Add an ATTA password","إضافة كلمة سر لحساب ATTA")){
                        password="";action="password";prompt=true
                    }.buttonStyle(BlueButton(plain:true))
                }
            }.panel()
            .alert(action=="password" ? app.t("New ATTA password","كلمة سر جديدة لحساب ATTA"):label(provider),isPresented:$prompt) {
                SecureField(app.t("ATTA password","كلمة سر ATTA"),text:$password)
                Button(app.t("Cancel","إلغاء"),role:.cancel){password=""}
                Button(app.t("Continue","متابعة")){perform(password)}
            }
        }
    }
}
