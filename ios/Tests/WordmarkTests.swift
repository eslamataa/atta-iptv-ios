import SwiftUI
import UIKit
import XCTest
@testable import AttaPlayer

final class WordmarkTests: XCTestCase {
    @MainActor
    func testWordmarkRetainsThePlayDirectionAndProportions() async throws {
        let artwork = try XCTUnwrap(UIImage(named: "ATTAWordmark"))
        XCTAssertEqual(artwork.size.width, 264, accuracy: 0.1)
        XCTAssertEqual(artwork.size.width / artwork.size.height, CGFloat(1964) / 372, accuracy: 0.03)
        for width: CGFloat in [140, 180, 212, 264] {
            var images = [Data]()
            for layout in [LayoutDirection.leftToRight, LayoutDirection.rightToLeft] {
                let renderer = ImageRenderer(content: ATTAWordmark(maxWidth: width)
                    .environment(\.layoutDirection, layout))
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertEqual(image.size.width, width, accuracy: 0.6)
                XCTAssertEqual(image.size.height, width * 372 / 1964, accuracy: 0.7)
                images.append(try XCTUnwrap(image.pngData()))
            }
            XCTAssertEqual(images[0], images[1])
        }
    }
}
