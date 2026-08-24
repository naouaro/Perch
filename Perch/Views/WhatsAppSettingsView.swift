import SwiftUI

/// WhatsApp link management, surfaced in the unified Settings. The chat board
/// itself lives in the WhatsApp tab; this is just connect/disconnect.
struct WhatsAppSettingsView: View {
    #if os(macOS)
    @ObservedObject private var baileys = WhatsAppBaileysClient.shared
    @State private var showingLink = false
    #endif

    var body: some View {
        Form {
            #if os(macOS)
            Section {
                if baileys.connectionState.isConnected {
                    Label("WhatsApp is linked", systemImage: "link.circle.fill")
                        .foregroundStyle(.green)
                    Button("Unlink WhatsApp", role: .destructive) {
                        Task { await baileys.unlink() }
                    }
                } else {
                    Button {
                        showingLink = true
                    } label: {
                        Label("Link WhatsApp", systemImage: "link")
                    }
                }
            } header: {
                Text("Connection")
            } footer: {
                Text("Perch links to WhatsApp on this Mac (unofficially, via a linked device) to read your chats and send on your behalf. Your synced conversations appear in the WhatsApp tab. Only the Mac runs the connection; your phone and iPad reflect it.")
            }
            #else
            Section {
                Text("WhatsApp runs on your Mac — link it there. This device reflects the synced conversations in the WhatsApp tab.")
                    .foregroundStyle(.secondary)
            } header: {
                Text("WhatsApp")
            }
            #endif
        }
        .formStyle(.grouped)
        .navigationTitle("WhatsApp")
        #if os(macOS)
        .sheet(isPresented: $showingLink) { WhatsAppLinkView() }
        #endif
    }
}
