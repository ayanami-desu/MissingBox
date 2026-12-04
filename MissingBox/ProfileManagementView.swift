//
//  ProfileManagementView.swift
//  MissingBox
//
//  统一管理配置：列表切换、新增/删除、基本信息与自动更新、查看/编辑配置、配置覆写、全局覆写与运行时配置
//

import SwiftUI

struct ProfileManagementView: View {
    static let windowID = "profile-management"

    private enum SidebarItem: Hashable {
        case profile(String)
        case globalOverride
        case runtimeConfig
    }

    private enum ProfileDetailTab: String, CaseIterable, Identifiable {
        case info
        case content
        case override

        var id: Self { self }

        func title(isReadOnly: Bool) -> String {
            switch self {
            case .info: String(localized: "Info")
            case .content: isReadOnly ? String(localized: "View Config") : String(localized: "Edit Config")
            case .override: String(localized: "Override")
            }
        }
    }

    @Environment(CoreManager.self) private var core
    @Environment(ProfileStore.self) private var profileStore

    @State private var selection: SidebarItem?
    @State private var selectedTab: ProfileDetailTab = .info
    @State private var isAddSheetPresented = false
    @State private var profilePendingDelete: Profile?
    @State private var deleteErrorMessage: String?

    private var inspectedProfile: Profile? {
        guard case .profile(let name) = selection else { return nil }
        return profileStore.profiles.first { $0.name == name }
    }

    private var deletableSelectedProfile: Profile? {
        guard let profile = inspectedProfile, !profile.isDeleted else { return nil }
        return profile
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 224)

