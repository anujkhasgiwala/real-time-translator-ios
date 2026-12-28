import CoreGraphics
import CoreText
import Darwin
import Foundation
import ImageIO
import Testing
@testable import GemmaEngine

/// Image translation against the real model, gated on GEMMA_MODEL like
/// LiteRTGemmaModelTests. Each test loads its own model and logs the process's memory
/// footprint, so run them one at a time (`--filter`) to compare loads with and
/// without the vision encoder.
@Suite(
    .serialized,
    .timeLimit(.minutes(10)),  // the first GPU load fills the cache, which takes minutes
    .enabled(if: RealModel.url != nil, "set GEMMA_MODEL to a .litertlm file")
)
struct ImageTranslationTests {
    @Test func readsAndTranslatesASpanishSign() async throws {
        let model = try await Self.load(loadsVision: true)
        // Speech still works with the vision encoder loaded.
        let parsed = try await RealModel.translateHotelPhrase(model)
        #expect(parsed.target.lowercased().contains("hotel"))
        print("[audio] vision true: footprint \(Self.footprintMB()) MB (peak \(Self.peakFootprintMB()) MB)")
        let image = try Self.renderSign(["SALIDA DE EMERGENCIA", "No fumar"])

        let start = ContinuousClock.now
        var firstText: Duration?
        var raw = ""
        for try await piece in model.translateImage(
            imageData: image,
            systemPrompt: "You read the text in photos and translate it.",
            userPrompt: """
                Read the Spanish text in this image and translate it to English. \
                Answer in exactly two lines:
                Spanish: <the text in the image>
                English: <its English translation>
                """
        ) {
            if firstText == nil { firstText = start.duration(to: .now) }
            raw += piece
        }
        let total = start.duration(to: .now)
        print("[image] first text \(firstText.map(\.description) ?? "none"), total \(total), footprint \(Self.footprintMB()) MB (peak \(Self.peakFootprintMB()) MB)")
        print("[image] answer:\n\(raw)")

        let english = raw.components(separatedBy: "\n")
            .first { $0.lowercased().hasPrefix("english:") } ?? raw
        #expect(english.lowercased().contains("exit"))
    }

    @Test func withoutTheVisionEncoderItThrows() async throws {
        let model = try await Self.load(loadsVision: false)
        await #expect(throws: LiteRTGemmaModel.VisionNotLoaded.self) {
            for try await _ in model.translateImage(imageData: Data(), systemPrompt: "", userPrompt: "") {}
        }
        // The audio path still works on the same model.
        let parsed = try await RealModel.translateHotelPhrase(model)
        #expect(parsed.target.lowercased().contains("hotel"))
        print("[audio] vision false: footprint \(Self.footprintMB()) MB (peak \(Self.peakFootprintMB()) MB)")
    }

    // MARK: - Helpers

    static let cache = RealModel.cache.deletingLastPathComponent()
        .appendingPathComponent("litert-cache-ImageTranslationTests")

    /// GPU, as on the phone.
    static func load(loadsVision: Bool) async throws -> LiteRTGemmaModel {
        var settings = LiteRTGemmaModel.Settings()
        settings.backend = .gpu
        settings.seed = 0
        settings.loadsVision = loadsVision
        let before = footprintMB()
        let start = ContinuousClock.now
        let model = try await LiteRTGemmaModel.load(
            modelURL: try #require(RealModel.url),
            cacheDirectory: cache,
            settings: settings
        )
        print("[load] vision \(loadsVision): \(start.duration(to: .now)), footprint \(before) -> \(footprintMB()) MB (peak \(peakFootprintMB()) MB)")
        return model
    }

    /// Black text on white, 800x400, as PNG.
    static func renderSign(_ lines: [String]) throws -> Data {
        let width = 800, height = 400
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 56, nil)
        let black = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        for (index, text) in lines.enumerated() {
            let attributed = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): black,
            ])
            let line = CTLineCreateWithAttributedString(attributed)
            let lineWidth = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.textPosition = CGPoint(
                x: (Double(width) - lineWidth) / 2,
                y: Double(height) * (0.62 - 0.3 * Double(index))
            )
            CTLineDraw(line, context)
        }
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func footprintMB() -> Int { Int(vmInfo()?.phys_footprint ?? 0) / 1_048_576 }
    static func peakFootprintMB() -> Int { Int(vmInfo()?.ledger_phys_footprint_peak ?? 0) / 1_048_576 }

    private static func vmInfo() -> task_vm_info_data_t? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info : nil
    }
}
