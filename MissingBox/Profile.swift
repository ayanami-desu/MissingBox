//
//  Profile.swift
//  MissingBox
//

import AppKit
import Darwin
import Observation
import os

/// 配置信息与编辑窗口的标识，绑定所属内核，避免切换内核后误操作另一内核的同名配置
nonisolated struct ProfileWindowTarget: Hashable, Codable {
    var coreType: CoreType
    var name: String
}

enum ProfileDirectory {
    /// 各内核独立的配置目录：mihomo 为 Profiles/，sing-box 为 Profiles-sing-box/
    static func url(for coreType: CoreType) -> URL {
        coreType.profilesURL
    }

    /// 配置的附加信息（订阅链接等），以配置名称为键；配置列表本身以目录中的文件为准
    static func metadataURL(for coreType: CoreType) -> URL {
        url(for: coreType).appending(path: "profiles.json", directoryHint: .notDirectory)
    }

    /// 新配置以名称命名，便于在 Finder 中辨认
    static func fileURL(forName name: String, coreType: CoreType) -> URL {
        url(for: coreType).appending(path: "\(name).\(coreType.defaultProfileExtension)", directoryHint: .notDirectory)
    }

    @discardableResult
    static func createIfNeeded(for coreType: CoreType) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url(for: coreType), withIntermediateDirectories: true)
            return true
        } catch {
            NSLog("创建配置目录失败：\(error)")
            return false
        }
    }

    /// 打开当前内核的配置目录；传入的文件存在时在 Finder 中选中它
    static func open(for coreType: CoreType, selecting file: URL? = nil) {
        guard createIfNeeded(for: coreType) else { return }
        if let file, FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            NSWorkspace.shared.open(url(for: coreType))
        }
    }
}

extension FileManager {
    /// 用 rename(2) 移动文件，支持在不区分大小写的卷上只修改文件名的大小写（moveItem 会认为目标已存在）
    nonisolated static func moveItemAllowingCaseChange(at source: URL, to destination: URL) -> Bool {
        guard Darwin.rename(source.path, destination.path) == 0 else {
            NSLog("移动文件失败：\(String(cString: strerror(errno)))")
            return false
        }
        return true
    }
}

struct Profile: Identifiable, Hashable {
    var name: String
    var fileURL: URL
    /// 订阅信息；本地配置为 nil
    var subscription: Subscription?
    /// 当前选中的配置文件已被删除时为 true，仅在切换前保留在列表中
    var isDeleted = false

    var id: String { name }

    var displayName: String {
        isDeleted ? String(localized: "\(name) (Deleted)") : name
    }
}

struct Subscription: Codable, Hashable {
    var url: URL
    var updatedAt: Date
    /// 自动更新间隔（小时）；nil 表示不自动更新
    var interval: Int?

    var nextUpdate: Date? {
        interval.map { updatedAt.addingTimeInterval(TimeInterval($0) * 3600) }
    }
}

enum ProfileError: LocalizedError {
    case badStatus(Int)
    case invalidSubscriptionURL
    case insecureSubscriptionURL
    case unsafeSubscriptionHost
    case unsafeRedirect
    case tooManyRedirects
    case responseTooLarge
    case invalidName
    case duplicateName(String)
    case notFound(String)
    case readFailed
    case saveFailed
    case deleteFailed

    var errorDescription: String? {
        switch self {
        case .badStatus(let code): String(localized: "Subscription request failed (HTTP \(code))")
        case .invalidSubscriptionURL: String(localized: "Invalid subscription URL")
        case .insecureSubscriptionURL: String(localized: "Subscription URL must use HTTPS")
        case .unsafeSubscriptionHost: String(localized: "Subscription URL cannot point to a local or private network address")
        case .unsafeRedirect: String(localized: "Subscription request redirected to an unsafe address")
        case .tooManyRedirects: String(localized: "Too many subscription redirects")
        case .responseTooLarge: String(localized: "Subscription content is too large")
        case .invalidName: String(localized: "The name can’t be empty, start with “.”, or contain “/” or “:”")
        case .duplicateName(let name): String(localized: "A profile named “\(name)” already exists")
        case .notFound(let name): String(localized: "The profile “\(name)” no longer exists")
        case .readFailed: String(localized: "Unable to read the selected file")
        case .saveFailed: String(localized: "Unable to save the profile file")
        case .deleteFailed: String(localized: "Unable to move the profile to the Trash")
        }
    }
}