            Divider()

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 780, minHeight: 520)
        .navigationTitle("Profiles")
        .onAppear {
            syncInitialSelection()
        }
        .onChange(of: profileStore.coreType) {
            // 切换内核后，把配置选中项重置到新内核的当前配置（全局覆写与运行时配置保持不变）
            if case .profile = selection {
                selection = defaultProfileSelection()
            } else if selection == nil {
                selection = defaultProfileSelection()
            }
        }
        .sheet(isPresented: $isAddSheetPresented) {
            AddProfileView { addedName in
                selection = .profile(addedName)
                selectedTab = .info
            }
        }
        .confirmationDialog(
            "Delete “\(profilePendingDelete?.name ?? "")”?",
            isPresented: Binding(
                get: { profilePendingDelete != nil },
                set: { if !$0 { profilePendingDelete = nil } }
            ),
            presenting: profilePendingDelete
        ) { profile in
            Button("Move to Trash", role: .destructive) {
                delete(profile)
            }
        } message: { _ in
            Text("The profile file will be moved to the Trash, and its profile override will be removed.")
        }
        .alert("Unable to Delete Profile", isPresented: Binding(
            get: { deleteErrorMessage != nil },
            set: { if !$0 { deleteErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            if let deleteErrorMessage {
                Text(deleteErrorMessage)
            }
        }
    }

    // MARK: - 左侧边栏

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                Section("Profiles") {
                    if profileStore.profiles.isEmpty {
                        Text("No Profiles")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(profileStore.profiles) { profile in
                            sidebarProfileRow(profile)
                                .tag(SidebarItem.profile(profile.name))
                                .contextMenu {
                                    profileContextMenu(profile)
                                }
                        }
                    }
                }

                Section("Global") {
                    Label("Global Override", systemImage: "gearshape.2")
                        .tag(SidebarItem.globalOverride)

                    Label("Runtime Config", systemImage: "doc.plaintext")
                        .tag(SidebarItem.runtimeConfig)
                }
            }
            .listStyle(.sidebar)

            Divider()

            HStack(spacing: 4) {
                Button {
                    isAddSheetPresented = true
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 24, height: 22)
                }
                .help("Add Profile")

                Button {
                    profilePendingDelete = deletableSelectedProfile
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 24, height: 22)
                }
                .disabled(deletableSelectedProfile == nil)
                .help("Delete Profile")

                Spacer()

                Button {
                    let targetFile = deletableSelectedProfile?.fileURL ?? profileStore.selected?.fileURL
                    ProfileDirectory.open(for: profileStore.coreType, selecting: targetFile)
                } label: {
                    Image(systemName: "folder")
                        .frame(width: 24, height: 22)
                }
                .help("Open Profiles Folder")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    private func sidebarProfileRow(_ profile: Profile) -> some View {
        let isActive = profileStore.selectedName == profile.name
        let isUpdating = profileStore.updatingNames.contains(profile.name)

        return HStack(spacing: 6) {
            Group {
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .frame(width: 14)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: profile.displayName)
                    .foregroundStyle(profile.isDeleted ? .secondary : .primary)
                    .lineLimit(1)

                Text(profile.subscription == nil ? ProfileSource.local.title : ProfileSource.subscription.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isUpdating {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func profileContextMenu(_ profile: Profile) -> some View {
        if !profile.isDeleted {
            if profileStore.selectedName != profile.name {
                Button("Use Profile") {
                    profileStore.selectedName = profile.name
                }
            }

            if profile.subscription != nil {
                Button("Update Profile") {
                    Task { await updateProfileWithNotification(profile) }
                }
                .disabled(profileStore.updatingNames.contains(profile.name))
            }

            Button("Show in Finder") {
                ProfileDirectory.open(for: profileStore.coreType, selecting: profile.fileURL)
            }

            Divider()

            Button("Delete Profile…", role: .destructive) {
                profilePendingDelete = profile
            }
        }
    }

    // MARK: - 右侧详情区

    @ViewBuilder
    private var detailPane: some View {
        switch selection {
        case .profile(let name):
            if let profile = profileStore.profiles.first(where: { $0.name == name }), !profile.isDeleted {
                profileDetail(profile)
            } else {
                ContentUnavailableView(
                    "Unable to Open Profile",
                    systemImage: "exclamationmark.triangle",
                    description: Text(ProfileError.notFound(name).localizedDescription)
                )
            }

        case .globalOverride:
            VStack(spacing: 0) {
                toolHeader(
                    title: "Global Override",
                    subtitle: core.activeCore.displayName
                )
                Divider()
                GlobalOverrideEditor(coreType: core.activeCore)
                    .id("\(core.activeCore.rawValue)-global-override")
            }

        case .runtimeConfig:
            VStack(spacing: 0) {
                toolHeader(
                    title: "Runtime Config",
                    subtitle: core.activeCore.displayName
                )
                Divider()
                if let runtimeConfig = core.runtimeConfig {
                    CoreCodeEditor(
                        coreType: core.activeCore,
                        text: .constant(runtimeConfig),
                        hint: "Generated by merging the profile, overrides, and app settings. Refreshes automatically when the core reloads."
                    )
                } else {
                    ContentUnavailableView(
                        "Core Not Running",
                        systemImage: "doc.text",
                        description: Text("The config passed to the core can be viewed once the core is running.")
                    )
                }
            }

        case nil:
            ContentUnavailableView {
                Label("No Profile Selected", systemImage: "doc.text")
            } description: {
                Text("Select a profile from the sidebar, or add a new subscription or local config.")
            } actions: {
                Button("Add Profile") {
                    isAddSheetPresented = true
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func profileDetail(_ profile: Profile) -> some View {
        let isReadOnly = profile.subscription != nil
        let isActive = profileStore.selectedName == profile.name
        let isUpdating = profileStore.updatingNames.contains(profile.name)

        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: profile.name)
                            .font(.headline)
                            .lineLimit(1)

                        if isActive {
                            Text("Active")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color.accentColor.opacity(0.14))
                                )
                        }
                    }

                    Text(profile.subscription == nil ? ProfileSource.local.title : ProfileSource.subscription.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Picker("Section", selection: $selectedTab) {
                    ForEach(ProfileDetailTab.allCases) { tab in
                        Text(tab.title(isReadOnly: isReadOnly)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                if profile.subscription != nil {
                    Button {
                        Task { await updateProfileWithNotification(profile) }
                    } label: {
                        if isUpdating {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Update")
                        }
                    }
                    .disabled(isUpdating)
                }

                if !isActive {
                    Button("Use Profile") {
                        profileStore.selectedName = profile.name
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            switch selectedTab {
            case .info:
                ProfileInfoTab(
                    profile: profile,
                    onRenamed: { selection = .profile($0) },
                    onRequestDelete: { profilePendingDelete = profile }
                )
                .id("\(profileStore.coreType.rawValue)-\(profile.name)-info")

            case .content:
                ProfileContentTab(
                    coreType: profileStore.coreType,
                    profile: profile
                )
                .id("\(profileStore.coreType.rawValue)-\(profile.name)-content")

            case .override:
                ProfileOverrideTab(
                    coreType: profileStore.coreType,
                    profile: profile
                )
                .id("\(profileStore.coreType.rawValue)-\(profile.name)-override")
            }
        }
    }

    private func toolHeader(title: LocalizedStringKey, subtitle: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(verbatim: subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 辅助方法

    private func syncInitialSelection() {
        if selection == nil {
            selection = defaultProfileSelection()
        }
    }

    private func defaultProfileSelection() -> SidebarItem? {
        if let selected = profileStore.selectedName,
           profileStore.profiles.contains(where: { $0.name == selected }) {
            return .profile(selected)
        }
        if let first = profileStore.profiles.first {
            return .profile(first.name)
        }
        return nil
    }

    private func delete(_ profile: Profile) {
        do {
            try profileStore.delete(profile)
            if selection == .profile(profile.name) {
                selection = defaultProfileSelection()
            }
        } catch {
            deleteErrorMessage = error.localizedDescription
        }
    }

    private func updateProfileWithNotification(_ profile: Profile) async {
        do {
            try await profileStore.update(profile)
            Notifier.post(id: "profile", title: "Profile Updated", body: profile.name)
        } catch {
            Notifier.post(id: "profile", title: "Failed to Update Profile", body: error.localizedDescription)
        }
    }
}

// MARK: - 详情页签：基本信息

private struct ProfileInfoTab: View {
    let profile: Profile
    let onRenamed: (String) -> Void
    let onRequestDelete: () -> Void

    @Environment(ProfileStore.self) private var profileStore

    @State private var newName: String
    @State private var urlString: String
    @State private var isSaving = false
    @State private var isSavedIndicatorVisible = false
    @State private var errorMessage: String?

    init(profile: Profile, onRenamed: @escaping (String) -> Void, onRequestDelete: @escaping () -> Void) {
        self.profile = profile
        self.onRenamed = onRenamed
        self.onRequestDelete = onRequestDelete
        _newName = State(initialValue: profile.name)
        _urlString = State(initialValue: profile.subscription?.url.absoluteString ?? "")
    }

    private var trimmedName: String {
        newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 与新增配置一致，只接受公网 HTTPS 链接
    private var subscriptionURL: URL? {
        guard profile.subscription != nil else { return nil }
        return try? SubscriptionURLValidator.validate(urlString)
    }

    private var subscriptionValidationHint: String? {
        guard profile.subscription != nil else { return nil }
        return SubscriptionURLValidator.validationHint(for: urlString)
    }

    private var changedURL: URL? {
        guard let url = subscriptionURL, url != profile.subscription?.url else { return nil }
        return url
    }

    private var isBusy: Bool {
        isSaving || profileStore.updatingNames.contains(profile.name)
    }

    private var canSave: Bool {
        guard !isBusy, !trimmedName.isEmpty else { return false }
        if profile.subscription != nil, subscriptionURL == nil { return false }
        return trimmedName != profile.name || changedURL != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                LabeledContent("Type", value: profile.subscription == nil ? ProfileSource.local.title : ProfileSource.subscription.title)

                TextField("Name", text: $newName, prompt: Text("Required, also used as the file name"))

                if let subscription = profile.subscription {
                    TextField("Subscription URL", text: $urlString, prompt: Text(verbatim: "https://"))

                    if errorMessage == nil, let subscriptionValidationHint {
                        Text(subscriptionValidationHint)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    Picker("Auto Update", selection: Binding(
                        get: { subscription.interval },
                        set: { profileStore.setInterval($0, of: profile) }
                    )) {
                        // 订阅建议的间隔可能不在预设选项中
                        let options = Subscription.autoUpdateIntervals.contains(subscription.interval)
                            ? Subscription.autoUpdateIntervals
                            : Subscription.autoUpdateIntervals + [subscription.interval]
                        ForEach(options, id: \.self) { interval in
                            Text(Subscription.intervalTitle(of: interval)).tag(interval)
                        }
                    }

                    LabeledContent("Last Updated", value: subscription.updatedAt.formatted(date: .numeric, time: .shortened))
                }

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            .disabled(isBusy)

            Divider()

            HStack {
                Button("Show in Finder") {
                    ProfileDirectory.open(for: profileStore.coreType, selecting: profile.fileURL)
                }

                Button("Delete Profile…", role: .destructive) {
                    onRequestDelete()
                }
                .disabled(isBusy)

                Spacer()

                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                    Text("Downloading…")
                        .foregroundStyle(.secondary)
                } else if isSavedIndicatorVisible {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("Saved")
                        .foregroundStyle(.secondary)
                }

                Button("Save") {
                    Task { await save() }
                }
                .keyboardShortcut("s")
                .disabled(!canSave)
            }
            .padding()
        }
        .onChange(of: newName) {
            errorMessage = nil
            isSavedIndicatorVisible = false
        }
        .onChange(of: urlString) {
            errorMessage = nil
            isSavedIndicatorVisible = false
        }
    }

    /// 先检查新名称，再在原名称下更新订阅，最后重命名，避免订阅已更新而名称不可用
    private func save() async {
        errorMessage = nil
        isSavedIndicatorVisible = false
        isSaving = true
        defer { isSaving = false }

        let oldName = profile.name
        let targetCore = profileStore.coreType

        do {
            if trimmedName != oldName {
                try profileStore.checkName(trimmedName, excluding: oldName)
            }
            if let url = changedURL {
                try await profileStore.update(profile, from: url)
            }
            if trimmedName != oldName,
               profileStore.coreType == targetCore,
               let current = profileStore.profiles.first(where: { $0.name == oldName && !$0.isDeleted }) {
                try profileStore.rename(current, to: trimmedName)
                onRenamed(trimmedName)
            } else {
                isSavedIndicatorVisible = true
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 详情页签：配置内容

private struct ProfileContentTab: View {
    let coreType: CoreType
    let profile: Profile

    @Environment(CoreManager.self) private var core
    @Environment(ProfileStore.self) private var profileStore

    @State private var text = ""
    @State private var savedText = ""
    @State private var isLoaded = false
    @State private var loadError: String?

    private var isReadOnly: Bool {
        profile.subscription != nil
    }

    private var hint: LocalizedStringKey {
        isReadOnly
            ? "Remote profiles are read-only. Use a profile override to make changes."
            : "The profile itself and the result of applying overrides are validated before saving."
    }

    var body: some View {
        let saveAction: (() async throws -> Void)? = isReadOnly ? nil : { try await save() }

        Group {
            if let loadError {
                ContentUnavailableView("Unable to Open Profile", systemImage: "exclamationmark.triangle", description: Text(loadError))
            } else if isLoaded {
                CoreCodeEditor(
                    coreType: coreType,
                    text: $text,
                    hint: hint,
                    hasChanges: text != savedText,
                    onRevert: { text = savedText },
                    save: saveAction
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear(perform: load)
        .onChange(of: profile.subscription?.updatedAt) {
            if text == savedText {
                load()
            }
        }
    }

    private func load() {
        loadError = nil
        do {
            let content = try String(contentsOf: profile.fileURL, encoding: .utf8)
            savedText = content
            text = content
            isLoaded = true
        } catch {
            NSLog("读取配置失败：\(error)")
            loadError = ProfileError.readFailed.localizedDescription
        }
    }

    private func save() async throws {
        try await profileStore.saveContent(text, of: profile)
        savedText = text
        if profileStore.coreType == coreType && profileStore.selectedName == profile.name {
            core.reload()
        }
    }
}

// MARK: - 详情页签：配置覆写

private struct ProfileOverrideTab: View {
    let coreType: CoreType
    let profile: Profile

    @Environment(CoreManager.self) private var core
    @Environment(ProfileStore.self) private var profileStore

    @State private var text: String
    @State private var savedText: String

    init(coreType: CoreType, profile: Profile) {
        self.coreType = coreType
        self.profile = profile
        let initial = ConfigOverride.profile(coreType, profile.name).load()
        _text = State(initialValue: initial)
        _savedText = State(initialValue: initial)
    }

    var body: some View {
        CoreCodeEditor(
            coreType: coreType,
            text: $text,
            hint: ConfigOverride.profile(coreType, profile.name).hint,
            hasChanges: text != savedText,
            onRevert: { text = savedText },
            save: save
        )
    }

    private func save() async throws {
        try await profileStore.saveOverride(text, of: profile)
        savedText = text
        if profileStore.coreType == coreType, profileStore.selectedName == profile.name {
            core.reload()
        }
    }
}

// MARK: - 全局覆写

private struct GlobalOverrideEditor: View {
    let coreType: CoreType

    @Environment(CoreManager.self) private var core

    @State private var text: String
    @State private var savedText: String

    init(coreType: CoreType) {
        self.coreType = coreType
        let initial = ConfigOverride.global(coreType).load()
        _text = State(initialValue: initial)
        _savedText = State(initialValue: initial)
    }

    var body: some View {
        CoreCodeEditor(
            coreType: coreType,
            text: $text,
            hint: ConfigOverride.global(coreType).hint,
            hasChanges: text != savedText,
            onRevert: { text = savedText },
            save: save
        )
    }

    private func save() async throws {
        try ConfigOverride.global(coreType).save(text)
        savedText = text
        if core.activeCore == coreType {
            core.reload()
        }
    }
}
