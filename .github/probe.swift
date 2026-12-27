import AppKit
import CoreML
import Vision
let w = 600, h = 200
let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Garden party", attributes: [.font: NSFont.systemFont(ofSize: 64)]))
ctx.textPosition = CGPoint(x: 40, y: 80); CTLineDraw(line, ctx)
let image = ctx.makeImage()!
func run(_ name: String, _ set: (VNRecognizeTextRequest) throws -> Void) {
    let r = VNRecognizeTextRequest()
    do {
        try set(r)
        let start = Date()
        try VNImageRequestHandler(cgImage: image).perform([r])
        print(name, "OK", (r.results ?? []).compactMap { $0.topCandidates(1).first?.string }, Date().timeIntervalSince(start))
    } catch { print(name, "FAILED", error, (error as NSError).domain, (error as NSError).code, (error as NSError).userInfo) }
}
print("devices", MLModel.availableComputeDevices)
do { for (s, d) in try VNRecognizeTextRequest().supportedComputeStageDevices { print("stage", s.rawValue, d) } } catch { print(error) }
run("accurate") { $0.recognitionLevel = .accurate }
run("fast") { $0.recognitionLevel = .fast }
run("accurate cpu devices") { r in
    r.recognitionLevel = .accurate
    for (stage, devices) in try r.supportedComputeStageDevices {
        if let cpu = devices.first(where: { if case .cpu = $0 { return true } else { return false } }) { r.setComputeDevice(cpu, for: stage) }
    }
}
run("accurate usesCPUOnly") { $0.recognitionLevel = .accurate; $0.usesCPUOnly = true }
run("accurate rev3") { $0.recognitionLevel = .accurate; $0.revision = 3 }