/// 校验远程订阅及面板下载链接：仅允许公网 HTTPS 地址，拦截本地回环、链路本地、保留及内网地址
nonisolated enum SubscriptionURLValidator {
    @discardableResult
    static func validate(_ rawString: String) throws -> URL {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            throw ProfileError.invalidSubscriptionURL
        }
        return try validate(url)
    }

    @discardableResult
    static func validate(_ url: URL) throws -> URL {
        guard let scheme = url.scheme?.lowercased() else {
            throw ProfileError.invalidSubscriptionURL
        }
        guard scheme == "https" else {
            throw ProfileError.insecureSubscriptionURL
        }
        guard let host = url.host(percentEncoded: false), !host.isEmpty else {
            throw ProfileError.invalidSubscriptionURL
        }
        if isBlockedHost(host) {
            throw ProfileError.unsafeSubscriptionHost
        }
        return url
    }

    /// 用户已输入完整协议头（含 `://`）但未通过校验时返回提示，避免打字中途报错
    static func validationHint(for rawString: String) -> String? {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("://") else { return nil }
        do {
            try validate(trimmed)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func isBlockedHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zoneIndex = host.firstIndex(of: "%") {
            host = String(host[..<zoneIndex])
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return true }

        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal") {
            return true
        }

        // 先检测标准及非规范 IPv4 字面量（含八进制、十六进制、整数与短格式如 127.1）
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 || inet_aton(host, &ipv4) == 1 {
            return isBlockedIPv4(UInt32(bigEndian: ipv4.s_addr))
        }

        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            return isBlockedIPv6(ipv6)
        }

        return false
    }

    private static func isBlockedIPv4(_ address: UInt32) -> Bool {
        let firstOctet = (address >> 24) & 0xFF
        let secondOctet = (address >> 16) & 0xFF

        switch firstOctet {
        case 0: return true // 0.0.0.0/8 本网络/未指定
        case 10: return true // 10.0.0.0/8 私网
        case 127: return true // 127.0.0.0/8 回环
        case 169 where secondOctet == 254: return true // 169.254.0.0/16 链路本地与元数据地址
        case 172 where (16...31).contains(secondOctet): return true // 172.16.0.0/12 私网
        case 192 where secondOctet == 168: return true // 192.168.0.0/16 私网
        case 224...255: return true // 组播与保留地址段
        default: return false
        }
    }

    private static func isBlockedIPv6(_ address: in6_addr) -> Bool {
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        guard bytes.count == 16 else { return true }

        // ::/96（含未指定 ::、回环 ::1 及 IPv4 兼容地址）
        if bytes[0..<12].allSatisfy({ $0 == 0 }) {
            let mapped = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return mapped == 0 || mapped == 1 || isBlockedIPv4(mapped)
        }

        // ::ffff:0:0/96（IPv4 映射 IPv6 地址）
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let mapped = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return isBlockedIPv4(mapped)
        }

        // fc00::/7 唯一本地地址
        if (bytes[0] & 0xFE) == 0xFC { return true }
        // fe80::/10 链路本地地址
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }
        // ff00::/8 组播地址
        if bytes[0] == 0xFF { return true }

        return false
    }
}

/// 管理当前内核的配置：以配置目录中的文件为准生成列表，监听目录变化自动刷新
@Observable
final class ProfileStore {
    private(set) var coreType: CoreType
    private(set) var profiles: [Profile] = []

    var selectedName: String? {
        didSet {
            guard !isSwitchingCore, selectedName != oldValue else { return }
            UserDefaults.standard.set(selectedName, forKey: coreType.selectedProfileKey)
            // 切换后不再保留已删除的旧配置
            reload()
        }
    }

    var selected: Profile? {
        profiles.first { $0.name == selectedName }
    }

    /// 正在更新的订阅配置名称
    private(set) var updatingNames: Set<String> = []

