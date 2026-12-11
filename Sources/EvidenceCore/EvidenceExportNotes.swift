import Foundation

enum EvidenceExportNotes {
    struct VerifiedTimestamp {
        let location: EvidencePackage.TimestampLocation
        let material: EvidencePackage.TimestampMaterial
        let timestamp: EvidenceTimestamp

        var artifact: String { "\(location.relativePath)/\(material.name)" }
    }

    private struct Report: Encodable {
        struct Timestamp: Encodable {
            let artifact: String
            let issuedAt: Date
            let signedGeneralizedTime: String
            let signer: String
            let serialNumber: String
            let policyOID: String
            let certificateSHA256: String
            let trustAnchorSHA256: String
            let trustAnchorSource: String
            let nonceCheck: EvidenceTimestamp.NonceCheck
            let revocationStatus = "notDeterminedOffline"
            let providerQualification = "notVerified"
        }

        let version = 1
        let scope = "technicalVerification"
        let archiveID: UUID
        let verifiedAt: Date
        let manifestSHA256: String
        let filesMatchManifest = true
        let timestamp: Timestamp?
        let timestamps: [Timestamp]
    }

    static func write(
        to directory: URL,
        manifest: EvidenceManifest,
        manifestSHA256: String,
        annotations: EvidenceAnnotations? = nil,
        timestamps: [VerifiedTimestamp],
        userSelectedAnchor: Bool
    ) throws {
        let checked = timestamps.map { entry in
            let timestamp = entry.timestamp
            let source = userSelectedAnchor
                ? "userSelected"
                : (EvidenceTimestampProvider.builtIn(matchingAnchorSHA256: timestamp.trustAnchorSHA256)?.reportAnchorSource ?? "additionalTrustedAnchor")
            return Report.Timestamp(
                artifact: entry.artifact,
                issuedAt: timestamp.signedAt, signedGeneralizedTime: timestamp.signedTimeDER, signer: timestamp.signer,
                serialNumber: timestamp.serialNumber, policyOID: timestamp.policy,
                certificateSHA256: timestamp.certificateSHA256, trustAnchorSHA256: timestamp.trustAnchorSHA256,
                trustAnchorSource: source, nonceCheck: timestamp.nonceCheck
            )
        }
        let report = Report(
            archiveID: manifest.id, verifiedAt: .now, manifestSHA256: manifestSHA256,
            timestamp: checked.first, timestamps: checked
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(report).write(to: directory.appending(path: "verification.json"), options: .withoutOverwriting)
        try chinaSubmissionIndex(manifest, annotations: annotations).write(
            to: directory.appending(path: "CN-evidence-index.txt"), atomically: false, encoding: .utf8
        )
        try guide(timestamps: timestamps, userSelectedAnchor: userSelectedAnchor).write(
            to: directory.appending(path: "README.txt"), atomically: false, encoding: .utf8
        )
        try chineseVerificationGuide(manifest: manifest, timestamps: timestamps).write(
            to: directory.appending(path: "中文核验说明.txt"), atomically: false, encoding: .utf8
        )
    }

    static func openSSLCommands(
        material: EvidencePackage.TimestampMaterial, location: EvidencePackage.TimestampLocation,
        verifyAt: Date? = nil
    ) -> String {
        let mode = material.name.hasSuffix(".tst") ? " -token_in" : ""
        let artifact = "\(location.relativePath)/\(material.name)"
        let trustOptions = verifyAt.map {
            " -attime \(Int($0.timeIntervalSince1970.rounded(.down)))"
        } ?? ""
        let trust = "-CAfile /path/to/trusted-root.pem\(trustOptions)"
        var lines = [
            "shasum -a 256 -c SHA256SUMS.txt",
            "openssl ts -verify\(mode) -data manifest.json -in \(artifact) \(trust)",
        ]
        if material.query != nil {
            let requestPath = "\(location.relativePath)/\(EvidencePackage.requestName)"
            lines.append("openssl ts -verify\(mode) -queryfile \(requestPath) -in \(artifact) \(trust)")
        }
        return lines.joined(separator: "\n")
    }

    private static func chineseVerificationGuide(manifest: EvidenceManifest, timestamps: [VerifiedTimestamp]) -> String {
        let example = manifest.files.first.map {
            "例如：openssl dgst -sha256 \($0.path)"
        } ?? ""
        let stampSection: String
        if timestamps.isEmpty {
            stampSection = "本包没有第三方时间戳。文件摘要可以核对，存在时间缺少独立签发凭据。"
        } else {
            let utcStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: TimeZone(secondsFromGMT: 0)!)
            let entries = timestamps.enumerated().map { index, entry in
                let stamp = entry.timestamp
                let organization = stamp.signerOrganization.map(sanitizeSingleLine) ?? "签名证书未列组织名称"
                let signer = stamp.signer.isEmpty ? "未列出" : sanitizeSingleLine(stamp.signer)
                let variant = entry.material.name.hasSuffix(".tst") ? " -token_in" : ""
                let commands = openSSLCommands(material: entry.material, location: entry.location, verifyAt: stamp.signedAt)
                    .split(separator: "\n").dropFirst().map { "  " + $0 }.joined(separator: "\n")
                let requestNote = entry.material.query == nil
                    ? "未提供原始请求，可核对清单与签名，原请求随机数无法核对。"
                    : "第二条验签命令核对包内的原始请求（包括其中的随机数，如有）。"
                return """
                时间戳 \(index + 1)
                签发机构（签名证书载明的组织）：\(organization)
                签名证书主体：\(signer)
                签发时间（UTC）：\(stamp.signedAt.formatted(utcStyle))
                签名内原始时间（ASN.1 GeneralizedTime）：\(stamp.signedTimeDER)
                时间戳序列号：\(stamp.serialNumber)
                策略 OID：\(stamp.policy)
                对应回执：\(entry.artifact)
                根证书 SHA-256 指纹：\(stamp.trustAnchorSHA256)

                查看回执中的签发时间：
                  openssl ts -reply\(variant) -in \(entry.artifact) -text
                核对签名、证书链和清单：
                \(commands)
                \(requestNote)
                """
            }.joined(separator: "\n\n")
            stampSection = """
            从签发机构或权威可信名单独立取得对应的 PEM 格式根证书。拾屏内置根证书的获取线索见 README.txt。
            将下面命令中的 /path/to/trusted-root.pem 换为你取得的证书路径。路径有空格时加双引号。
            先查看根证书指纹，与该回执对应的记录核对（忽略大小写和冒号）：
              openssl x509 -in /path/to/trusted-root.pem -noout -fingerprint -sha256

            逐份运行对应命令。-attime 按回执签发时间检查证书有效期，单位为 Unix 秒。
            验签成功时 OpenSSL 显示 “Verification: OK”。若缺少中间证书，可独立取得后用 -untrusted 指定。

            \(entries)
            """
        }
        return """
        拾屏证据包 · 中文核验说明
        归档编号：\(manifest.id)

        可在安装了 OpenSSL 3 或更新版本的电脑上复核，无需安装拾屏。
        在终端进入这个证据包目录，保持 manifest.json、originals 和回执的内容及原有路径。

        一、核对证据文件
        打开 manifest.json，在 files 中找到每项的 path 和 sha256。逐份计算对应文件的 SHA-256，再和清单记录比对。
        \(example)
        macOS 也可以运行 shasum -a 256 -c SHA256SUMS.txt 快速排查，最终以 manifest.json 中的记录为准。

        二、独立核验时间戳
        \(stampSection)

        三、如何理解结果
        文件摘要吻合且时间戳验签通过，可佐证对应的文件字节最迟在签发时已经存在。
        截图或录屏的来源与取证过程仍需结合原始载体和上下文核对。离线核验未确定证书当前撤销状态或签发机构资质。
        本说明和 verification.json 记录导出时的结果。接收方可以直接对电子材料重新核验。

        """
    }

