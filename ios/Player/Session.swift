import Foundation
import StoreKit
import SwiftUI

// Never offer a production payment to an Apple sandbox reviewer, or the reverse.
enum StoreChannel: String {
    case production = "Production"
    case sandbox = "Sandbox"

    func accepts(_ environment: AppStore.Environment, bundleID: String) -> Bool {
        guard bundleID == "com.attaproductlabs.iptv.ios" else { return false }
        switch self {
        case .production: return environment == .production
        case .sandbox: return environment == .sandbox
        }
    }

    func verifyInstallation() async throws {
        guard case .verified(let application) = try await AppTransaction.shared,
              accepts(application.environment, bundleID: application.bundleID) else { throw Problem("product") }
    }
}

@MainActor
final class Session: ObservableObject {
    static let productID = "com.attaproductlabs.iptv.ios.annual3"
    let relay = TransferCoordinator()
    let saves = SaveQueue()
    let service = PlayerAPI()
    private var linked: LinkedUser?
    private var clock = ContinuousClock.now
    private var checkAt = ContinuousClock.now
    private var offlineSeconds = 0
    private var checking = false
    private var purchases: Task<Void, Never>?
    private var libraryStore: LibraryStorage?
    @Published private(set) var libraryLoaded = false
    @Published var proRequest:ProFeature?
    @Published var showingAccount=false
    var accountRequested=false
    @Published var socialMethods:[String] = []
    @Published var pendingIdentity:String?
    let social = SocialAuthentication()
    private var localOwner = LibraryOwner.guest
    private var expiration:Task<Void,Never>?
    private var ownerGeneration = UUID()
    private var lastClock = 0
    private static let ownerKey = "freeOwner.v1"
    var guestLibrary:Bool { localOwner == .guest }
    var libraryAvailable:Bool { libraryLoaded && localOwner.valid }
    var proMonitorKey:String { (library.link?.id ?? "") + (active ? "_pro":"_free") }

    @Published var arabic: Bool {
        didSet { UserDefaults.standard.set(arabic ? "ar":"en", forKey:"language") }
    }
    @Published var starting = true
    @Published var working = false
    @Published var notice = ""
    @Published var backup = ""
    @Published var account: Account?
    @Published private(set) var license: License?
    @Published private(set) var library = Library()
    @Published var playing: Channel?
    #if DEBUG && targetEnvironment(simulator)
    var galleryPlayerReady = false
    #endif
    @Published var route: LibraryRoute?
    var initialPosition: Double?
    var ownerScope: String? { libraryLoaded ? localOwner.library : nil }
    private var revision = 0
    @Published var catalog: [Channel] = []
    @Published var currentName: String = ""
    @Published var offline = false
    @Published var product: Product?
    @Published private(set) var storeChannel: StoreChannel?
    @Published var storeEnabled = false
    @Published var eligibleToBuy = false
    @Published private(set) var purchaseOption:ApplePurchase?
    private var offerGeneration=UUID()

