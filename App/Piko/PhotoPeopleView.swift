import SwiftUI

/// The people Piko can recognise, because the user pointed them out.
struct PhotoPeopleView: View {
    let photos: PhotoRecall
    @State private var names: [String] = []
    @State private var error: String?

    var body: some View {
        List {
            Section {
                ForEach(names, id: \.self) { Text($0) }
                    .onDelete { offsets in
                        let gone = offsets.map { names[$0] }
                        Task {
                            do {
                                for name in gone { try await photos.forget(name) }
                                error = nil
                            } catch {
                                self.error = "Piko couldn't forget that name just now."
                            }
                            names = await photos.names()
                        }
                    }
            } footer: {
                Text(error ?? (names.isEmpty
                    ? "Nobody yet. Ask for a photo with someone by name, and Piko will ask which face is theirs."
                    : "Names and faces stay on this iPhone. Swipe left to forget someone."))
            }
        }
        .navigationTitle("People in your photos")
        .task { names = await photos.names() }
    }
}
