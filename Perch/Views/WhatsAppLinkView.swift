#if os(macOS)
import SwiftUI
import CoreImage.CIFilterBuiltins

/// Links a WhatsApp account to Perch's Baileys bridge.
///
/// The two-number choice is presented here, at the moment of linking, with the
/// account-ban trade-off stated plainly — the user decides which number takes
/// the risk (a dedicated number, or their personal one). Perch does not choose
/// for them; it shows the QR and they scan with whichever they picked.
struct WhatsAppLinkView: View {
    @ObservedObject private var client = WhatsAppBaileysClient.shared
    @Environment(\.dismiss) private var dismiss
    @State private var acknowledged = false
    @State private var setupError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Link WhatsApp").font(.title2.bold())

            switch client.connectionState {
            case .connected:
                connectedView
            case .nodeMissing:
                nodeMissingView
            default:
                if acknowledged {
                    pairingView
                } else {
                    consentView
                }
            }
        }
        .padding(24)
        .frame(width: 460)
        .onDisappear {
            // Leave the bridge running once connected; only tear down if the
            // user backed out before linking.
            if !client.connectionState.isConnected { client.stop() }
        }
    }

    // MARK: - Consent (the two options, OpenClaw-style)

    private var consentView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Perch links to WhatsApp the same way WhatsApp Web does — by scanning a QR code with your phone. Choose **which number** to link, and understand the trade-off before you scan:")
                .fixedSize(horizontal: false, vertical: true)

            optionCard(
                title: "A dedicated number (recommended)",
                tint: .green,
                points: [
                    "A second number (a cheap eSIM) your team messages.",
                    "If it's ever flagged, you buy another and re-link.",
                    "Your personal WhatsApp is never touched."
                ]
            )
            optionCard(
                title: "Your personal number",
                tint: .orange,
                points: [
                    "Your existing chats and groups are immediately there.",
                    "But this uses an unofficial connection: if WhatsApp flags it, the ban is permanent, with no appeal.",
                    "You would lose your primary WhatsApp."
                ]
            )

            Text("Perch keeps everything on this Mac and never mass-messages — the safest possible use — but the risk is real and it's yours to weigh.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("I understand — show the QR") {
                    acknowledged = true
                    Task { await beginLinking() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func optionCard(title: String, tint: Color, points: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: tint == .green ? "checkmark.shield" : "exclamationmark.triangle")
                .font(.headline)
                .foregroundStyle(tint)
            ForEach(points, id: \.self) { point in
                HStack(alignment: .top, spacing: 6) {
                    Text("•").foregroundStyle(tint)
                    Text(point).font(.callout)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Pairing (QR)

    @ViewBuilder
    private var pairingView: some View {
        VStack(spacing: 14) {
            if let progress = client.installProgress {
                ProgressView(progress)
            } else if let error = setupError {
                Label(error, systemImage: "xmark.octagon").foregroundStyle(.red)
                Button("Try again") { Task { await beginLinking() } }
            } else if let qr = client.qrString, let image = Self.qrImage(from: qr) {
                Text("On the phone whose number you chose: WhatsApp ▸ Settings ▸ Linked Devices ▸ Link a Device, then scan:")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 240, height: 240)
                    .background(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text("The code refreshes every few seconds until you scan.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("Starting the bridge…")
            }
            Button("Cancel") { client.stop(); dismiss() }
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
    }

    private var connectedView: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.green)
            Text("WhatsApp is linked.").font(.headline)
            Text("Perch is syncing your chats. Open the WhatsApp tab and press “Sync all conversations.”")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity)
    }

    private var nodeMissingView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Node.js is required", systemImage: "exclamationmark.triangle")
                .font(.headline).foregroundStyle(.orange)
            Text("The WhatsApp bridge runs on Node.js. Install it, then reopen this window:")
            Text("brew install node")
                .font(.system(.body, design: .monospaced))
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            Button("Cancel") { dismiss() }
        }
    }

    // MARK: - Actions

    private func beginLinking() async {
        setupError = nil
        do {
            try await client.ensureInstalled()
            client.start()
        } catch {
            setupError = error.localizedDescription
        }
    }

    // MARK: - QR rendering (CoreImage, no dependency)

    private static func qrImage(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 240, height: 240))
    }
}
#endif