    var active: Bool {
        guard let license, let linked, libraryAvailable, linked.library == localOwner.library else { return false }
        return ProStatus.valid(issued:license.iat,expires:license.exp,now:Int(Date().timeIntervalSince1970),
                               checked:lastClock,elapsed:Int(clock.duration(to:.now).components.seconds))
    }
    @discardableResult func allow(_ feature:ProFeature) -> Bool {
        if active { return true }
        if proRequest == nil { proRequest=feature }
        return false
    }
    var linkedID: String? { linked?.id }
    var hasLink: Bool { linked != nil }
    func sendFlag(_ text:String,reason:ReportReason,scope:Extras.Scope) async throws -> String {
        let cleaned = AssistantReport.excerpt(text)
        guard let saved = linked,active,scope == extraScope,!cleaned.isEmpty else { throw Problem("request") }
        let reply = try await service.request("feedback",["device":License.deviceID(),"refresh":saved.refresh,
            "reason":reason.rawValue,"excerpt":cleaned,"consent":"review-v1"])
        guard scope == extraScope,reply.ok == true,let code = reply.reference,
              code.utf8.count == 16,code.range(of:#"^[A-Za-z0-9_-]{16}$"#,options:.regularExpression) != nil else { throw Problem("request") }
        return code
    }
    var hasSession: Bool { account != nil && (linked == nil || linked?.library == account?.library) }
    var title: String { account?.handle ?? linked?.handle ?? currentName }

    init() {
        let language = UserDefaults.standard.string(forKey:"language") ?? Locale.preferredLanguages.first ?? "en"
        arabic = language.hasPrefix("ar")
    }

    func t(_ en: String, _ ar: String) -> String { arabic ? ar : en }
    func date(_ stamp: Int) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier:arabic ? "ar_EG":"en_US")
        format.dateStyle = .medium
        return format.string(from:Date(timeIntervalSince1970:TimeInterval(stamp)))
    }

    func start() async {
        guard starting else { return }
        defer { starting = false }
        #if DEBUG
        // The Xcode test target creates a local store before the first StoreKit request.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        #endif
        do {
            linked = try LinkedUser.stored()
            try await openLocalLibrary()
            if let saved = linked { try? await accept(saved,usingCache:true) }
        } catch { show(error) }
        if linked != nil {
            Task { [weak self] in
                await Task.yield()
                await self?.check(force:true)
            }
        }
        purchases = Task { [weak self] in
            for await proof in StoreKit.Transaction.updates {
                guard let self, !Task.isCancelled else { return }
                if self.hasSession && !self.working {
                    await self.perform { try await self.deliver(proof) }
                }
            }
        }
    }

    func show(_ error: Error) {
        if error is CancellationError { return }
        notice = (error as? Problem)?.code ?? "request"
    }

    func perform(_ task: @escaping @MainActor () async throws -> Void) async {
        guard !working else { return }
        working = true
        notice = ""
        defer { working = false }
        do { try await task() } catch { show(error) }
    }

    // A signed device lease can lapse without invalidating a local library.
    private func dropPro() {
        expiration?.cancel()
        expiration=nil
        license=nil
        offline=false
        checkAt=ContinuousClock.now.advanced(by:.seconds(120))
        saves.cancel()
        relay.reset()
        TVDestination.shared.disconnect()
        if case .ask? = route { route=nil }
        if playing?.fromHub == true { playing=nil }
    }
    func checkExpiration(){
        if license != nil && !active { dropPro() }
    }
    func openLocalLibrary() async throws {
        let owner:LibraryOwner
        if let linked {
            owner=LibraryOwner(handle:linked.handle,library:linked.library)
        } else if let saved=try SecureStore.read(Self.ownerKey) {
            owner=try JSONDecoder().decode(LibraryOwner.self,from:saved)
        } else { owner = .guest }
        try await selectOwner(owner)
    }
    private func selectOwner(_ owner:LibraryOwner) async throws {
        guard owner.valid else { throw Problem("storage") }
        if libraryLoaded && localOwner == owner {return}
        let next=LibraryStorage(owner:owner.library)
        let identity=UUID()
        ownerGeneration=identity
        let data:Library
        do {data=try await next.read()} catch {throw Problem("storage")}
        guard ownerGeneration==identity else {throw CancellationError()}
        if owner != .guest {try SecureStore.write(JSONEncoder().encode(owner),Self.ownerKey)}
        if libraryLoaded { reset() }
        localOwner=owner
        currentName=owner.handle
        libraryStore=next
        library=data
        libraryLoaded=true
    }
    func resetToGuest() async throws {
        try await forgetSession()
    }
    private func reset() {
        expiration?.cancel()
        expiration=nil
        saves.cancel()
        relay.reset()
        CoverArt.clearCache()
        revision += 1
        route = nil
        initialPosition = nil
        playing = nil
        catalog = []
        libraryLoaded = false
        libraryStore = nil
        library = Library()
        license = nil
        offline = false
    }

    private func accept(_ saved: LinkedUser, usingCache: Bool = false) async throws {
        var state = saved
        let now = Int(Date().timeIntervalSince1970)
        if usingCache && state.seen > now + 300 { throw Problem("clock") }
        let valid = try License.verified(state.lease, device:License.deviceID(), now:now)
        guard state.library == ownerScope,libraryAvailable else { throw Problem("linked_elsewhere") }
        state.seen = usingCache ? max(state.seen,now) : now
        guard state.seen < valid.exp else {throw Problem("offline")}
        try state.persist()
        linked = state
        currentName = state.handle
        lastClock = state.seen
        clock = .now
        offlineSeconds = valid.exp - state.seen
        checkAt = clock.advanced(by:.seconds(usingCache ? 120 : 900))
        offline = usingCache
        license = valid
        expiration?.cancel()
        let remaining = offlineSeconds
        expiration = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(remaining)) } catch { return }
            self?.checkExpiration()
        }
    }

    func validate() async throws {
        guard let saved = linked else { return }
        let generation=ownerGeneration
        func current() -> Bool {
            generation == ownerGeneration && linked?.id == saved.id && linked?.refresh == saved.refresh && linked?.lease == saved.lease
        }
        do {
            let reply = try await service.request("renew",["device":License.deviceID(),"refresh":saved.refresh])
            guard current() else {throw CancellationError()}
            guard let lease = reply.lease else { throw Problem("license") }
            var next = saved
            next.lease = lease
            try await accept(next)
        } catch let problem as Problem where ["offline","service","rate_limit"].contains(problem.code) {
            guard current() else {return}
            if active {
                // A failed network poll must never restart a monotonic offline window.
                offline=true
                checkAt=ContinuousClock.now.advanced(by:.seconds(120))
                return
            }
            dropPro()
            throw problem
        } catch {
            guard current() else {return}
            dropPro()
            let reason=(error as? Problem)?.code
            if reason == "revoked" { try await forgetSession() }
            if reason == "expired" {checkAt=ContinuousClock.now.advanced(by:.seconds(900))}
            throw error
        }
    }

    func check(force: Bool = false) async {
        checkExpiration()
        guard linked != nil, !starting, !checking, !working, force || .now >= checkAt else { return }
        checking = true
        defer { checking = false }
        do { try await validate() } catch let p as Problem where ["expired","offline","rate_limit","service"].contains(p.code) {
            // Continue free. Details are available when the user opens the plan.
            if force && hasSession {show(p)}
        } catch {show(error)}
    }

    func authenticate(_ action: String, handle: String, password: String, recovery: String) async throws {
        let normalized = handle.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        if let linked, linked.handle != normalized { throw Problem("linked_elsewhere") }
        let result = try await service.request(action,["handle":normalized,"password":password,"backup":recovery])
        try await signedIn(result,recovery:action=="recover")
    }

    func signedIn(_ result:Response,recovery:Bool=false) async throws {
        guard let person=result.account else {throw Problem("sign_in")}
        if let saved=linked, person.library != saved.library {
            _ = try? await service.request("logout",[:])
            throw Problem("linked_elsewhere")
        }
        if recovery {
            dropPro()
            linked=nil
            try LinkedUser.clear()
        }
        let owner=LibraryOwner(handle:person.handle,library:person.library)
        guard owner.valid else {throw Problem("sign_in")}
        backup=result.backup ?? ""
        do { try await selectOwner(owner) }
        catch { _ = try? await service.request("logout",[:]); throw error }
        invalidateOffer()
        account=person
        currentName=person.handle
        pendingIdentity=nil
        // Neither password login nor a social sign-in starts a trial or consumes a seat.
    }

    func enter() async throws {
        guard let person = account else { throw Problem("sign_in") }
        if active && linked?.library == person.library { return }
        do {
            let generation=ownerGeneration
            let reply = try await service.request("ios-link",["device":License.deviceID()])
            guard generation==ownerGeneration,account?.library==person.library,reply.account?.library==person.library else {throw CancellationError()}
            guard let id = reply.id, id.count == 22, let token = reply.refresh, token.count == 43, let lease = reply.lease
            else { throw Problem("license") }
            invalidateOffer()
            try await accept(LinkedUser(handle:person.handle,library:person.library,refresh:token,id:id,lease:lease,seen:0))
            account = reply.account ?? account
            notice = ""
        } catch {
            if let p = error as? Problem, ["expired","trial_used","devices_full"].contains(p.code) {
                try? await loadOffer()
            }
            throw error
        }
    }

    private func approvedPurchase(_ item:Product,choice:String?,canDecline:Bool) async -> ApplePurchase? {
        guard item.id==Self.productID,item.type == .autoRenewable,
              let sub=item.subscription,sub.subscriptionPeriod.unit == .year else {return nil}
        let intro=sub.introductoryOffer
        let eligible=await sub.isEligibleForIntroOffer
        var days:Int?
        if let intro,intro.paymentMode == .freeTrial,intro.price==0,intro.periodCount==1 {
            if intro.period.unit == .day {days=intro.period.value}
            else if intro.period.unit == .week {days=intro.period.value*7}
        }
        let supported:Bool
        if #available(iOS 18.4, *) {supported=canDecline} else {supported=false}
        return ApplePurchase.allowed(choice:choice,termInYears:sub.subscriptionPeriod.value,
            price:item.price,currency:item.priceFormatStyle.currencyCode,introductory:intro != nil,eligible:eligible,
            freeDays:days,canSuppress:supported)
    }

    private func invalidateOffer(){
        offerGeneration=UUID()
        product=nil
        purchaseOption=nil
        storeChannel=nil
        eligibleToBuy=false
    }

    func loadOffer() async throws {
        invalidateOffer()
        guard hasSession,let owner=account?.library else {return}
        let generation=offerGeneration
        let data=try await service.request("ios-plan",["device":License.deviceID(),"offerTerms":ApplePurchase.terms])
        guard generation==offerGeneration,hasSession,account?.library==owner,data.account?.library==owner,
              data.product==Self.productID else {return}
        account=data.account ?? account
        storeEnabled=data.storeEnabled==true
        eligibleToBuy=data.canPurchase==true
        guard storeEnabled,eligibleToBuy,data.offerTerms==ApplePurchase.terms,
              let channel=StoreChannel(rawValue:data.storeEnvironment ?? "") else {return}
        try await channel.verifyInstallation()
        guard let item=try await Product.products(for:[Self.productID]).first,
              let selection=await approvedPurchase(item,choice:data.storeChoice,canDecline:data.canDeclineIntro==true),
              generation==offerGeneration,hasSession,account?.library==owner,eligibleToBuy else {return}
        storeChannel=channel
        purchaseOption=selection
        product=item
    }

    private func deliver(_ proof: VerificationResult<StoreKit.Transaction>) async throws {
        guard hasSession,let owner=account?.library,case .verified(let transaction) = proof,transaction.productID == Self.productID else { throw Problem("transaction") }
        let identity=ownerGeneration
        let reply = try await service.request("ios-transaction",["signedTransaction":proof.jwsRepresentation])
        guard reply.accepted == true, reply.account?.library==owner else { throw Problem("transaction") }
        await transaction.finish()
        guard identity==ownerGeneration,hasSession,account?.library==owner else {throw CancellationError()}
        account = reply.account
        if transaction.revocationDate == nil, let end = transaction.expirationDate, end > Date() {
            if linked == nil { try await enter() } else { try await validate() }
        } else {
            try await validate()
        }
        try await loadOffer()
    }

    func buy() async throws {
        guard hasSession,storeEnabled,eligibleToBuy,let owner=account?.library,let product,
              let channel=storeChannel,let choice=purchaseOption else {throw Problem("product")}
        let generation=offerGeneration
        let application=try await AppTransaction.shared
        guard case .verified(let appProof)=application,channel.accepts(appProof.environment,bundleID:appProof.bundleID),
              let current=try await Product.products(for:[Self.productID]).first,
              current.price==product.price,current.displayPrice==product.displayPrice,
              current.priceFormatStyle.currencyCode==product.priceFormatStyle.currencyCode,
              await approvedPurchase(current,choice:choice.choice,canDecline:choice == .annualWithoutIntro)==choice,
              generation==offerGeneration,hasSession,account?.library==owner else {
            invalidateOffer()
            throw Problem("product")
        }
        var body=["device":try License.deviceID(),"offerTerms":ApplePurchase.terms,"consent":ApplePurchase.terms,
                  "storeChoice":choice.choice,"storeEnvironment":channel.rawValue]
        if choice == .annualWithoutIntro {
            guard #available(iOS 18.4, *) else {throw Problem("product")}
            body["suppressIntro"]="1"
            body["applicationProof"]=application.jwsRepresentation
        }
        let reservation=try await service.request("ios-order",body)
        guard generation==offerGeneration,hasSession,account?.library==owner,
              reservation.storeEnvironment==channel.rawValue,reservation.product==current.id,
              reservation.storeChoice==choice.choice,reservation.offerTerms==ApplePurchase.terms,
              let reservationID=reservation.reservation,reservationID.utf8.count==24,
              let token=reservation.token,let uuid=UUID(uuidString:token) else {throw Problem("product")}
        var options:Set<Product.PurchaseOption>=[.appAccountToken(uuid)]
        if choice == .annualWithoutIntro {
            guard #available(iOS 18.4, *),let signature=reservation.declineSignature,
                  signature.split(separator:".").count==3 else {throw Problem("product")}
            options.insert(.introductoryOfferEligibility(compactJWS:signature))
        }else if reservation.declineSignature != nil {throw Problem("product")}
        let identity=ownerGeneration
        let result=try await current.purchase(options:options)
        guard identity==ownerGeneration,hasSession,account?.library==owner else {throw CancellationError()}
        switch result {
        case .success(let proof): try await deliver(proof)
        case .userCancelled:
            _=try? await service.request("ios-abandon",["reservation":reservationID])
            try? await loadOffer()
        case .pending:
            invalidateOffer()
            throw Problem("pending")
        @unknown default: throw Problem("transaction")
        }
    }

    func restore(sync: Bool) async throws {
        guard hasSession else { throw Problem("sign_in") }
        if sync { try await AppStore.sync() }
        for await entitlement in StoreKit.Transaction.currentEntitlements {
            if case .verified(let item) = entitlement, item.productID == Self.productID {
                try await deliver(entitlement)
                return
            }
        }
        if sync { throw Problem("nothing_to_restore") }
    }

    func remove(_ id: String) async throws {
        if id == linkedID { try await signOut(); return }
        account = try await service.request("remove",["id":id]).account
    }

    func signOut() async throws {
        if let saved = linked {
            do {
                let result = try await service.request("unlink",["device":License.deviceID(),"refresh":saved.refresh])
                guard result.removed == true else { throw Problem("request") }
            } catch let p as Problem where p.code == "revoked" {}
        }
        _ = try? await service.request("logout",[:])
        try await forgetSession()
    }

    func deleteAccount(password: String) async throws {
        guard let account else { throw Problem("sign_in") }
        let result = try await service.request("delete",["password":password,"confirmApple":"delete","confirmPlay":"delete"])
        guard result.ok == true else { throw Problem("request") }
        let store = libraryStore ?? LibraryStorage(owner:account.library)
        let local = (try? await store.read()) ?? library
        var slots:Set<String> = [fingerprint(account.library+"|default")]
        for profile in local.profiles ?? [] { slots.insert(fingerprint(account.library+"|"+profile.id.uuidString)) }
        try await forgetSession()
        var failed = false
        do { try PrivateFiles.erase(owner:account.library,slots:slots) } catch { failed = true }
        try await store.erase()
        if failed { throw Problem("storage") }
    }

    private func forgetSession() async throws {
        ownerGeneration=UUID()
        pendingIdentity=nil
        social.cancel()
        TVDestination.shared.disconnect()
        reset()
        linked = nil
        account = nil
        backup = ""
        currentName = ""
        invalidateOffer()
        storeEnabled = false
        localOwner = .guest
        try SecureStore.write(nil, Self.ownerKey)
        try LinkedUser.clear()
        try await selectOwner(.guest)
    }

    func guestPlaylistsAvailable() async -> Bool {
        guard hasSession, !guestLibrary, library.collections.isEmpty else {return false}
        let guest=LibraryStorage(owner:LibraryOwner.guest.library)
        guard let source=try? await guest.read() else {return false}
        return !source.collections.isEmpty && !guestLibrary && library.collections.isEmpty
    }

    // Only after the owner explicitly chooses a local copy into an empty library.
    func importGuestPlaylists() async throws {
        guard hasSession, !guestLibrary, library.collections.isEmpty else {throw Problem("busy")}
        let scope=mediaScope
        let guest=try await LibraryStorage(owner:LibraryOwner.guest.library).read()
        guard hasSession, !guestLibrary, !guest.collections.isEmpty, library.collections.isEmpty, scope==mediaScope else {throw Problem("busy")}
        var next=library
        next.collections=guest.collections
        next.starred=guest.starred
        next.history=guest.history
        next.moments=guest.moments
        next.activeSource=guest.activeSource
        next.clean()
        try await save(next)
    }

    func save(_ updated: Library) async throws {
        guard libraryAvailable, let store = libraryStore else { throw Problem("sign_in") }
        let original = library
        revision += 1
        let saving = revision
        library = updated
        do { try await store.write(updated) }
        catch {
            if saving == revision, store === libraryStore { library = original }
            throw error
        }
    }

    func add(_ collection: CollectionItem) async throws {
        var updated = library
        if let index = updated.collections.firstIndex(where:{ $0.id == collection.id }) { updated.collections[index] = collection }
        else {
            guard updated.collections.count < 12 else { throw Problem("list_size") }
            updated.collections.append(collection)
        }
        guard updated.collections.reduce(0,{ $0+$1.items.count }) <= 50_000 else { throw Problem("list_size") }
        updated.clean()
        try await save(updated)
    }

    func removeCollection(_ id: UUID) async throws {
        var updated = library
        updated.collections.removeAll { $0.id == id }
        updated.clean()
        try await save(updated)
    }

    func addSamples() async throws {
        let address = URL(string:"https://attaiptv.com/samples/atta-"+(arabic ? "ar":"en")+".m3u")!
        let title = t("ATTA previews","معاينات ATTA")
        let values = try await Playlist.fetch(address,name:title)
        guard values.count == 5, values.allSatisfy({ $0.url.host == "attaiptv.com" && $0.url.path.hasPrefix("/samples/") }) else {
            throw Problem("list_format")
        }
        let previous = library.collections.first { $0.remote == address }
        try await add(CollectionItem(name:title,remote:address,items:values,id:previous?.id ?? UUID()))
    }

    func star(_ item: Channel) async throws {
        var updated = library
        if updated.starred.contains(item.id) { updated.starred.remove(item.id) } else { updated.starred.insert(item.id) }
        try await save(updated)
    }

    func remember(_ item: Channel, seconds: Double, duration: Double) async {
        guard libraryAvailable, item != Channel.demo, library.source(for:item) != nil else { return }
        var updated = library
        let pos = seconds.isFinite && seconds > 0 ? seconds : 0
        updated.history[item.id] = ResumePoint(seconds:pos,duration:duration.isFinite ? max(0,duration):0,touched:Date())
        if updated.history.count > 5000 { updated.clean() }
        do { try await save(updated) } catch { show(error) }
    }

    func clearHistory() async throws {
        var updated = library
        updated.history = [:]
        try await save(updated)
    }
}