    @ObservationIgnored private var subscriptions: [String: Subscription] = [:]
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var autoUpdateTask: Task<Void, Never>?
    @ObservationIgnored private var isSwitchingCore = false
    @ObservationIgnored private static let autoUpdateCheckInterval = Duration.seconds(600)
    /// 订阅未提供 profile-update-interval 时的默认自动更新间隔（小时）
    @ObservationIgnored private static let defaultInterval = 24

    /// 订阅配置更新完成后调用，参数为内核类型和配置名称
    @ObservationIgnored var onUpdate: ((CoreType, String) -> Void)?
    /// 配置重命名后调用，参数为内核类型、旧名称和新名称，用于迁移其他地方引用的配置名称
    @ObservationIgnored var onRename: ((CoreType, String, String) -> Void)?

    init(coreType: CoreType = .mihomo) {
        self.coreType = coreType
        loadCurrentCore()
        startAutoUpdate()
    }

    /// 切换到另一内核的配置目录，保留各自上次选中的配置
    func switchCore(to newCore: CoreType) {
        guard newCore != coreType else { return }
        source?.cancel()
        source = nil

        isSwitchingCore = true
        defer { isSwitchingCore = false }

        coreType = newCore
        updatingNames = []
        loadCurrentCore()
    }

    private func loadCurrentCore() {
        subscriptions = [:]
        loadSubscriptions()
        // 先按无选中状态扫描目录，再恢复上次选中的有效配置
        selectedName = nil
        reload()

        let stored = UserDefaults.standard.string(forKey: coreType.selectedProfileKey)
        selectedName = profiles.contains { $0.name == stored } ? stored : nil
        startMonitoring()
    }

    /// 下载订阅并保存为新配置
    func addSubscription(url: URL, name: String) async throws {
        let targetCore = coreType
        try checkName(name)
        let validatedURL = try SubscriptionURLValidator.validate(url)
        let (data, interval) = try await Self.download(validatedURL, userAgent: targetCore.subscriptionUserAgent)
        let subscription = Subscription(url: validatedURL, updatedAt: .now, interval: interval ?? Self.defaultInterval)
        try await add(name: name, data: data, subscription: subscription, coreType: targetCore)
    }

