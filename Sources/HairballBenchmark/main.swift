import Foundation
import Hairball
import HairballUI

@inline(never)
func consume(_ document: Document) -> Int {
    var result = document.blocks.count
    if ProcessInfo.processInfo.environment["HAIRBALL_BENCH_SKIP_PLAINTEXT"] == "1" {
        return result
    }
    result &+= document.plainText.count
    return result
}

func makeSample(repetitions: Int) -> String {
    let unit = """
    # Hairball Parser Benchmark

    Paragraph with **bold text**, *italic text*, `inline code`, ~~deleted text~~, [a link](https://example.com), and ![alt text](https://example.com/image.png).

    - [x] completed item
    - [ ] pending item with **strong** words
    - nested-looking continuation text

    1. first ordered item
    2. second ordered item with `code`

    | Name | Value | Notes |
    |:-----|------:|:-----:|
    | alpha | 123 | centered |
    | beta | 456 | more text |

    > Quoted paragraph with **formatting** and a [reference](https://example.com/ref).

    ```swift
    struct Example {
        let value: Int
        func render() -> String { "value: \\(value)" }
    }
    ```

    <div class="notice">inline html-ish block</div>

    """

    return Array(repeating: unit, count: repetitions).joined(separator: "\n")
}

let repetitions = Int(ProcessInfo.processInfo.environment["HAIRBALL_BENCH_REPETITIONS"] ?? "") ?? 250
let iterations = Int(ProcessInfo.processInfo.environment["HAIRBALL_BENCH_ITERATIONS"] ?? "") ?? 40
let warmups = Int(ProcessInfo.processInfo.environment["HAIRBALL_BENCH_WARMUPS"] ?? "") ?? 5
let mode = ProcessInfo.processInfo.environment["HAIRBALL_BENCH_MODE"] ?? "document"
let markdown = makeSample(repetitions: repetitions)
let parserOptions: ParseOptions = ProcessInfo.processInfo.environment["HAIRBALL_BENCH_FALLBACK"] == "1"
    ? [.parseBlockDirectives, .parseSymbolLinks]
    : .default
let parser = MarkdownParser(options: parserOptions)
let processor = LatexTransformer()
let skipProcessor = ProcessInfo.processInfo.environment["HAIRBALL_BENCH_SKIP_PROCESSOR"] == "1"

func makeLitterFragments(repetitions: Int) -> [String] {
    if let single = ProcessInfo.processInfo.environment["HAIRBALL_BENCH_FRAGMENT"] {
        return Array(repeating: single, count: repetitions * 6)
    }
    let fragments = [
        "Paragraph with **bold text**, *italic text*, `inline code`, [a link](https://example.com), and a short equation $E = mc^2$.",
        "- [x] completed item\n- [ ] pending item with **strong** words\n- nested-looking continuation text",
        "| Name | Value | Notes |\n|:-----|------:|:-----:|\n| alpha | 123 | centered |\n| beta | 456 | more text |",
        "> Quoted paragraph with **formatting** and a [reference](https://example.com/ref).",
        "## Work summary\nThe implementation changed `MarkdownParser` and kept the public API stable.",
        "$$\nf(x) = x^2 + 2x + 1\n$$",
    ]
    return Array(repeating: fragments, count: repetitions).flatMap { $0 }
}

let fragments = makeLitterFragments(repetitions: repetitions)

@MainActor
func runStreamingBenchmark(markdown: String, iterations: Int, warmups: Int) {
    let chunks = markdown.split(separator: " ", omittingEmptySubsequences: false).map { String($0) + " " }
    var checksum = 0
    for _ in 0..<warmups {
        let renderer = StreamingMarkdownRenderer(processors: [LatexTransformer()], throttleInterval: 0)
        for chunk in chunks {
            renderer.append(chunk)
        }
        checksum &+= renderer.blocks.count
    }

    var samples: [Double] = []
    samples.reserveCapacity(iterations)
    for _ in 0..<iterations {
        let renderer = StreamingMarkdownRenderer(processors: [LatexTransformer()], throttleInterval: 0)
        let start = DispatchTime.now().uptimeNanoseconds
        for chunk in chunks {
            renderer.append(chunk)
        }
        let end = DispatchTime.now().uptimeNanoseconds
        checksum &+= renderer.blocks.count
        samples.append(Double(end - start) / 1_000_000.0)
    }
    samples.sort()
    let mean = samples.reduce(0, +) / Double(samples.count)
    print("bytes: \(markdown.utf8.count)")
    print("mode: streaming-renderer")
    print("chunks: \(chunks.count)")
    print("iterations: \(iterations)")
    print(String(format: "best_ms: %.3f", samples.first ?? 0))
    print(String(format: "median_ms: %.3f", samples[samples.count / 2]))
    print(String(format: "mean_ms: %.3f", mean))
    print(String(format: "worst_ms: %.3f", samples.last ?? 0))
    print("checksum: \(checksum)")
}

