import AppKit
import FlashCardsCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Storage

extension StudySession {
    /// "FlashCardsQA images" next to the workbook (nil until a workbook is loaded).
    var imageFolder: URL? {
        sourceURL?.deletingLastPathComponent().appendingPathComponent(AnswerImages.folderName, isDirectory: true)
    }

    func imageURL(_ name: String) -> URL? {
        guard AnswerImages.isSafeName(name) else { return nil }
        return imageFolder?.appendingPathComponent(name)
    }

    /// Saves picture data into the images folder; returns the marker to put in the answer.
    func storeImage(_ data: Data, ext: String) -> String? {
        guard let folder = imageFolder else {
            setEditStatus("Load a workbook first — pictures are saved next to it.", error: true)
            return nil
        }
        let name = AnswerImages.newName(ext: ext)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
            return AnswerImages.marker(for: name)
        } catch {
            setEditStatus("Couldn't save the picture: \(error.localizedDescription)", error: true)
            return nil
        }
    }

    /// Copies a picture file (PNG/JPEG/GIF kept as they are; anything else converted to PNG).
    func storeImage(file url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif"].contains(ext), let data = try? Data(contentsOf: url) {
            return storeImage(data, ext: ext == "jpeg" ? "jpg" : ext)
        }
        guard let image = NSImage(contentsOf: url) else {
            setEditStatus("That file isn't a picture.", error: true)
            return nil
        }
        return storeImage(image: image)
    }

    func storeImage(image: NSImage) -> String? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            setEditStatus("Couldn't read that picture.", error: true)
            return nil
        }
        return storeImage(png, ext: "png")
    }
}

// MARK: - Display

/// Answer text with bold runs and pictures.
struct FormattedAnswer: View {
    let text: String

    var body: some View {
        if AnswerImages.hasImages(text) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(AnswerImages.segments(text).enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .text(let t): Text(FormattedText.attributed(t))
                    case .image(let name): AnswerImage(name: name)
                    }
                }
            }
        } else {
            Text(FormattedText.attributed(text))
        }
    }
}

/// One picture in an answer. Click to open it full size in Preview.
struct AnswerImage: View {
    @Environment(StudySession.self) private var session
    let name: String

    var body: some View {
        if let url = session.imageURL(name), let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: min(image.size.width, 640), maxHeight: 420, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
                .onTapGesture { NSWorkspace.shared.open(url) }
                .help("Click to open full size")
        } else {
            Label("Picture not found: \(name) (looked in “\(AnswerImages.folderName)” next to the workbook)",
                  systemImage: "photo.badge.exclamationmark")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
    }
}

// MARK: - Editor support

/// NSTextView that turns pasted or dropped pictures into image markers.
final class AnswerTextView: NSTextView {
    /// Saves a picture and returns its marker (nil = not handled).
    var storeImageFile: ((URL) -> String?)?
    var storeImageObject: ((NSImage) -> String?)?

    private static let imageFileTypes: [String] = ["png", "jpg", "jpeg", "gif", "heic", "tiff", "tif", "bmp", "webp"]

    override func paste(_ sender: Any?) {
        if insertPictures(from: .general) { return }
        super.paste(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if insertPictures(from: sender.draggingPasteboard) { return true }
        return super.performDragOperation(sender)
    }

    /// Image files first, then raw image data (screenshots, copied images). Text pastes fall through.
    private func insertPictures(from pb: NSPasteboard) -> Bool {
        let files = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter { Self.imageFileTypes.contains($0.pathExtension.lowercased()) }
        var markers: [String] = []
        if !files.isEmpty {
            markers = files.compactMap { storeImageFile?($0) }
        } else if pb.string(forType: .string) == nil,
                  let image = (pb.readObjects(forClasses: [NSImage.self]) as? [NSImage])?.first {
            markers = [storeImageObject?(image)].compactMap { $0 }
        } else {
            return false
        }
        guard !markers.isEmpty else { return true }
        insertMarkers(markers)
        return true
    }

    /// Puts markers on their own lines at the cursor.
    func insertMarkers(_ markers: [String]) {
        let ns = string as NSString
        let at = selectedRange()
        let before = at.location > 0 ? ns.substring(with: NSRange(location: at.location - 1, length: 1)) : "\n"
        let after = NSMaxRange(at) < ns.length ? ns.substring(with: NSRange(location: NSMaxRange(at), length: 1)) : "\n"
        let text = (before == "\n" ? "" : "\n") + markers.joined(separator: "\n") + (after == "\n" ? "" : "\n")
        insertText(text, replacementRange: at)
    }
}

/// Opens a file chooser for pictures.
@MainActor
func chooseImageFiles() -> [URL] {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.allowsMultipleSelection = true
    panel.prompt = "Add picture"
    panel.message = "Pictures are copied into “\(AnswerImages.folderName)” next to your workbook."
    return panel.runModal() == .OK ? panel.urls : []
}
