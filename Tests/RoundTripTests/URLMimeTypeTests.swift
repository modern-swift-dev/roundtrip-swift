import Foundation
import RoundTrip
import Testing

struct URLMimeTypeTests {
    /// The types of Apple platforms, which Linux must give too.
    @Test(arguments: [
        ("pdf", "application/pdf"),
        ("rtf", "text/rtf"),
        ("txt", "text/plain"),
        ("csv", "text/csv"),
        ("tsv", "text/tab-separated-values"),
        ("md", "text/markdown"),
        ("htm", "text/html"),
        ("html", "text/html"),
        ("css", "text/css"),
        ("js", "text/javascript"),
        ("json", "application/json"),
        ("xml", "application/xml"),
        ("yaml", "application/x-yaml"),
        ("yml", "application/x-yaml"),
        ("ics", "text/calendar"),
        ("vcf", "text/vcard"),
        ("epub", "application/epub+zip"),
        ("zip", "application/zip"),
        ("gz", "application/gzip"),
        ("tgz", "application/gzip"),
        ("bmp", "image/bmp"),
        ("png", "image/png"),
        ("gif", "image/gif"),
        ("jpg", "image/jpeg"),
        ("jpeg", "image/jpeg"),
        ("heic", "image/heic"),
        ("heif", "image/heif"),
        ("svg", "image/svg+xml"),
        ("webp", "image/webp"),
        ("WEBP", "image/webp"),
        ("avif", "image/avif"),
        ("tif", "image/tiff"),
        ("tiff", "image/tiff"),
        ("mp3", "audio/mpeg"),
        ("m4a", "audio/x-m4a"),
        ("wav", "audio/vnd.wave"),
        ("aac", "audio/aac"),
        ("mpg", "video/mpeg"),
        ("mpeg", "video/mpeg"),
        ("m4v", "video/x-m4v"),
        ("mp4", "video/mp4"),
        ("mpg4", "video/mp4"),
        ("mp4v", "video/mp4"),
        ("mov", "video/quicktime"),
        ("qt", "video/quicktime"),
        ("webm", "video/webm"),
        ("doc", "application/msword"),
        ("docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"),
        ("xls", "application/vnd.ms-excel"),
        ("xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"),
        ("xlsm", "application/vnd.ms-excel.sheet.macroenabled.12"),
        ("xlsb", "application/vnd.ms-excel.sheet.binary.macroenabled.12"),
        ("ppt", "application/vnd.ms-powerpoint"),
        ("pptx", "application/vnd.openxmlformats-officedocument.presentationml.presentation"),
        ("pptm", "application/vnd.ms-powerpoint.presentation.macroenabled.12"),
        ("usdz", "model/vnd.usdz+zip"),
        ("xyz123", "application/octet-stream"),
        ("", "application/octet-stream")
    ])
    func `gives the MIME type of a file extension`(fileExtension: String, mimeType: String) {
        let name = fileExtension.isEmpty ? "file" : "file.\(fileExtension)"

        #expect(URL(fileURLWithPath: "/tmp").appendingPathComponent(name).preferedMimeType == mimeType)
    }
}
