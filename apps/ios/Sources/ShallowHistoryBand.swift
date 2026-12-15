import SwiftUI
import UIKit

/// 取り足している間か（帯のボタンを止め、回る印を出す）。
@Observable final class ShallowBandState {
    var running = false
}

/// shallow clone の History の最後の行の下に置く帯（macOS の ShallowHistoryBand と同じ）。ここより古い履歴を
/// 取得していないことを言い、取り足すボタン（Fetch More・Fetch All）を並べる。
struct ShallowHistoryBand: View {
    let state: ShallowBandState
    let run: ([String: Any]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Older history isn’t fetched (shallow clone)")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                DeepenControls(run: run)
                    .font(.subheadline)
                    .disabled(state.running)
                Spacer()
                if state.running { ProgressView() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            // 最後の行との境目に、途切れたことを表す点線。
            Line()
                .stroke(Color(uiColor: .separator), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(height: 1)
        }
        .accessibilityElement(children: .contain)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return path
        }
    }

    static let height: CGFloat = 80
}
