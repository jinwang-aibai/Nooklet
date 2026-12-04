import CoreGraphics
import NookletCore

func checkScreenshotGeometry() throws {
    let bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let pixels = CGSize(width: 3024, height: 1964)
    let fixedSize = CGSize(width: 1281, height: 721)
    let fixedPoints = CGRect(x: 900.5, y: 600.5, width: fixedSize.width / 2, height: fixedSize.height / 2)
    let clamped = ScreenshotGeometry.moved(fixedPoints, by: CGPoint(x: 100, y: 300), in: bounds)
    try expectEqual(ScreenshotGeometry.pixelRect(clamped, in: bounds, pixels: pixels, fixedSize: fixedSize),
                    CGRect(x: 1743, y: 1243, width: 1281, height: 721))

    let reversed = CGRect(x: 112.5, y: 120.5, width: -90, height: -38)
    try expectEqual(ScreenshotGeometry.pixelRect(reversed, in: bounds, pixels: pixels),
                    CGRect(x: 45, y: 165, width: 180, height: 76))
    let clipped = CGRect(x: -5, y: 34, width: 50, height: 20)
    try expectEqual(ScreenshotGeometry.pixelRect(clipped, in: bounds, pixels: pixels),
                    CGRect(x: 0, y: 68, width: 90, height: 40))
    try expectEqual(ScreenshotGeometry.pixelRect(clipped, in: bounds, pixels: pixels, fixedSize: CGSize(width: 4000, height: 800)),
                    .zero)
}