    private static func chinaSubmissionIndex(_ manifest: EvidenceManifest, annotations: EvidenceAnnotations?) -> String {
        let caseName = annotations.map { sanitizeSingleLine($0.caseName) } ?? ""
        let evidenceCode = annotations.map { sanitizeSingleLine($0.evidenceCode) } ?? ""
        let category = annotations.map { sanitizeSingleLine($0.category) } ?? ""
        let sourceDetail = annotations.map { sanitizeSingleLine($0.sourceDetail) } ?? ""
        let purpose = annotations.map { sanitizeSingleLine($0.purpose) } ?? ""
        let notes = annotations?.notes.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let entries = manifest.files.enumerated().map { index, file in
            let filename = sanitizeSingleLine(file.name)
            var originLine = ""
            if let source = file.source {
                let kindLabel = sourceDescriptionCN(source)
                let appSuffix = file.sourceApp.map { "（来源应用：\(sanitizeSingleLine($0))）" } ?? ""
                originLine = "\n记录来源类型：\(kindLabel)\(appSuffix)"
            }
            if let capturedAt = file.capturedAt {
                originLine += "\n本机采集时间（UTC）：\(capturedAt.ISO8601Format())"
            }
            if let endedAt = file.captureEndedAt {
                originLine += "\n本机结束采集时间（UTC）：\(endedAt.ISO8601Format())"
            }
            let codePrefix = evidenceCode.isEmpty ? "\(index + 1)" : "\(evidenceCode)-\(index + 1)"
            return """
            编号：\(codePrefix)
            文件名：\(filename)
            包内路径：\(file.path)
            字节数：\(file.size)
            SHA-256：\(file.sha256)\(originLine)
            材料分类（填写）：\(category)
            证据来源、原始载体与提取经过（填写）：\(sourceDetail)
            证明对象（填写）：\(purpose)
            内容摘要（填写）：
            """
        }
        let headerExtra = [
            caseName.isEmpty ? nil : "案件 / 项目名称：\(caseName)",
            evidenceCode.isEmpty ? nil : "证据组编号：\(evidenceCode)",
            notes.isEmpty ? nil : "补充备注：\n\(notes)",
        ].compactMap { $0 }.joined(separator: "\n")
        let extraBlock = headerExtra.isEmpty ? "" : "\n\(headerExtra)\n"
        return """
        电子证据清单（供提交人填写）

        归档编号：\(manifest.id)
        本机归档时间（UTC）：\(manifest.archivedAt.ISO8601Format())\(extraBlock)
        签名或盖章（提交人办理）：
        提交日期（填写）：

        本清单及 annotations.json 用于整理提交材料，可独立修改而不影响 manifest.json 原始字节。
        时间戳绑定 manifest.json 的原始字节，其中列明各文件的大小和摘要。
        本机采集时间及来源由拾屏在采集时记录，第三方签发时间见中文核验说明。
        请保留原始载体、平台原始记录及与案件有关的上下文。

        \(entries.joined(separator: "\n\n"))

        """
    }

