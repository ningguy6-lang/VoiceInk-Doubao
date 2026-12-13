// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Always reachable while work is running, even after changing modes or
/// dismissing a reminder. Keep inputs, file paths and script bodies out of the menu.
struct RunningCommandsMenu: View {
    @ObservedObject private var pool = ScriptExecutionPool.shared

    var body: some View {
        if !pool.runningCommands.isEmpty {
            Menu {
                ForEach(pool.runningCommands) { item in
                    Button {
                        pool.cancel(item.id)
                    } label: {
                        let time = item.started.formatted(date: .omitted, time: .standard)
                        Label("停止「\(item.title)」 · \(time)", systemImage: "stop.circle")
                    }
                }
            } label: {
                Label("运行中 (\(pool.runningCommands.count))", systemImage: "play.circle")
            }
            .fixedSize()
            .help("按开始时间列出任务，可单独停止")
        }
    }
}
