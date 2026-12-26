#if canImport(UniformTypeIdentifiers)
    import Foundation
    import RoundTrip
    import Testing
    import UniformTypeIdentifiers

    @Suite(.serialized) struct URLMimeTypeTests {

        // MARK: - preferedMimeType Tests

        @Test func `prefered mime type for PDF`() {
            let url = URL(fileURLWithPath: "/tmp/test.pdf")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "application/pdf")
        }

        @Test func `prefered mime type for PNG`() {
            let url = URL(fileURLWithPath: "/tmp/test.png")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "image/png")
        }

        @Test func `prefered mime type for JPEG`() {
            let url = URL(fileURLWithPath: "/tmp/test.jpg")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "image/jpeg")
        }

        @Test func `prefered mime type for JPG`() {
            let url = URL(fileURLWithPath: "/tmp/test.jpeg")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "image/jpeg")
        }

        @Test func `prefered mime type for GIF`() {
            let url = URL(fileURLWithPath: "/tmp/test.gif")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "image/gif")
        }

        @Test func `prefered mime type for SVG`() {
            let url = URL(fileURLWithPath: "/tmp/test.svg")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "image/svg+xml")
        }

        @Test func `prefered mime type for JSON`() {
            let url = URL(fileURLWithPath: "/tmp/test.json")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "application/json")
        }

        @Test func `prefered mime type for XML`() {
            let url = URL(fileURLWithPath: "/tmp/test.xml")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "text/xml" || mimeType == "application/xml")
        }

        @Test func `prefered mime type for HTML`() {
            let url = URL(fileURLWithPath: "/tmp/test.html")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "text/html")
        }

        @Test func `prefered mime type for HTM`() {
            let url = URL(fileURLWithPath: "/tmp/test.htm")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "text/html")
        }

        @Test func `prefered mime type for CSS`() {
            let url = URL(fileURLWithPath: "/tmp/test.css")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "text/css")
        }

        @Test func `prefered mime type for JS`() {
            let url = URL(fileURLWithPath: "/tmp/test.js")
            let mimeType = url.preferedMimeType
            #expect(mimeType.contains("javascript"))
        }

        @Test func `prefered mime type for TXT`() {
            let url = URL(fileURLWithPath: "/tmp/test.txt")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "text/plain")
        }

        @Test func `prefered mime type for CSV`() {
            let url = URL(fileURLWithPath: "/tmp/test.csv")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "text/csv")
        }

        @Test func `prefered mime type for MP3`() {
            let url = URL(fileURLWithPath: "/tmp/test.mp3")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "audio/mpeg")
        }

        @Test func `prefered mime type for MP4`() {
            let url = URL(fileURLWithPath: "/tmp/test.mp4")
            let mimeType = url.preferedMimeType
            #expect(mimeType.contains("mp4") || mimeType.contains("video"))
        }

        @Test func `prefered mime type for ZIP`() {
            let url = URL(fileURLWithPath: "/tmp/test.zip")
            let mimeType = url.preferedMimeType
            #expect(mimeType == "application/zip")
        }

        @Test func `prefered mime type for DOC`() {
            let url = URL(fileURLWithPath: "/tmp/test.doc")
            let mimeType = url.preferedMimeType
            // Different systems may return different MIME types for .doc
            #expect(mimeType == "application/msword" || mimeType == "application/vnd.ms-word")
        }

        @Test func `prefered mime type for DOCX`() {
            let url = URL(fileURLWithPath: "/tmp/test.docx")
            let mimeType = url.preferedMimeType
            #expect(mimeType.contains("openxmlformats") || mimeType.contains("word"))
        }

        @Test func `prefered mime type for XLS`() {
            let url = URL(fileURLWithPath: "/tmp/test.xls")
            let mimeType = url.preferedMimeType
            #expect(mimeType.contains("excel") || mimeType.contains("ms-excel"))
        }

        @Test func `prefered mime type for XLSX`() {
            let url = URL(fileURLWithPath: "/tmp/test.xlsx")
            let mimeType = url.preferedMimeType
            #expect(mimeType.contains("openxmlformats") || mimeType.contains("spreadsheet"))
        }

        @Test func `prefered mime type for PPT`() {
            let url = URL(fileURLWithPath: "/tmp/test.ppt")
            let mimeType = url.preferedMimeType
            #expect(mimeType.contains("powerpoint") || mimeType.contains("presentation"))
        }

        @Test func `prefered mime type for PPTX`() {
            let url = URL(fileURLWithPath: "/tmp/test.pptx")
            let mimeType = url.preferedMimeType
            #expect(mimeType.contains("openxmlformats") || mimeType.contains("presentation"))
        }

        @Test func `prefered mime type for unknown extension`() {
            let url = URL(fileURLWithPath: "/tmp/test.xyz123")
            let mimeType = url.preferedMimeType
            // Should return default for unknown extension
            #expect(mimeType == "application/octet-stream")
        }

        @Test func `prefered mime type for no extension`() {
            let url = URL(fileURLWithPath: "/tmp/testfile")
            let mimeType = url.preferedMimeType
            // Should return default for no extension
            #expect(mimeType == "application/octet-stream")
        }
    }

#endif
