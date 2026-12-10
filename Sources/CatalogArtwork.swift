import AppKit
import SwiftUI

struct CatalogArtwork: View {
    let app: CatalogApp
    let size: CGFloat
    var artworkID: Int64? = nil

    private static let localImages: [Int64: NSImage] = {
        let directory = Bundle.main.resourceURL?.appendingPathComponent("CatalogIcons", isDirectory: true)
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(at: directory,
                                                                                       includingPropertiesForKeys: nil) else { return [:] }
        return files.reduce(into: [:]) { images, file in
            guard file.pathExtension == "png",
                  let id = Int64(file.deletingPathExtension().lastPathComponent),
                  let image = NSImage(contentsOf: file) else { return }
            images[id] = image
        }
    }()

    var body: some View {
        Group {
            if let local = Self.localImages[artworkID ?? app.artworkID ?? app.id] {
                Image(nsImage: local).resizable().scaledToFill()
            } else {
                Color.accentColor.opacity(0.13)
                    .overlay {
                        Image(systemName: "app.dashed")
                            .font(.system(size: size * 0.43))
                            .foregroundStyle(Color.accentColor)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
                .strokeBorder(.primary.opacity(0.13))
        }
        .accessibilityHidden(true)
    }

}
