import CoreGraphics
import CoreImage
import Foundation

let url = URL(fileURLWithPath: "Farsill/Lake.jpg")
guard let source = CIImage(contentsOf: url), let small = Analysis.scaled(source),
    let pixels = Analysis.pixels(small)
else { fatalError("Could not read lake fixture") }
precondition(pixels.width == 384 && pixels.height == 512)
precondition(Analysis.reduced(small, width: 240)?.height == 320)

func check(_ name: String, enabled: Bool, memory: UInt64 = 4 << 30, heat: Int = 0, timeLimit: TimeInterval? = nil)
{
    let done = DispatchSemaphore(value: 0)
    let start = ProcessInfo.processInfo.systemUptime
    let job = FrameSuggestion(enabled: enabled, minimum: 0.1, memory: memory, heat: heat, timeLimit: timeLimit) {
        result in
        let seconds = ProcessInfo.processInfo.systemUptime - start
        print("Landscape \(name) · \(result.source) · \(result.choices.count) options · \(Int(seconds*1000)) ms")
        precondition(!result.choices.isEmpty)
        if !enabled { precondition(result.source == .basic) }
        if enabled && heat >= 2 { precondition(result.source == .fallback) }
        if result.source == .ai { precondition(enabled && result.choices.count <= 3) }
        for option in result.choices {
            precondition(Framing.unit.contains(option.frame) && option.frame.width >= 0.1)
        }
        done.signal()
    }
    job.start(image: small, pixels: pixels)
    precondition(done.wait(timeout: .now() + (timeLimit ?? 1) + 2) == .success, "No timely response")
    precondition(done.wait(timeout: .now() + 0.05) == .timedOut, "Duplicate result")
}

let cancelled = FrameSuggestion(enabled: true, minimum: 0.1) { _ in fatalError("Cancelled work completed") }
cancelled.cancel()
cancelled.start(image: small, pixels: pixels)
check("disabled", enabled: false)
check("thermal", enabled: true, heat: 2)
check("compact cold", enabled: true)
// Separate framework availability from the interactive response target.
check("model integration", enabled: true, timeLimit: 30)
check("compact repeat", enabled: true)
check("standard", enabled: true, memory: 8 << 30)
check("standard integration", enabled: true, memory: 8 << 30, timeLimit: 30)
