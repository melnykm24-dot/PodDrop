import SwiftUI

struct HistoryView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Історія").font(.title2.bold())
                Spacer()
                Button("Очистити") { state.db.history.removeAll(); state.save() }
                    .disabled(state.db.history.isEmpty)
            }
            .padding(16)
            List(state.db.history) { e in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: e.isError ? "exclamationmark.triangle.fill" : "checkmark.circle")
                        .foregroundStyle(e.isError ? .red : .green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.text).textSelection(.enabled)
                        Text(Fmt.date.string(from: e.date)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .overlay { if state.db.history.isEmpty { Text("Тут з'являтиметься все, що програма робила").foregroundStyle(.secondary) } }
        }
    }
}
