import Foundation

// VobSub is opened via its index; the companion .sub contains DVD subpictures.
struct VobSubPair {
    let index: OpenFile
    let data: OpenFile
    init?(_ files: [OpenFile]) {
        guard let idx = files.first(where: { $0.url.pathExtension.lowercased() == "idx" }),
              let sub = files.first(where: { $0.url.pathExtension.lowercased() == "sub" }),
              idx.url.deletingPathExtension().standardizedFileURL == sub.url.deletingPathExtension().standardizedFileURL,
              idx.readable, sub.readable else { return nil }
        index = idx
        data = sub
    }
}
