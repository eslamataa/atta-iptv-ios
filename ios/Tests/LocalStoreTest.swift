#if DEBUG && targetEnvironment(simulator)
import StoreKit
import StoreKitTest
import XCTest
@testable import AttaPlayer

final class LocalStoreTest: XCTestCase {
    @MainActor
    func testAnnualSubscriptionAndCancellation() async throws {
        let session = try SKTestSession(configurationFileNamed:"LocalLicense")
        session.resetToDefaultState()
        session.storefront = "USA"
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions(); session.resetToDefaultState() }
        let token = UUID()
        var products: [Product] = []
        for _ in 0..<5 {
            try await Task.sleep(for:.milliseconds(650))
            products = try await Product.products(for:[Session.productID])
            if !products.isEmpty { break }
        }
        let product = try XCTUnwrap(products.first)
        XCTAssertEqual(product.id,Session.productID)
        XCTAssertEqual(product.price,10)
        XCTAssertEqual(product.type,.autoRenewable)
        XCTAssertEqual(product.subscription?.subscriptionPeriod.unit,.year)
        XCTAssertEqual(product.subscription?.subscriptionPeriod.value,1)
        let item = try await session.buyProduct(identifier:product.id,options:[.appAccountToken(token)])
        XCTAssertEqual(item.environment,.xcode)
        XCTAssertEqual(item.productID,Session.productID)
        XCTAssertEqual(item.appAccountToken,token)
        XCTAssertNotNil(item.expirationDate)
        try session.disableAutoRenewForTransaction(identifier:.init(item.id))
        try session.refundTransaction(identifier:.init(item.id))
        let current = session.allTransactions()
        XCTAssertTrue(current.contains(where:{ UInt64($0.identifier) == item.id }))
    }
}
#endif
