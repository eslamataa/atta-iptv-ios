import Foundation
import UIKit
@preconcurrency import AuthenticationServices

@MainActor
final class SocialAuthentication: NSObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding, ASWebAuthenticationPresentationContextProviding {
    private var continuation:CheckedContinuation<[String:String],Error>?
    private var apple:ASAuthorizationController?
    private var browser:ASWebAuthenticationSession?
    private var state=""
    private var ticket=UUID()
    private var deadline:Task<Void,Never>?
    private var window:UIWindow?

    func start(method:String,challenge:Response) async throws -> [String:String] {
        guard continuation == nil else {throw Problem("busy")}
        guard let anchor=UIApplication.shared.connectedScenes
            .compactMap({$0 as? UIWindowScene})
            .filter({$0.activationState == .foregroundActive})
            .compactMap({$0.keyWindow}).first else {throw Problem("identity_unavailable")}
        window=anchor
        let nonce=UUID()
        ticket=nonce
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { reply in
                continuation=reply
                deadline=Task { [weak self] in
                    do {try await Task.sleep(for:.seconds(580))} catch {return}
                    guard self?.ticket==nonce else {return}
                    self?.end(.failure(Problem("identity_expired")))
                }
                if method=="apple",challenge.native==true,let value=challenge.state,
                   let seed=challenge.nonce,SocialWire.apple(state:value,nonce:seed) {
                    let request=ASAuthorizationAppleIDProvider().createRequest()
                    request.state=value
                    request.nonce=seed
                    state=value
                    let controller=ASAuthorizationController(authorizationRequests:[request])
                    controller.presentationContextProvider=self
                    controller.delegate=self
                    apple=controller
                    controller.performRequests()
                }else if challenge.native==false,
                        let destination=SocialWire.web(method,challenge.authorizationUrl ?? "") {
                    let auth=ASWebAuthenticationSession(url:destination, callbackURLScheme:SocialWire.callbackScheme) { [weak self] url,error in
                        Task { @MainActor in
                            guard let self, self.ticket==nonce else {return}
                            guard error==nil,let url,let payload=SocialWire.capsule(url) else {
                                self.end(.failure(Problem("identity_cancelled")))
                                return
                            }
                            self.end(.success(["capsule":payload]))
                        }
                    }
                    browser=auth
                    auth.presentationContextProvider=self
                    auth.prefersEphemeralWebBrowserSession=true
                    if !auth.start(){end(.failure(Problem("identity_unavailable")))}
                }else {end(.failure(Problem("identity_invalid")))}
            }
        } onCancel: {
            Task { @MainActor [weak self] in if self?.ticket==nonce { self?.cancel() } }
        }
    }
    func presentationAnchor(for controller:ASAuthorizationController)->ASPresentationAnchor {window ?? UIWindow()}
    func presentationAnchor(for session:ASWebAuthenticationSession)->ASPresentationAnchor {window ?? UIWindow()}
    func authorizationController(controller:ASAuthorizationController,didCompleteWithAuthorization authorization:ASAuthorization) {
        guard controller === apple else {return}
        guard let user=authorization.credential as? ASAuthorizationAppleIDCredential,
              user.state==state, let data=user.authorizationCode,(5...2048).contains(data.count),
              let code=String(data:data,encoding:.utf8) else {end(.failure(Problem("identity_invalid")));return}
        end(.success(["code":code,"state":state]))
    }
    func authorizationController(controller:ASAuthorizationController,didCompleteWithError error:Error){
        guard controller === apple else {return}
        end(.failure(Problem((error as? ASAuthorizationError)?.code == .canceled ? "identity_cancelled":"identity_unavailable")))
    }
    private func end(_ result:Result<[String:String],Error>){
        let callback=continuation
        ticket=UUID()
        continuation=nil
        deadline?.cancel()
        deadline=nil
        if case .failure=result { browser?.cancel() }
        browser=nil
        apple?.delegate=nil
        apple=nil
        window=nil
        state=""
        callback?.resume(with:result)
    }
    func cancel(){end(.failure(CancellationError()))}
}

extension Session {
    func loadSignInOptions() async {
        guard let methods=try? await service.request("idp-options",["client":"ios"]).providers,
              !Task.isCancelled else {return}
        // Keep Apple prominent whenever a third-party login is offered on iOS.
        socialMethods=methods.contains("apple") ? SocialWire.methods.filter{methods.contains($0)} : []
    }
    func beginSignIn(_ name:String,purpose:String="sign-in",password:String="") async throws {
        guard socialMethods.contains(name),["sign-in","verify","link"].contains(purpose),
              (purpose=="sign-in") == !hasSession,pendingIdentity==nil else { throw Problem("identity_invalid") }
        var body=["client":"ios","provider":name,"purpose":purpose]
        if purpose=="link" {body["password"]=password}
        let challenge=try await service.request("idp-begin",body)
        let payload=try await social.start(method:name,challenge:challenge)
        let reply=try await service.request("idp-finish",payload)
        if reply.chooseAccount==true {
            guard reply.agreement==SocialWire.agreement, reply.provider==name, purpose=="sign-in",
                  !hasSession else {throw Problem("identity_invalid")}
            pendingIdentity=name
        }else{
            try await signedIn(reply)
        }
    }
    func chooseIdentity(new:Bool,handle:String,password:String) async throws {
        guard pendingIdentity != nil, !hasSession, !new || !hasLink else {throw Problem("identity_expired")}
        var body=["choice":new ? "new":"existing","agreement":SocialWire.agreement]
        if !new {
            body["handle"]=handle.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
            body["password"]=password
        }
        let result=try await service.request("idp-resolve",body)
        try await signedIn(result)
    }
    func cancelIdentity() async {
        pendingIdentity=nil
        _ = try? await service.request("idp-resolve",["choice":"cancel"])
    }
    func unlinkMethod(_ method:String,password:String) async throws {
        guard hasSession, SocialWire.methods.contains(method) else {throw Problem("sign_in")}
        let result=try await service.request("idp-unlink",["provider":method,"password":password])
        try await signedIn(result)
    }
    func setPassword(_ password:String) async throws {
        guard hasSession,(12...72).contains(password.utf8.count) else {throw Problem("password")}
        let result=try await service.request("idp-password",["password":password])
        try await signedIn(result)
    }
}
