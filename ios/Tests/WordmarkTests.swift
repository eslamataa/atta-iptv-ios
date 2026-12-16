import SwiftUI
import UIKit
import XCTest
@testable import AttaPlayer

final class WordmarkTests: XCTestCase {
    func testShortWelcomeReservesSpaceForAllFourActions() {
        for size in [CGSize(width:478,height:268),CGSize(width:558,height:287),
                     CGSize(width:664,height:365),CGSize(width:812,height:402)] {
            let layout = LibraryWelcomeLayout(size:size,type:.large)
            XCTAssertTrue(layout.split)
            XCTAssertFalse(layout.paired)
            XCTAssertGreaterThanOrEqual(layout.width - layout.artworkWidth - layout.gap, 228)
            XCTAssertLessThanOrEqual(4 * 52 + 3 * 9 + 2 * layout.inset, size.height)
            XCTAssertLessThanOrEqual(layout.artworkWidth * 600 / 1250 + 116, size.height)
            XCTAssertLessThanOrEqual(layout.width + 2 * layout.inset,size.width)
        }
    }
    func testWelcomeFollowsTabletWindowsAndAccessibility() {
        let landscape = LibraryWelcomeLayout(size:.init(width:1010,height:803),type:.large)
        XCTAssertTrue(landscape.paired)
        XCTAssertFalse(landscape.split)
        let portrait = LibraryWelcomeLayout(size:.init(width:830,height:1240),type:.large)
        XCTAssertFalse(portrait.paired)
        XCTAssertEqual(portrait.width,portrait.artworkWidth)
        for size in [CGSize(width:240,height:320),CGSize(width:726,height:384),
                     CGSize(width:992,height:695),CGSize.zero] {
            let layout = LibraryWelcomeLayout(size:size,type:.accessibility3)
            XCTAssertFalse(layout.split)
            XCTAssertFalse(layout.paired)
            XCTAssertEqual(layout.width,layout.artworkWidth)
            XCTAssertGreaterThanOrEqual(layout.width,0)
        }
    }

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
