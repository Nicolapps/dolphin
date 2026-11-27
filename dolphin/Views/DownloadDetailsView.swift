import Foundation
import SwiftUI

/// Why a download failed, with yt-dlp's log, to look into or to copy into a bug report.
struct DownloadDetailsView: View {
    let download: Download
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let message = download.errorMessage {
                        Label {
                            Text(message)
                                .textSelection(.enabled)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                        }
                        .font(.headline)
                    }

                    section("Link") {
                        Text(download.url)
                            .textSelection(.enabled)
                    }

                    if !download.log.isEmpty {
                        section("Log") {
                            Text(log)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: 10, style: .continuous))
                            Button("Copy Log", systemImage: "doc.on.doc") {
                                Platform.copy(log)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .navigationTitle(download.title ?? "Details")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 640, minHeight: 360, idealHeight: 520)
        #endif
    }

    private var log: String {
        download.log.joined(separator: "\n")
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }
}
