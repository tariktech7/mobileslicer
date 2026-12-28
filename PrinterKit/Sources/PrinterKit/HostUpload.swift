import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

extension HostClient {
    private func filename(_ file: URL) throws -> String {
        let original = try uploadName(file)
        var name = original
        if kind == .flashforge {
            name = String(decoding: original.utf8.map { byte -> UInt8 in
                switch byte {
                case 48...57, 65...90, 97...122, 45, 46, 95: byte
                default: 95
                }
            }, as: UTF8.self)
        } else if kind == .creality {
            name = original.replacingOccurrences(of: " ", with: "_")
        } else if kind == .esp3d {
            let stem = String(file.deletingPathExtension().lastPathComponent.prefix(8))
            let ext = String(file.pathExtension.prefix(3))
            name = ext.isEmpty ? stem : stem + "." + ext
        }
        guard !name.hasPrefix("."), name.utf8.count <= 255,
              name.rangeOfCharacter(from: CharacterSet(charactersIn: ":;#%?*{}")) == nil,
              name.trimmingCharacters(in: .whitespaces) == name else { throw PrinterConnectionError.invalidFile }
        if kind == .mks || kind == .esp3d || kind == .duet {
            guard name.utf8.allSatisfy({ (32...126).contains($0) }),
                  !name.contains("("), !name.contains(")") else { throw PrinterConnectionError.invalidFile }
        }
        return name
    }

    private func multipart(_ req: URLRequest, _ source: URL, _ name: String, _ progress: @escaping PrinterUploadHandler,
                           fields: [(String, String)] = [], field: String = "file",
                           offset: Int64 = 0, count: Int64? = nil, starting: Bool = false) async throws -> Data {
        var request = req
        let boundary = "PrinterKit-" + UUID().uuidString
        let part = try MultipartFile(source: source, name: name, boundary: boundary, fields: fields,
                                     field: field, offset: offset, limit: count)
        defer { try? FileManager.default.removeItem(at: part.url) }
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        let body = HostBody(file: part.url, size: part.fileBytes, header: part.headerBytes, progress: progress)
        if starting { try await checkStartStatus() }
        return try await send(request, body: body, starting: starting)
    }

    func sendFile(_ file: URL, start: Bool, progress: @escaping PrinterUploadHandler) async throws -> PrinterUpload {
        let name = try filename(file)
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let bytes = values.fileSize, bytes > 0 else {
            throw PrinterConnectionError.invalidFile
        }
        let size = Int64(bytes)
        let raw = HostBody(file: file, size: size, header: 0, progress: progress)
        var path = name
        try Task.checkCancellation()
        progress(.init(bytesSent: 0, totalBytes: size))
        switch kind {
        case .prusaLink:
            let storage = try await prusaStorage(size)
            path = storage + "/" + name
            if putFiles {
                var req = try request("api/v1/files/" + path, "PUT")
                req.setValue("text/x.gcode", forHTTPHeaderField: "Content-Type")
                req.setValue("?1", forHTTPHeaderField: "Overwrite")
                try await send(req, body: raw, expected: 201)
            } else {
                _ = try await multipart(request("api/files/" + storage, "POST"), file, name, progress,
                                        fields: [("path", ""), ("print", "false")])
            }
        case .duet:
            if dsf {
                try await send(request("machine/file/gcodes/" + name, "PUT"), body: raw, expected: 201)
            } else {
                let req = try request("rr_upload", "POST", query: ["name": "0:/gcodes/" + name, "time": Self.timestamp()])
                _ = try Self.object(await send(req, body: raw))
            }
        case .creality:
            _ = try await multipart(request("upload/" + name, "POST"), file, name, progress,
                                    fields: cfs ? [] : [("path", "")])
        case .elegooLink where centauri || cc2:
            try await elegoo(file, name, size, progress)
        case .elegooLink, .astroBox:
            let data = try await multipart(request("api/files/local", "POST"), file, name, progress,
                                           fields: [("print", start ? "true" : "false"), ("path", "")], starting: start)
            if kind == .elegooLink {
                let result = try Self.object(data)
                let files = result["files"] as? HostJSON
                let local = files?["local"] as? HostJSON ?? result["file"] as? HostJSON
                guard result["done"] as? Bool == true, local?["path"] as? String == name,
                      (local?["origin"] as? String ?? "local") == "local" else {
                    throw PrinterConnectionError.uploadNotConfirmed
                }
            }
        case .flashforge where serialFlash:
            let klipper = model.lowercased().contains("klipper") || model.lowercased().contains("5m")
            try await console([.command("~M601 S1"), .command("~M115"),
                               .command(klipper ? "~M640" : "~M650"), .command("~M119")])
            try await console([.command("~M28 \(size) 0:/user/" + name), .file(file, size, progress)])
            try await Task.sleep(for: .seconds(3))
            try await console([.command("~M29")])
            if start {
                try await checkStartStatus()
                try await console([.command("~M23 0:/user/" + name)])
            }
        case .flashforge:
            var req = try request("uploadGcode", "POST", port: flashPort)
            let headers = ["serialNumber": user, "checkCode": key, "fileSize": String(size),
                           "printNow": start ? "true" : "false", "levelingBeforePrint": "false",
                           "flowCalibration": "false", "firstLayerInspection": "false", "timeLapseVideo": "false",
                           "useMatlStation": "false", "gcodeToolCnt": "1", "materialMappings": Data("[]".utf8).base64EncodedString()]
            for (field, value) in headers { req.setValue(value, forHTTPHeaderField: field) }
            _ = try Self.object(await multipart(req, file, name, progress, field: "gcodeFile", starting: start))
        case .repetier:
            var fields = [(String, String)]()
            if start { fields = [("name", name), ("autostart", "true")] }
            fields.append(("a", "upload"))
            let route = (start ? "printer/job/" : "printer/model/") + slug
            _ = try await multipart(request(route, "POST"), file, name, progress, fields: fields, field: "filename", starting: start)
        case .mks:
            _ = try Self.object(await send(request("upload", "POST", query: ["X-Filename": name]), body: raw))
        case .esp3d:
            var req = try request("upload_serial", "POST")
            req.setValue("keep-alive", forHTTPHeaderField: "Connection")
            _ = try await multipart(req, file, name, progress)
        case .ultiMaker:
            guard start else { throw PrinterConnectionError.commandRejected }
            let copy = try Self.griffin(file)
            defer { try? FileManager.default.removeItem(at: copy) }
            let data = try await multipart(request("api/v1/print_job", "POST"), copy, name, progress,
                                           fields: [("jobname", name)], starting: true)
            guard (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil else {
                throw PrinterConnectionError.printStartUnconfirmed
            }
        case .flashAir:
            let prepare = try request("upload.cgi", query: ["WRITEPROTECT": "ON", "FTIME": Self.fatTime()])
            try Self.flashSuccess(await send(prepare))
            try Self.flashSuccess(await send(request("upload.cgi", query: ["UPDIR": "/"])))
            try Self.flashSuccess(await multipart(request("upload.cgi", "POST"), file, name, progress))
        case .moonraker, .octoPrint: throw PrinterConnectionError.commandRejected
        }
        try Task.checkCancellation()
        progress(.init(bytesSent: size, totalBytes: size))
        return PrinterUpload(path: path)
    }

    private func prusaStorage(_ size: Int64) async throws -> String {
        let json: HostJSON
        do { json = try Self.object(await send(request("api/v1/storage"))) }
        catch PrinterConnectionError.httpStatus(404) { return "local" }
        guard let list = json["storage_list"] as? [HostJSON] else { throw PrinterConnectionError.invalidResponse }
        var full = false
        for item in list where item["available"] as? Bool != false &&
            item["read_only"] as? Bool != true && item["ro"] as? Bool != true {
            guard let raw = item["path"] as? String else { continue }
            let path = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard Self.component(path) else { continue }
            if let space = Self.number(item["free_space"]), space < size { full = true; continue }
            return path
        }
        throw full ? PrinterConnectionError.storageFull : PrinterConnectionError.storageUnavailable
    }

    private static func flashSuccess(_ data: Data) throws {
        let words = String(decoding: data, as: UTF8.self).uppercased().split { !$0.isLetter }
        guard words.contains("SUCCESS") else {
            throw PrinterConnectionError.commandRejected
        }
    }

    private static func fatTime() -> String {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: Date())
        let year = (c.year ?? 1980) - 1980
        let date = (year << 9) | ((c.month ?? 1) << 5) | (c.day ?? 1)
        let time = ((c.hour ?? 0) << 11) | ((c.minute ?? 0) << 5) | ((c.second ?? 0) >> 1)
        return "0x" + String(date << 16 | time, radix: 16)
    }