if mode == "streaming-renderer" {
    runStreamingBenchmark(markdown: markdown, iterations: iterations, warmups: warmups)
    exit(0)
}

func runFullReparseStreamingBenchmark(markdown: String, iterations: Int, warmups: Int) {
    let chunks = markdown.split(separator: " ", omittingEmptySubsequences: false).map { String($0) + " " }
    let parser = MarkdownParser(options: parserOptions)
    let processor = LatexTransformer()
    var checksum = 0
    for _ in 0..<warmups {
        var accumulated = ""
        for chunk in chunks {
            accumulated += chunk
            checksum &+= consume(processor.process(parser.parse(accumulated)))
        }
    }

    var samples: [Double] = []
    samples.reserveCapacity(iterations)
    for _ in 0..<iterations {
        var accumulated = ""
        let start = DispatchTime.now().uptimeNanoseconds
        for chunk in chunks {
            accumulated += chunk
            checksum &+= consume(processor.process(parser.parse(accumulated)))
        }
        let end = DispatchTime.now().uptimeNanoseconds
        samples.append(Double(end - start) / 1_000_000.0)
    }
    samples.sort()
    let mean = samples.reduce(0, +) / Double(samples.count)
    print("bytes: \(markdown.utf8.count)")
    print("mode: streaming-full-reparse")
    print("parser_options: \(parserOptions.rawValue)")
    print("chunks: \(chunks.count)")
    print("iterations: \(iterations)")
    print(String(format: "best_ms: %.3f", samples.first ?? 0))
    print(String(format: "median_ms: %.3f", samples[samples.count / 2]))
    print(String(format: "mean_ms: %.3f", mean))
    print(String(format: "worst_ms: %.3f", samples.last ?? 0))
    print("checksum: \(checksum)")
}

if mode == "streaming-full-reparse" {
    runFullReparseStreamingBenchmark(markdown: markdown, iterations: iterations, warmups: warmups)
    exit(0)
}

var checksum = 0
for _ in 0..<warmups {
    if mode == "litter-fragments" {
        for fragment in fragments {
            let parsed = parser.parse(fragment)
            checksum &+= consume(skipProcessor ? parsed : processor.process(parsed))
        }
    } else {
        checksum &+= consume(parser.parse(markdown))
    }
}

var samples: [Double] = []
samples.reserveCapacity(iterations)

for _ in 0..<iterations {
    let start = DispatchTime.now().uptimeNanoseconds
    if mode == "litter-fragments" {
        for fragment in fragments {
            let parsed = parser.parse(fragment)
            let document = skipProcessor ? parsed : processor.process(parsed)
            checksum &+= consume(document)
        }
    } else {
        let document = parser.parse(markdown)
        checksum &+= consume(document)
    }
    let end = DispatchTime.now().uptimeNanoseconds
    samples.append(Double(end - start) / 1_000_000.0)
}

samples.sort()
let total = samples.reduce(0, +)
let mean = total / Double(samples.count)
let median = samples[samples.count / 2]
let best = samples.first ?? 0
let worst = samples.last ?? 0

print("bytes: \(markdown.utf8.count)")
print("mode: \(mode)")
print("parser_options: \(parserOptions.rawValue)")
print("skip_processor: \(skipProcessor)")
if mode == "litter-fragments" {
    print("fragments: \(fragments.count)")
    print("fragment_bytes: \(fragments.reduce(0) { $0 + $1.utf8.count })")
}
print("iterations: \(iterations)")
print(String(format: "best_ms: %.3f", best))
print(String(format: "median_ms: %.3f", median))
print(String(format: "mean_ms: %.3f", mean))
print(String(format: "worst_ms: %.3f", worst))
print("checksum: \(checksum)")
