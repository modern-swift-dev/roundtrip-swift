import Foundation

#if canImport(UniformTypeIdentifiers)
    import UniformTypeIdentifiers
#endif

public extension URL {
    /// The preferred MIME type for the path extension of the URL, whatever its case.
    ///
    /// Apple platforms ask Uniform Type Identifiers. Linux knows fewer types: only the common ones, which
    /// it gives as Apple platforms do. An unknown extension, or none, gives `application/octet-stream`.
    var preferedMimeType: String {
        #if canImport(UniformTypeIdentifiers)
            if #available(iOS 14, *),
               let type = UTType(filenameExtension: pathExtension, conformingTo: .content),
               let mimeType = type.preferredMIMEType {
                return mimeType
            }
        #endif

        return Self.fallbackMimeTypes[pathExtension.lowercased()] ?? "application/octet-stream"
    }

    /// The types for Linux, which has no Uniform Type Identifiers. They are those of Apple platforms.
    private static let fallbackMimeTypes: [String: String] = [
        // Text
        "css": "text/css",
        "csv": "text/csv",
        "htm": "text/html",
        "html": "text/html",
        "ics": "text/calendar",
        "js": "text/javascript",
        "json": "application/json",
        "md": "text/markdown",
        "rtf": "text/rtf",
        "tsv": "text/tab-separated-values",
        "txt": "text/plain",
        "vcf": "text/vcard",
        "xml": "application/xml",
        "yaml": "application/x-yaml",
        "yml": "application/x-yaml",
        // Images
        "avif": "image/avif",
        "bmp": "image/bmp",
        "gif": "image/gif",
        "heic": "image/heic",
        "heif": "image/heif",
        "jpeg": "image/jpeg",
        "jpg": "image/jpeg",
        "png": "image/png",
        "svg": "image/svg+xml",
        "tif": "image/tiff",
        "tiff": "image/tiff",
        "webp": "image/webp",
        // Audio
        "aac": "audio/aac",
        "m4a": "audio/x-m4a",
        "mp3": "audio/mpeg",
        "wav": "audio/vnd.wave",
        // Video
        "m4v": "video/x-m4v",
        "mov": "video/quicktime",
        "mp4": "video/mp4",
        "mp4v": "video/mp4",
        "mpeg": "video/mpeg",
        "mpg": "video/mpeg",
        "mpg4": "video/mp4",
        "qt": "video/quicktime",
        "webm": "video/webm",
        // Documents
        "doc": "application/msword",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "epub": "application/epub+zip",
        "pdf": "application/pdf",
        "ppt": "application/vnd.ms-powerpoint",
        "pptm": "application/vnd.ms-powerpoint.presentation.macroenabled.12",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "xls": "application/vnd.ms-excel",
        "xlsb": "application/vnd.ms-excel.sheet.binary.macroenabled.12",
        "xlsm": "application/vnd.ms-excel.sheet.macroenabled.12",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        // Others
        "gz": "application/gzip",
        "tgz": "application/gzip",
        "usdz": "model/vnd.usdz+zip",
        "zip": "application/zip"
    ]
}
