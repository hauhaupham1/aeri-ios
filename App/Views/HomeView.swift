import SwiftUI

struct HomeView: View {
    @State private var page: HomePage?
    @State private var chip: Chip?
    @State private var more = false
    @State private var account = Account.shared
    private var reload: Int { account.version }

    var body: some View {
        Loading(key: "\(chip?.title ?? "")|\(reload)") { () -> HomePage in
            let p = try await Core.home(chip?.params)
            page = p
            return p
        } content: { first in
            feed(page ?? first)
        }
        .id("\(chip?.title ?? "")|\(reload)")
        .navigationTitle("Home")
        .onChange(of: account.version) { page = nil; chip = nil }
    }

    private func feed(_ p: HomePage) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(p.chips, id: \.title) { c in
                            let on = chip?.title == c.title
                            Button(c.title) { page = nil; chip = on ? nil : c }
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(on ? .black : .white)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(on ? Color.white : .white.opacity(0.12), in: .capsule)
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                ForEach(Array(p.shelves.enumerated()), id: \.offset) { ShelfView(shelf: $0.element) }
                if p.next != nil { ProgressView().frame(maxWidth: .infinity).onAppear(perform: loadMore) }
            }
            .padding(.vertical, 8)
        }
        .refreshable {
            if let p = try? await Core.home(chip?.params) { page = p }
        }
    }

    private func loadMore() {
        guard !more, let token = page?.next else { return }
        more = true
        Task {
            defer { more = false }
            guard let next = try? await Core.homeMore(token) else { page?.next = nil; return }
            guard page?.next == token else { return }
            page?.shelves += next.shelves
            page?.next = next.shelves.isEmpty ? nil : next.next
        }
    }
}

struct MoodView: View {
    var mood: Mood
    var body: some View {
        Loading(key: mood) { try await Core.mood(mood.params) } content: { p in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(Array(p.shelves.enumerated()), id: \.offset) { ShelfView(shelf: $0.element) }
                }
                .padding(.vertical, 8)
            }
        }
        .navigationTitle(mood.title)
    }
}