    private func elegoo(_ file: URL, _ name: String, _ size: Int64, _ progress: @escaping PrinterUploadHandler) async throws {
        let digest = try Self.checksum(file)
        let id = UUID().uuidString.lowercased()
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var offset: Int64 = 0
        while offset < size {
            try Task.checkCancellation()
            let count = min(1_048_576, size - offset)
            if cc2 {
                guard let chunk = try input.read(upToCount: Int(count)), chunk.count == count else {
                    throw PrinterConnectionError.invalidFile
                }
                var req = try request("upload", "PUT")
                req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                req.setValue("bytes \(offset)-\(offset + count - 1)/\(size)", forHTTPHeaderField: "Content-Range")
                req.setValue(name, forHTTPHeaderField: "X-File-Name")
                req.setValue(digest, forHTTPHeaderField: "X-File-MD5")
                req.httpBody = chunk
                let json = try Self.object(await send(req))
                guard Self.number(json["error_code"]) == 0 else { throw PrinterConnectionError.uploadNotConfirmed }
            } else {
                var req = try request("uploadFile/upload", "POST")
                req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
                let fields = [("Check", "1"), ("S-File-MD5", digest), ("Offset", String(offset)),
                              ("Uuid", id), ("TotalSize", String(size))]
                let data = try await multipart(req, file, name, { [offset] p in
                    progress(.init(bytesSent: offset + p.bytesSent, totalBytes: size))
                }, fields: fields, field: "File", offset: offset, count: count)
                guard try Self.object(data)["code"] as? String == "000000" else {
                    throw PrinterConnectionError.uploadNotConfirmed
                }
            }
            offset += count
            if offset < size { progress(.init(bytesSent: offset, totalBytes: size)) }
        }
    }

    // File integrity field required by both Elegoo protocols. Never used for authentication.
    private static func checksum(_ file: URL) throws -> String {
        #if canImport(CryptoKit)
        var hash = Insecure.MD5()
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        while let block = try input.read(upToCount: 65536), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
        #elseif os(Linux)
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/md5sum")
        process.arguments = ["--", file.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, output.count >= 32 else { throw PrinterConnectionError.invalidFile }
        return String(decoding: output.prefix(32), as: UTF8.self)
        #else
        throw PrinterConnectionError.invalidFile
        #endif
    }
}
