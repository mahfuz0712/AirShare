import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TabView {
            SendView().tabItem { Label("Send", systemImage: "dot.radiowaves.left.and.right") }
            ReceiveView().tabItem { Label("Receive", systemImage: "tray.and.arrow.down") }
            HistoryView().tabItem { Label("Log", systemImage: "clock") }
            SystemView().tabItem { Label("System", systemImage: "gearshape") }
        }
        .alert(model.question?.title ?? "", isPresented: Binding(
            get: { model.question != nil }, set: { _ in }
        ), presenting: model.question) { q in
            Button(q.accept) { q.answer(true) }
            Button("Reject", role: .cancel) { q.answer(false) }
        } message: { q in
            Text(q.detail)
        }
        .safeAreaInset(edge: .top) {
            if !model.notice.isEmpty {
                Button { model.notice = "" } label: {
                    Text("\(model.notice)  ✕").font(.footnote).frame(maxWidth: .infinity).padding(8)
                }
                .background(Hud.panel)
                .foregroundStyle(Hud.accent)
            }
        }
    }
}