    /// 复制本地配置文件到配置目录，原文件不受影响
    func importLocal(fileURL: URL, name: String) async throws {
        let targetCore = coreType
        try checkName(name)

        let accessing = fileURL.startAccessingSecurityScopedResource()
        defer { if accessing { fileURL.stopAccessingSecurityScopedResource() } }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            NSLog("读取本地配置失败：\(error)")
            throw ProfileError.readFailed
        }
        try await add(name: name, data: data, subscription: nil, coreType: targetCore)
    }

    /// 重新下载订阅并覆盖配置文件，配置覆写保留；传入新的订阅链接时，校验通过后才替换原链接
    func update(_ profile: Profile, from url: URL? = nil) async throws {
        let targetCore = coreType
        guard let subscription = profile.subscription, !updatingNames.contains(profile.name) else { return }
        updatingNames.insert(profile.name)
        defer { updatingNames.remove(profile.name) }

        let validatedURL = try SubscriptionURLValidator.validate(url ?? subscription.url)
        let (data, _) = try await Self.download(validatedURL, userAgent: targetCore.subscriptionUserAgent)
        try await ConfigValidator.validate(
            profile: data,
            profileOverride: ConfigOverride.profile(targetCore, profile.name).load(),
            coreType: targetCore
        )
        try write(data, to: profile)

        guard coreType == targetCore else { return }
        // 下载期间可能修改了自动更新间隔，以最新的为准
        if url != nil {
            subscriptions[profile.name]?.url = validatedURL
        }
        subscriptions[profile.name]?.updatedAt = .now
        saveSubscriptions()
        reload()
        onUpdate?(targetCore, profile.name)
    }

    /// 设置订阅的自动更新间隔（小时），nil 表示关闭
    func setInterval(_ interval: Int?, of profile: Profile) {
        guard subscriptions[profile.name] != nil else { return }
        subscriptions[profile.name]?.interval = interval
        saveSubscriptions()
        reload()
    }

    /// 重命名配置，同时迁移以名称关联的订阅信息、配置覆写和选中状态；
    /// 都在主线程同步完成，目录监听的刷新排在之后执行，不会把迁移中的数据当成过期数据清理
    func rename(_ profile: Profile, to newName: String) throws {
        let oldName = profile.name
        guard newName != oldName else { return }
        try checkName(newName, excluding: oldName)
        try checkExists(profile)

        let newURL = ProfileDirectory.fileURL(forName: newName, coreType: coreType)
        guard FileManager.moveItemAllowingCaseChange(at: profile.fileURL, to: newURL) else {
            throw ProfileError.saveFailed
        }
        ConfigOverride.renameProfileOverride(for: coreType, from: oldName, to: newName)
        subscriptions[newName] = subscriptions.removeValue(forKey: oldName)
        saveSubscriptions()
        onRename?(coreType, oldName, newName)

        if selectedName == oldName {
            // didSet 中会刷新列表
            selectedName = newName
        } else {
            reload()
        }
    }

    /// 移到废纸篓以便恢复；订阅信息和配置覆写由 reload() 清理，选中的配置以“已删除”状态保留到切换
    func delete(_ profile: Profile) throws {
        try checkExists(profile)
        do {
            try FileManager.default.trashItem(at: profile.fileURL, resultingItemURL: nil)
        } catch {
            NSLog("删除配置失败：\(error)")
            throw ProfileError.deleteFailed
        }
        reload()
    }

    /// 校验后保存编辑过的配置内容
    func saveContent(_ text: String, of profile: Profile) async throws {
        let targetCore = coreType
        let data = Data(text.utf8)
        try await ConfigValidator.validate(
            profile: data,
            profileOverride: ConfigOverride.profile(targetCore, profile.name).load(),
            coreType: targetCore
        )
        try write(data, to: profile)
    }

    /// 校验应用覆写后的配置，通过后保存配置覆写
    func saveOverride(_ text: String, of profile: Profile) async throws {
        let targetCore = coreType
        let data: Data
        do {
            data = try Data(contentsOf: profile.fileURL)
        } catch {
            NSLog("读取配置失败：\(error)")
            throw ProfileError.readFailed
        }
        try await ConfigValidator.validate(profileOverride: text, of: data, coreType: targetCore)
        try checkExists(profile)
        try ConfigOverride.profile(targetCore, profile.name).save(text)
    }

    /// 下载和校验期间配置可能已被删除，写入前确认，避免重新创建
    private func write(_ data: Data, to profile: Profile) throws {
        try checkExists(profile)
        do {
            try Self.writePrivateFile(data, to: profile.fileURL)
        } catch {
            NSLog("写入配置失败：\(error)")
            throw ProfileError.saveFailed
        }
    }

    private func checkExists(_ profile: Profile) throws {
        guard FileManager.default.fileExists(atPath: profile.fileURL.path) else {
            throw ProfileError.notFound(profile.name)
        }
    }

    /// 名称即文件名：需合法、不含控制字符、不为保留名且不与目录中已有配置重复（APFS 默认不区分大小写）；
    /// 重命名时排除配置自身，允许只修改大小写
    func checkName(_ name: String, excluding current: String? = nil) throws {
        guard !name.isEmpty,
              !name.hasPrefix("."),
              !name.contains("/"),
              !name.contains(":"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              name.utf8.count <= 200,
              name.caseInsensitiveCompare("profiles") != .orderedSame
        else {
            throw ProfileError.invalidName
        }
        if let current, current.caseInsensitiveCompare(name) == .orderedSame { return }
        let exists = profiles.contains { !$0.isDeleted && $0.name.caseInsensitiveCompare(name) == .orderedSame }
            || FileManager.default.fileExists(atPath: ProfileDirectory.fileURL(forName: name, coreType: coreType).path)
        if exists {
            throw ProfileError.duplicateName(name)
        }
    }

    /// 校验配置本身和应用全局覆写后的配置，通过后写入配置文件，首个配置会自动选中
    private func add(name: String, data: Data, subscription: Subscription?, coreType targetCore: CoreType) async throws {
        try await ConfigValidator.validate(profile: data, profileOverride: "", coreType: targetCore)

        // 若异步校验期间用户切换了内核，中止写入避免写错目录
        guard coreType == targetCore else { return }

        // 下载和校验期间可能已添加同名配置，写入前再确认一次
        try checkName(name)

        guard ProfileDirectory.createIfNeeded(for: targetCore) else { throw ProfileError.saveFailed }
        do {
            try Self.writePrivateFile(data, to: ProfileDirectory.fileURL(forName: name, coreType: targetCore))
        } catch {
            NSLog("写入配置失败：\(error)")
            throw ProfileError.saveFailed
        }

        subscriptions[name] = subscription
        saveSubscriptions()
        reload()
        if selectedName == nil {
            selectedName = name
        }
    }

    /// 扫描配置目录重建列表；选中的配置文件被删除时以“已删除”状态保留
    private func reload() {
        let dirURL = ProfileDirectory.url(for: coreType)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else {
            return
        }

        // 排除同目录中存放订阅元数据的 profiles.json
        var profiles = files
            .filter {
                $0.lastPathComponent != "profiles.json"
                    && coreType.profileFileExtensions.contains($0.pathExtension.lowercased())
            }
            .map { url in
                let name = url.deletingPathExtension().lastPathComponent
                return Profile(name: name, fileURL: url, subscription: subscriptions[name])
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        // 此状态表示“内核仍在运行已删除的配置”，切换配置后才从列表移除（见 CoreManager）
        if let selectedName, !profiles.contains(where: { $0.name == selectedName }) {
            profiles.append(Profile(
                name: selectedName,
                fileURL: ProfileDirectory.fileURL(forName: selectedName, coreType: coreType),
                isDeleted: true
            ))
        }

        self.profiles = profiles

        // 清理文件已不存在的订阅信息和配置覆写，避免之后同名的本地文件被误认为订阅或沿用旧覆写
        let existing = Set(profiles.lazy.filter { !$0.isDeleted }.map(\.name))
        ConfigOverride.removeProfileOverrides(for: coreType, except: existing)
        let stale = subscriptions.keys.filter { !existing.contains($0) }
        if !stale.isEmpty {
            stale.forEach { subscriptions[$0] = nil }
            saveSubscriptions()
        }
    }

    private func startMonitoring() {
        guard ProfileDirectory.createIfNeeded(for: coreType) else { return }
        let fd = open(ProfileDirectory.url(for: coreType).path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.reload()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        self.source = source
    }

    /// 定时检查到期的订阅；ContinuousClock 在睡眠期间继续计时，唤醒后会尽快检查
    private func startAutoUpdate() {
        autoUpdateTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.updateDueSubscriptions()
                try? await Task.sleep(for: Self.autoUpdateCheckInterval)
            }
        }
    }

    /// 自动更新失败只记录日志，下次检查时重试，避免断网时反复通知
    private func updateDueSubscriptions() async {
        let targetCore = coreType
        let due = profiles.filter { profile in
            guard !profile.isDeleted, let next = profile.subscription?.nextUpdate else { return false }
            return next <= .now
        }
        for profile in due {
            guard coreType == targetCore else { break }
            do {
                try await update(profile)
            } catch {
                NSLog("自动更新配置“\(profile.name)”失败：\(Self.sanitizedLogMessage(for: error))")
            }
        }
    }

    private func loadSubscriptions() {
        guard let data = try? Data(contentsOf: ProfileDirectory.metadataURL(for: coreType)) else { return }
        do {
            subscriptions = try JSONDecoder().decode([String: Subscription].self, from: data)
        } catch {
            NSLog("读取配置信息失败：\(error)")
        }
    }

    private func saveSubscriptions() {
        guard ProfileDirectory.createIfNeeded(for: coreType) else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try Self.writePrivateFile(encoder.encode(subscriptions), to: ProfileDirectory.metadataURL(for: coreType))
        } catch {
            NSLog("保存配置信息失败：\(error)")
        }
    }

    /// 配置文件与订阅元数据可能含鉴权信息，仅允许当前用户读写（0600）
    private static func writePrivateFile(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// 避免 NSError userInfo 中的 NSURLErrorFailingURLStringErrorKey 把带 token 的订阅链接写入日志
    private static func sanitizedLogMessage(for error: Error) -> String {
        if error is ProfileError || error is ConfigValidationError || error is CoreConfigError || error is CoreError {
            return error.localizedDescription
        }
        let nsError = error as NSError
        return "\(nsError.domain) (\(nsError.code)): \(error.localizedDescription)"
    }

    /// 按当前内核对应的 UA 请求，使订阅服务返回对应格式的配置；同时返回订阅建议的更新间隔（小时）
    @concurrent
    private nonisolated static func download(_ url: URL, userAgent: String) async throws -> (Data, Int?) {
        let validatedURL = try SubscriptionURLValidator.validate(url)

        var request = URLRequest(url: validatedURL, timeoutInterval: 30)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60

        let delegate = SubscriptionDownloadDelegate()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let task = session.dataTask(with: request)
        return try await delegate.start(task: task)
    }
}

