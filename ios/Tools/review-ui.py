# Build a disposable, simulator-only UI test using an offline StoreKit product.
# Never write to the release checkout or inject fixtures into a device build.
from pathlib import Path
import os

base = Path.cwd().resolve()
assert base.is_relative_to(Path(os.environ["RUNNER_TEMP"]).resolve())
assert os.environ.get("ATTA_STORE_ONLY") == "1"

def change(file, before, after):
    path = base / file
    body = path.read_text()
    assert body.count(before) == 1, file
    path.write_text(body.replace(before, after))

# A fixture in the test copy supplies the view model where it would normally
# ask the account service. The tested SwiftUI hierarchy and labels are unchanged.
change("Player/Accounts.swift", "try? await app.loadOffer()", "await Task.yield()")
change("Player/Session.swift", "    private func invalidateOffer()", """
    #if DEBUG && targetEnvironment(simulator)
    func displayTestProduct(_ item: Product) {
        precondition(ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil)
        account = Account(handle: "ATTA", library: "local-preview", paidUntil: 0,
                          trialEnd: 1, devices: [], now: 2, store: nil, previousTrial: true,
                          pro: nil, signIn: nil)
        product = item
        eligibleToBuy = true
        storeEnabled = true
        purchaseOption = .annual
    }
    #endif

    private func invalidateOffer()""")

change("Tests/LocalStoreTest.swift", "import StoreKitTest", "import StoreKitTest\nimport UIKit\nimport SwiftUI")
change("Tests/LocalStoreTest.swift", "        let item = try await session.buyProduct", """
        try await snapshot(product, arabic: false)
        try await snapshot(product, arabic: true)
        let item = try await session.buyProduct""")
change("Tests/LocalStoreTest.swift", "    @MainActor\n    func testAnnual", r"""
    @MainActor
    private func snapshot(_ product: Product, arabic: Bool) async throws {
        let model = Session()
        model.arabic = arabic
        model.displayTestProduct(product)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        let host = UIHostingController(rootView: AccountView().language(model))
        host.view.backgroundColor = UIColor(Color.page)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        try await Task.sleep(for: .seconds(1))
        host.view.layoutIfNeeded()
        let area = window.bounds
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = scene.screen.scale
        let shot = UIGraphicsImageRenderer(bounds:area, format:format).pngData { _ in
            XCTAssertTrue(window.drawHierarchy(in:area, afterScreenUpdates:true))
        }
        XCTAssertGreaterThan(shot.count, 45000)
        let dir = FileManager.default.urls(for:.documentDirectory, in:.userDomainMask)[0]
        try shot.write(to:dir.appendingPathComponent(arabic ? "Annual-ar.png" : "Annual-en.png"),options: .atomic)
    }
    @MainActor
    func testAnnual""")
change("Tools/validate.sh", 'PHONE="$(pick iPhone)"', 'PHONE="$(pick iPad)"')
change("Tools/validate.sh", "  exit 0\nfi\ngrep -Eq", """  app="$(xcrun simctl get_app_container "$PHONE" com.attaproductlabs.iptv.ios data)"
  mkdir -p "$OUT/Review"
  for locale in en ar; do
    cp "$app/Documents/Annual-$locale.png" "$OUT/Review/"
    sips -g pixelWidth -g pixelHeight "$OUT/Review/Annual-$locale.png"
  done
  exit 0
fi
grep -Eq""")
