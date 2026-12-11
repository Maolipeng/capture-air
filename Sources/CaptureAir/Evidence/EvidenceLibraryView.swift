import AppKit
import CaptureAirCore
import EvidenceCore
import SwiftUI

struct EvidenceLibraryView: View {
    private enum AnchorAction: String, Identifiable {
        case attach, attachMainland, verifyLocal, verifyExternal, exportLocal
        var id: Self { self }

        var attachesTimestamp: Bool { self == .attach || self == .attachMainland }
    }

    private struct PendingTimestampRequest {
        let recordID: UUID
        let target: Target

        enum Target {
            case builtIn(EvidenceTimestampProvider)
            case custom(EvidenceCustomTSA)
        }

        var displayName: String {
            switch target {
            case .builtIn(let p): p.displayName
            case .custom(let c): c.name
            }
        }

        var host: String {
            switch target {
            case .builtIn(let p): p.host
            case .custom(let c): c.host
            }
        }

        var usesCredentials: Bool {
            guard case .custom(let provider) = target else { return false }
            return provider.authMode != .none
        }
    }

    @Bindable var model: EvidenceLibraryModel
    @State private var pendingTimestampRequest: PendingTimestampRequest?
    @State private var pendingDeletion: EvidenceRecord?
    @State private var isDropTarget = false
    @State private var anchorAction: AnchorAction?
    @State private var providerSettings: EvidenceCustomTSASheet.Configuration?
    @State private var showAnnotationsEditor = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                archiveList
                    .airWorkspaceCard()
                    .padding(6)
                    .frame(minWidth: 210, idealWidth: 236, maxWidth: 290)
                detail
                    .frame(minWidth: 395, maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay {
                if isDropTarget && !model.isWorking {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(AirTheme.glacialBlue, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard urls.allSatisfy(\.isFileURL) else { return false }
                return model.archive(urls)
            } isTargeted: { isDropTarget = $0 }
            if model.operation != nil || model.notice != nil {
                Divider()
                statusBar
            }
        }
        .onAppear { model.refreshIfNeeded() }
        .onChange(of: model.pendingExportParent) { _, parent in
            if parent != nil { anchorAction = .exportLocal }
        }
        .sheet(item: $providerSettings) { configuration in
            EvidenceCustomTSASheet(model: model, configuration: configuration)
        }
        .sheet(item: $anchorAction, onDismiss: {
            if model.pendingExportParent != nil {
                model.pendingExportParent = nil
            }
        }) { action in
            EvidenceAnchorSheet(
                model: model,
                attaching: action.attachesTimestamp,
                mainlandPortal: action == .attachMainland,
                titleOverride: action == .exportLocal ? L10n.t("指定信任锚并导出", "Choose a Trust Anchor to Export") : nil,
                confirmLabelOverride: action == .exportLocal ? L10n.t("核验并导出", "Verify and Export") : nil
            ) { anchor, response, request in
                switch action {
                case .attach, .attachMainland:
                    if let response { model.attachTimestamp(response, request: request, anchor: anchor) }
                case .verifyLocal:
                    model.verifySelected(using: anchor)
                case .verifyExternal:
                    if let folder = model.externalFolder { model.verifyFolder(folder, using: anchor) }
                case .exportLocal:
                    if let parent = model.pendingExportParent {
                        model.export(to: parent, using: anchor)
                    }
                }
            }
        }
        .confirmationDialog(
            pendingTimestampRequest.map {
                L10n.t("向 \($0.displayName) 请求时间戳？", "Request a \($0.displayName) timestamp?")
            } ?? "",
            isPresented: Binding(
                get: { pendingTimestampRequest != nil },
                set: { if !$0 { pendingTimestampRequest = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let request = pendingTimestampRequest {
                Button(L10n.t("发送清单摘要", "Send Manifest Hash")) {
                    pendingTimestampRequest = nil
                    switch request.target {
                    case .builtIn(let provider): model.requestTimestamp(for: request.recordID, from: provider)
                    case .custom(let custom): model.requestTimestamp(for: request.recordID, from: custom)
                    }
                }
            }
        } message: {
            if let request = pendingTimestampRequest {
                Text(L10n.t(
                    "拾屏会向 \(request.host) 发送清单的 SHA-256 摘要及 RFC 3161 请求字段。服务端可以看到请求 IP，原文件、文件名和清单留在本机。",
                    "Capture Air sends the manifest’s SHA-256 hash and RFC 3161 request fields to \(request.host). The service can see the request IP. Files, filenames, and the manifest stay on this Mac."
                ) + (request.usesCredentials ? "\n" + L10n.t(
                    "请求还会携带你为此服务配置的凭据。",
                    "The request includes the credentials you configured for this service."
                ) : ""))
            }
        }
        .alert(L10n.t("删除本机存证？", "Delete Local Archive?"), isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { record in
            Button(L10n.t("删除", "Delete"), role: .destructive) { model.removeRecord(record.id) }
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
        } message: { record in
            let name = record.manifest?.files.first?.name ?? record.id.uuidString
            Text(L10n.t("将移除「\(name)」的本机归档副本及时间戳材料。", "This removes the archived copies and timestamp material for “\(name)” stored by Capture Air."))
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Label(L10n.t("存证", "Evidence"), systemImage: "checkmark.shield")
                .font(.headline)
            Button {
                model.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help(L10n.t("刷新本机归档列表", "Refresh local archives"))
            .disabled(model.isWorking)
            Spacer()
            Menu {
                Picker(L10n.t("自动申请时间戳", "Automatic Timestamps"), selection: $model.automaticServiceID) {
                    Text(L10n.t("关闭", "Off")).tag("")
                    ForEach(model.automaticServices) { service in
                        Text(service.name).tag(service.id)
                    }
                }
                Text(L10n.t(
                    "本机保留标注和遮盖前的原件，所选服务只接收清单摘要和签发请求字段。",
                    "Keeps originals from before annotations or redactions on this Mac. The service receives the manifest hash and issuance request fields."
                ))
            } label: {
                Label(
                    model.automaticTimestampEnabled ? L10n.t("自动签发已开启", "Auto Timestamp On") : L10n.t("自动签发", "Auto Timestamp"),
                    systemImage: "clock.badge.checkmark"
                )
            }
            Button {
                providerSettings = .custom(.unspecified)
            } label: {
                Label(L10n.t("时间戳服务…", "Timestamp Services…"), systemImage: "server.rack")
            }
            .disabled(model.isWorking)
            Button(L10n.t("核验外部文件夹…", "Verify Folder…")) { chooseFolder(forExport: false) }
                .disabled(model.isWorking)
            AirPrimaryCTA(title: L10n.t("归档文件…", "Archive Files…"), icon: "plus", height: 28, compact: true) {
                chooseFiles()
            }
            .disabled(model.isWorking)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .airGlassBar(fallback: .bar)
    }

    private var archiveList: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(L10n.t("搜索文件 / 案件 / 备注…", "Search files, case, notes…"), text: $model.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.caption)
                    if !model.searchQuery.isEmpty {
                        Button { model.searchQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .airWorkspaceWell(cornerRadius: 6)

                Picker("", selection: $model.filter) {
                    ForEach(EvidenceLibraryModel.Filter.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(model.filteredRecords) { record in
                        archiveRow(record)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
        }
    }

    private func archiveRow(_ record: EvidenceRecord) -> some View {
        let selected = model.selectedID == record.id
        let title = record.manifest?.files.first?.name ?? L10n.t("清单不可读", "Unreadable Manifest")
        let fileCount = record.manifest?.files.count ?? 0
        let caseTag = record.annotations?.caseName.trimmingCharacters(in: .whitespacesAndNewlines)
        return Button {
            model.select(record.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: record.hasTimestamp ? "checkmark.shield.fill" : "internaldrive")
                        .font(.caption2)
                        .foregroundStyle(record.hasTimestamp ? AirTheme.glacialBlue : .secondary)
                    Text(fileCount > 1 ? L10n.t("\(title) 等 \(fileCount) 项", "\(title) +\(fileCount - 1)") : title)
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .lineLimit(1)
                }
                if let caseTag, !caseTag.isEmpty {
                    let code = record.annotations?.evidenceCode.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    Text(code.isEmpty ? caseTag : "\(code) · \(caseTag)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(AirTheme.glacialBlue)
                        .lineLimit(1)
                }
                if let manifest = record.manifest {
                    Text(manifest.archivedAt, format: .dateTime.month().day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .airSelectionLens(active: selected, in: RoundedRectangle(cornerRadius: 7),
                              scheme: scheme, fallback: AirTheme.trayFill(scheme))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(model.isWorking)
        .contextMenu {
            Button(L10n.t("删除归档…", "Delete Archive…"), role: .destructive) { pendingDeletion = record }
                .disabled(model.isWorking)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let external = model.externalFolder {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Label(L10n.t("外部证据文件夹", "External Evidence Folder"), systemImage: "folder")
                        .font(.headline)
                    Text(external.lastPathComponent)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Button(L10n.t("使用指定信任锚核验…", "Verify with a Chosen Trust Anchor…")) {
                        anchorAction = .verifyExternal
                    }
                    .disabled(model.isWorking)
                    if let result = model.verification {
                        verificationStatus(result)
                        fileRows(result.manifest.files)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
        } else if let record = model.selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let manifest = record.manifest {
                        HStack(alignment: .firstTextBaseline) {
                            Text(manifest.files.count > 1
                                 ? L10n.t("\(manifest.files[0].name) 等 \(manifest.files.count) 份文件", "\(manifest.files[0].name) & \(manifest.files.count - 1) more")
                                 : manifest.files[0].name)
                                .font(.title3.weight(.semibold))
                                .textSelection(.enabled)
                            Spacer()
                            Button {
                                model.revealSelectedInFinder()
                            } label: {
                                Label(L10n.t("访达", "Finder"), systemImage: "folder")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .help(L10n.t("在访达中打开本机证据目录", "Reveal local evidence folder in Finder"))
                        }
                        LabeledContent(L10n.t("本机归档时间", "Local Archive Time")) {
                            Text(manifest.archivedAt, format: .dateTime.year().month().day().hour().minute().second())
                        }
                        .font(.caption)
                        if let result = model.verification {
                            verificationStatus(result)
                        } else {
                            Label(
                                record.hasTimestamp
                                    ? L10n.t("有时间戳材料，待核验", "Timestamp Material Available")
                                    : L10n.t("本地归档，待第三方签发", "Local Archive · No Third-Party Timestamp"),
                                systemImage: record.hasTimestamp ? "clock.badge.checkmark" : "internaldrive"
                            )
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        }
                        recordActions(record)
                        Divider()
                        annotationsSection
                        Divider()
                        fileRows(manifest.files)
                    } else {
                        Text(L10n.t("此归档的清单无法读取。", "The manifest for this archive could not be read."))
                            .foregroundStyle(.secondary)
                        removeButton(record)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "doc.badge.plus")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(AirTheme.glacialBlue)
                Text(L10n.t("拖入文件进行本地归档", "Drop Files to Archive Locally"))
                    .font(.headline)
                Text(L10n.t("支持截图、录屏和其他文件。归档后可请求时间戳或导出证据文件夹。", "Archive screenshots, recordings, or other files, then request a timestamp or export an evidence folder."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 355)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var annotationsSection: some View {
        DisclosureGroup(
            isExpanded: $showAnnotationsEditor,
            content: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t(
                        "保存于独立的 annotations.json，导出时自动填充 CN-evidence-index.txt，随时修改均不会破坏已固化的清单和时间戳。",
                        "Stored in separate annotations.json and pre-filled into CN-evidence-index.txt on export. Editing never modifies manifest.json or timestamps."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                        GridRow {
                            Text(L10n.t("案件 / 项目", "Case / Project")).foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                TextField(L10n.t("例如：劳动争议 / 项目验收", "e.g. Project Delivery"), text: $model.annotationsDraft.caseName)
                                    .textFieldStyle(.roundedBorder)
                                TextField(L10n.t("编号 E-01", "Code E-01"), text: $model.annotationsDraft.evidenceCode)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 96)
                            }
                        }
                        GridRow {
                            Text(L10n.t("材料分类", "Category")).foregroundStyle(.secondary)
                            TextField(L10n.t("例如：聊天记录、工资条、网页截图、操作录屏", "e.g. Chat log, Contract, Recording"), text: $model.annotationsDraft.category)
                                .textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text(L10n.t("来源与载体", "Source / Carrier")).foregroundStyle(.secondary)
                            TextField(L10n.t("例如：原始微信/邮箱/网址及提取经过", "Original device, URL, or extraction process"), text: $model.annotationsDraft.sourceDetail)
                                .textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text(L10n.t("证明目的", "Purpose")).foregroundStyle(.secondary)
                            TextField(L10n.t("说明该证据拟证明的事实", "What fact this evidence establishes"), text: $model.annotationsDraft.purpose)
                                .textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text(L10n.t("补充备注", "Notes")).foregroundStyle(.secondary)
                            TextField(L10n.t("其他补充说明（可选）", "Additional notes (optional)"), text: $model.annotationsDraft.notes, axis: .vertical)
                                .lineLimit(2...4)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    .font(.caption)

                    HStack {
                        if model.hasUnsavedAnnotations {
                            Text(L10n.t("有未保存修改（切换记录或导出时将自动保存）", "Unsaved changes (auto-saved on switch or export)"))
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        Spacer()
                        Button(L10n.t("保存说明", "Save Notes")) {
                            model.saveAnnotations()
                        }
                        .controlSize(.small)
                        .disabled(model.isWorking || !model.hasUnsavedAnnotations)
                    }
                }
                .padding(.top, 6)
            },
            label: {
                HStack(spacing: 6) {
                    Label(L10n.t("证据说明与归类", "Evidence Notes & Case"), systemImage: "note.text")
                        .font(.callout.weight(.medium))
                    if model.hasUnsavedAnnotations {
                        Text(L10n.t("未保存", "Unsaved"))
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.15), in: Capsule())
                            .foregroundStyle(.orange)
                    } else if !model.annotationsDraft.isEmpty {
                        Text(model.annotationsDraft.caseName.isEmpty ? L10n.t("已填写", "Filled") : model.annotationsDraft.caseName)
                            .font(.caption)
                            .foregroundStyle(AirTheme.glacialBlue)
                            .lineLimit(1)
                    }
                }
            }
        )
    }

    private func recordActions(_ record: EvidenceRecord) -> some View {
        HStack(spacing: 9) {
            Menu(L10n.t("时间戳", "Timestamp")) {
                if record.hasTimestamp {
                    Button(L10n.t("使用指定信任锚核验…", "Verify with a Chosen Trust Anchor…")) {
                        anchorAction = .verifyLocal
                    }
                    Divider()
                }
                Menu(EvidenceCustomTSA.Region.mainlandChina.title) {
                    customTimestampProviders(for: record.id, in: .mainlandChina)
                    Button(L10n.t("配置联合信任直连…", "Set Up UniTrust…")) {
                        providerSettings = .uniTrust
                    }
                    Button(L10n.t("配置大陆 RFC 3161 服务…", "Configure a Mainland China RFC 3161 Service…")) {
                        providerSettings = .custom(.mainlandChina)
                    }
                    Divider()
                    Button(L10n.t("导出待签发清单…", "Export Manifest for Issuance…")) {
                        chooseRequestLocation(mainlandPortal: true)
                    }
                    Link(L10n.t("前往联合信任官网申请", "Open the UniTrust Issuance Portal"), destination: URL(string: "https://ipr.tsa.cn/")!)
                    Button(L10n.t("导入签发回执…", "Import Issued Timestamp…")) { anchorAction = .attachMainland }
                }
                Menu(EvidenceCustomTSA.Region.international.title) {
                    ForEach(EvidenceTimestampProvider.allCases) { provider in
                        Button(L10n.t("向 \(provider.displayName) 请求…", "Request from \(provider.displayName)…")) {
                            pendingTimestampRequest = PendingTimestampRequest(recordID: record.id, target: .builtIn(provider))
                        }
                    }
                    customTimestampProviders(for: record.id, in: .international)
                    Divider()
                    Button(L10n.t("配置国际 RFC 3161 服务…", "Configure an International RFC 3161 Service…")) {
                        providerSettings = .custom(.international)
                    }
                }
                if model.customProviders.contains(where: { $0.region == .unspecified }) {
                    Menu(EvidenceCustomTSA.Region.unspecified.title) {
                        customTimestampProviders(for: record.id, in: .unspecified)
                    }
                }
                Divider()
                Button(L10n.t("导出签发请求…", "Export Timestamp Request…")) { chooseRequestLocation() }
                Button(L10n.t("关联外部时间戳…", "Attach External Timestamp…")) { anchorAction = .attach }
            }
            Button(L10n.t("重新核验", "Verify")) { model.verifySelected() }
            Button(L10n.t("导出文件夹…", "Export Folder…")) { chooseFolder(forExport: true) }
            Spacer(minLength: 0)
            removeButton(record)
        }
        .disabled(model.isWorking)
    }

    private func customTimestampProviders(for recordID: UUID, in region: EvidenceCustomTSA.Region) -> some View {
        ForEach(model.customProviders.filter { $0.region == region }) { provider in
            Button(L10n.t("向 \(provider.name) 请求…", "Request from \(provider.name)…")) {
                pendingTimestampRequest = PendingTimestampRequest(recordID: recordID, target: .custom(provider))
            }
        }
    }

    private func removeButton(_ record: EvidenceRecord) -> some View {
        Button(role: .destructive) {
            pendingDeletion = record
        } label: {
            Image(systemName: "trash")
                .accessibilityLabel(L10n.t("删除归档", "Delete Archive"))
        }
        .help(L10n.t("删除归档", "Delete Archive"))
        .disabled(model.isWorking)
    }

    private func verificationStatus(_ result: EvidenceVerification) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(L10n.t("文件与清单一致", "Files Match the Manifest"), systemImage: "checkmark.circle")
            if result.timestamps.isEmpty {
                Text(L10n.t("此文件夹没有第三方时间戳，无法独立确认存在时间。", "This folder has no third-party timestamp to independently establish when it existed."))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(result.timestamps) { check in
                    if check.id != result.timestamps.first?.id { Divider() }
                    timestampStatus(check)
                }
            }
        }
        .font(.callout)
    }

    @ViewBuilder
    private func timestampStatus(_ check: EvidenceVerification.TimestampCheck) -> some View {
        switch check.timeProof {
        case .absent:
            EmptyView()
        case .verified(let timestamp):
            Label(L10n.t("时间戳签名与证书链有效", "Timestamp Signature and Certificate Chain Verified"), systemImage: "checkmark.shield")
                .foregroundStyle(AirTheme.glacialBlue)
            LabeledContent(L10n.t("签发时间", "Issued At")) {
                Text(timestamp.signedAt, format: .dateTime.year().month().day().hour().minute().second().timeZone(.specificName(.short)))
            }
            LabeledContent(L10n.t("签发证书", "Signing Certificate"), value: timestamp.signer)
            Text(L10n.t("离线核验，未查询最新撤销状态。", "Verified offline. Current revocation status was not checked."))
                .foregroundStyle(.secondary)
            Text(L10n.t("签发机构资质和用途由适用规则及权威名单另行认定。", "Issuer qualification and permitted use depend on the applicable rules and authoritative lists."))
                .foregroundStyle(.secondary)
            DisclosureGroup(L10n.t("时间戳详情与独立核验命令", "Timestamp Details & Verification Commands")) {
                VStack(alignment: .leading, spacing: 5) {
                    LabeledContent(L10n.t("时间戳序列号", "Timestamp Serial"), value: timestamp.serialNumber)
                    LabeledContent(L10n.t("策略 OID", "Policy OID"), value: timestamp.policy)
                    Text(L10n.t("证书 SHA-256", "Certificate SHA-256"))
                    Text(timestamp.certificateSHA256)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Text(L10n.t("信任锚 SHA-256", "Trust Anchor SHA-256"))
                    Text(timestamp.trustAnchorSHA256)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Text(nonceDescription(timestamp.nonceCheck))
                        .foregroundStyle(.secondary)
                    if let commands = check.openSSLCommands {
                        Button {
                            model.copyOpenSSLCommands(commands)
                        } label: {
                            Label(L10n.t("复制独立核验命令（shasum + OpenSSL）", "Copy Independent Commands (shasum + OpenSSL)"), systemImage: "terminal")
                        }
                        .controlSize(.small)
                        .padding(.top, 4)
                    }
                }
                .padding(.top, 5)
            }
        case .invalid(let error):
            Label(EvidenceLibraryModel.message(for: error), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
        }
    }

    private func nonceDescription(_ status: EvidenceTimestamp.NonceCheck) -> String {
        switch status {
        case .matched: L10n.t("随机数与原请求一致。", "The nonce matches the original request.")
        case .requestUnavailable: L10n.t("未提供原请求，已核验令牌与清单的绑定。", "The original request was unavailable. The token’s binding to the manifest was verified.")
        case .nonceNotRequested: L10n.t("原请求未包含随机数。", "The original request did not include a nonce.")
        }
    }

    private func fileRows(_ files: [EvidenceManifest.File]) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(L10n.t("归档文件（\(files.count)）", "Archived Files (\(files.count))"))
                .font(.headline)
            ForEach(files) { file in
                VStack(alignment: .leading, spacing: 3) {
                    LabeledContent(file.name) {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: file.size), countStyle: .file))
                            .foregroundStyle(.secondary)
                    }
                    if let source = file.source {
                        HStack(spacing: 6) {
                            Text(sourceLabel(source))
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(sourceBadgeColor(source).opacity(0.14), in: Capsule())
                                .foregroundStyle(sourceBadgeColor(source))
                            if let app = file.sourceApp, !app.isEmpty {
                                Text(L10n.t("来源：\(app)", "Source: \(app)"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let capturedAt = file.capturedAt {
                        LabeledContent(L10n.t("本机采集时间", "Device Capture Time")) {
                            Text(capturedAt, format: .dateTime.year().month().day().hour().minute().second().timeZone(.specificName(.short)))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    if let endedAt = file.captureEndedAt {
                        LabeledContent(L10n.t("本机结束采集时间", "Device Capture End")) {
                            Text(endedAt, format: .dateTime.year().month().day().hour().minute().second().timeZone(.specificName(.short)))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Text("SHA-256  \(file.sha256)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func sourceLabel(_ source: EvidenceSourceKind) -> String {
        switch source {
        case .uneditedCapture: L10n.t("未编辑原始截图", "Unedited Capture")
        case .stitchedImage: L10n.t("拼接图片", "Stitched Image")
        case .editedImage: L10n.t("编辑后图片", "Edited Image")
        case .rawRecording: L10n.t("剪辑前原始录屏", "Raw Recording")
        case .partialRecoveredRecording: L10n.t("部分恢复录屏", "Partial Recovery")
        case .importedFile: L10n.t("外部导入 / 当前文件", "Imported / Current File")
        }
    }

    private func sourceBadgeColor(_ source: EvidenceSourceKind) -> Color {
        switch source {
        case .uneditedCapture, .rawRecording: AirTheme.glacialBlue
        case .partialRecoveredRecording: .orange
        case .stitchedImage, .editedImage, .importedFile: .secondary
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if let operation = model.operation {
                ProgressView().controlSize(.small)
                Text(operation)
                Spacer()
                Button(L10n.t("取消", "Cancel")) { model.cancel() }
                    .controlSize(.small)
            } else if let notice = model.notice {
                Text(notice.text)
                    .foregroundStyle(notice.isError ? .red : .secondary)
                    .textSelection(.enabled)
                Spacer()
                if let folder = model.exportedFolder {
                    Button(L10n.t("在访达中显示", "Show in Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                    .controlSize(.small)
                }
            }
        }
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择要归档的文件", "Choose Files to Archive")
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        AirTheme.presentDialog(panel) { response in
            guard response == .OK else { return }
            model.archive(panel.urls)
        }
    }

    private func chooseFolder(forExport: Bool) {
        let panel = NSOpenPanel()
        panel.title = forExport
            ? L10n.t("选择导出位置", "Select Export Location")
            : L10n.t("选择导出的证据文件夹", "Choose the Exported Evidence Folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = forExport
        panel.resolvesAliases = false
        AirTheme.presentDialog(panel) { response in
            guard response == .OK, let folder = panel.url else { return }
            if forExport {
                model.export(to: folder)
            } else {
                model.verifyFolder(folder)
            }
        }
    }

    private func chooseRequestLocation(mainlandPortal: Bool = false) {
        let panel = NSOpenPanel()
        if mainlandPortal {
            panel.title = L10n.t("选择待签发清单的保存位置", "Choose Where to Export the Manifest")
            panel.message = L10n.t(
                "在联合信任官网的「文件/数据认证」中选择导出的 manifest.json，并选用「保密认证」。签发后下载 .tsa 回执。",
                "In UniTrust’s File/Data Certification portal, select the exported manifest.json and choose Confidential Certification. Download the issued .tsa receipt."
            )
        } else {
            panel.title = L10n.t("选择签发请求的保存位置", "Select Where to Export the Timestamp Request")
        }
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.resolvesAliases = false
        AirTheme.presentDialog(panel) { response in
            if response == .OK, let folder = panel.url {
                model.exportTimestampRequest(to: folder, includeProtocolRequest: !mainlandPortal)
            }
        }
    }
}