private nonisolated final class SubscriptionDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let maxBytes = 16 * 1024 * 1024
    private static let maxRedirects = 5

    private struct State {
        var buffer = Data()
        var interval: Int?
        var redirectCount = 0
        var failure: Error?
        var continuation: CheckedContinuation<(Data, Int?), Error>?
        var isCompleted = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func start(task: URLSessionDataTask) async throws -> (Data, Int?) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let immediateResult: Result<(Data, Int?), Error>? = state.withLock { state in
                    if state.isCompleted {
                        if let failure = state.failure {
                            return .failure(failure)
                        }
                        let data = state.buffer
                        state.buffer = Data()
                        return .success((data, state.interval))
                    }
                    state.continuation = continuation
                    return nil
                }
                if let immediateResult {
                    continuation.resume(with: immediateResult)
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let allowedRequest: URLRequest? = state.withLock { state in
            state.redirectCount += 1
            if state.redirectCount > Self.maxRedirects {
                state.failure = ProfileError.tooManyRedirects
                return nil
            }
            guard let nextURL = request.url else {
                state.failure = ProfileError.unsafeRedirect
                return nil
            }
            do {
                try SubscriptionURLValidator.validate(nextURL)
            } catch {
                state.failure = ProfileError.unsafeRedirect
                return nil
            }
            return request
        }
        if let allowedRequest {
            completionHandler(allowedRequest)
        } else {
            completionHandler(nil)
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let disposition: URLSession.ResponseDisposition = state.withLock { state in
            if let http = response as? HTTPURLResponse {
                guard (200..<300).contains(http.statusCode) else {
                    state.failure = ProfileError.badStatus(http.statusCode)
                    return .cancel
                }
                if http.expectedContentLength > Int64(Self.maxBytes) {
                    state.failure = ProfileError.responseTooLarge
                    return .cancel
                }
                state.interval = Self.parseInterval(from: http)
            }
            if response.expectedContentLength > Int64(Self.maxBytes) {
                state.failure = ProfileError.responseTooLarge
                return .cancel
            }
            return .allow
        }
        completionHandler(disposition)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let shouldCancel: Bool = state.withLock { state in
            guard state.failure == nil else { return true }
            if state.buffer.count + data.count > Self.maxBytes {
                state.failure = ProfileError.responseTooLarge
                state.buffer = Data()
                return true
            }
            state.buffer.append(data)
            return false
        }
        if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let completion: (CheckedContinuation<(Data, Int?), Error>, Result<(Data, Int?), Error>)? = state.withLock { state in
            guard !state.isCompleted else { return nil }
            state.isCompleted = true
            if state.failure == nil, let error {
                state.failure = error
            }
            guard let continuation = state.continuation else { return nil }
            state.continuation = nil
            let result: Result<(Data, Int?), Error> = if let failure = state.failure {
                .failure(failure)
            } else {
                .success((state.buffer, state.interval))
            }
            state.buffer = Data()
            return (continuation, result)
        }
        if let completion {
            completion.0.resume(with: completion.1)
        }
    }

    private static func parseInterval(from response: HTTPURLResponse) -> Int? {
        let header = response.value(forHTTPHeaderField: "profile-update-interval")
        guard let hours = header.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }),
              hours.isFinite,
              hours > 0
        else {
            return nil
        }
        return max(1, Int(min(hours, 8760).rounded())))
    }
}
