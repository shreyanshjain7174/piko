import Observation
import SwiftUI

/// DEBUG developer tool: runs Piko's scored decision benchmark on a physical iPhone.
/// Launch with `-bench afm|afm-advanced|mlx:<name>|remote [-benchCount N]`; see `BenchRunner`.
@main
struct PikoBenchApp: App {
    @State private var status = BenchStatus()

    var body: some Scene {
        WindowGroup {
            BenchView(status: status)
                .task { await BenchRunner.run(status: status) }
        }
    }
}

/// Recent progress lines for the on-screen log; stdout carries the full record.
@MainActor
@Observable
final class BenchStatus {
    private(set) var lines: [String] = []

    func append(_ line: String) {
        lines.append(line)
        if lines.count > 60 { lines.removeFirst(lines.count - 60) }
    }
}

struct BenchView: View {
    let status: BenchStatus

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("PikoBench").font(.headline)
                ForEach(Array(status.lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption.monospaced())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
    }
}