    private static func sanitizeSingleLine(_ text: String) -> String {
        let space = UnicodeScalar(32)!
        let scalars = text.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) ? space : scalar
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func sourceDescriptionCN(_ source: EvidenceSourceKind) -> String {
        switch source {
        case .uneditedCapture: "未编辑原始截图"
        case .stitchedImage: "拼接图片（长截图或跨屏拼接）"
        case .editedImage: "编辑后图片"
        case .rawRecording: "剪辑前原始录屏"
        case .partialRecoveredRecording: "部分恢复录屏（非完整录制）"
        case .importedFile: "外部导入或当前文件"
        }
    }

    private static func guide(timestamps: [VerifiedTimestamp], userSelectedAnchor: Bool) -> String {
        let stampGuide: String
        if timestamps.isEmpty {
            stampGuide = "No third-party timestamp is included. / 此包没有第三方时间戳。\n"
        } else {
            let instructions = timestamps.map { entry in
                let builtIn = EvidenceTimestampProvider.builtIn(matchingAnchorSHA256: entry.timestamp.trustAnchorSHA256)
                let rootInfo = userSelectedAnchor ? nil : builtIn?.independentRootGuide
                let commands = openSSLCommands(material: entry.material, location: entry.location, verifyAt: entry.timestamp.signedAt)
                    .split(separator: "\n").dropFirst().map { "  " + $0 }.joined(separator: "\n")
                return """
                Timestamp material / 时间戳材料：\(entry.artifact)
                Recorded trust anchor SHA-256 (DER) / 信任锚指纹：
                \(entry.timestamp.trustAnchorSHA256)
                \(rootInfo ?? "Obtain the trust anchor from an independent issuer or trusted-list source.")
                \(commands)
                """
            }.joined(separator: "\n\n")
            stampGuide = """
            Verify each timestamp separately using independent trust anchors and OpenSSL 3 or later.
            使用独立取得的信任锚与 OpenSSL 3 或更新版本，分别核验每份时间戳。

            \(instructions)

            Verify issuer qualification against the relevant authoritative register and historical service status.
            Current certificate revocation was not checked offline.
            如需判断签发机构资质，请核查官方名单及签发时的服务状态。离线核验未确定当前撤销状态。

            """
        }
        return """
        Capture Air evidence folder / 拾屏证据文件夹

        Keep manifest.json and the archived files byte for byte. Compare the file
        hashes with manifest.json. This checksum file is for convenience:
          shasum -a 256 -c SHA256SUMS.txt

        请保留原始清单和文件，并将文件摘要与 manifest.json 核对。
        verification.json records the app's technical checks at export. Run your own
        verification when receiving the folder.
        verification.json 记录导出时的技术核验。接收方可重新核验。
        CN-evidence-index.txt is a separate submission worksheet. / 提交说明可另行填写。

        \(stampGuide)
        """
    }
}
