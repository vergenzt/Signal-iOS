//
// Copyright 2026 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import SignalServiceKit
import SignalUI

/// Create/edit form for a single Notification Profile.
class NotificationProfileViewController: OWSTableViewController2 {

    enum Mode {
        case create
        case edit(profileRowId: Int64)
    }

    static let presetColors: [(name: String, value: UInt32)] = [
        ("Blue", 0xFF2C6BED),
        ("Red", 0xFFEE5C4C),
        ("Green", 0xFF3DA35A),
        ("Purple", 0xFF8C5AE2),
        ("Orange", 0xFFE38C28),
        ("Pink", 0xFFE36BA5),
    ]

    private let mode: Mode

    // Draft state.
    private var profileId: Data?
    private var draftName: String
    private var emoji: String?
    private var color: UInt32
    private var allowAllCalls: Bool
    private var allowAllMentions: Bool
    private var scheduleEnabled: Bool
    private var scheduleStartTime: Int
    private var scheduleEndTime: Int
    private var scheduleDays: NotificationProfileDays
    private var recipientRowIds: [Int64]
    private var groupIds: [Data]

    private var manager: NotificationProfileManager { DependenciesBridge.shared.notificationProfileManager }

    private lazy var nameTextField = OWSTextField(
        placeholder: OWSLocalizedString(
            "NOTIFICATION_PROFILE_NAME_PLACEHOLDER",
            comment: "Placeholder for the notification profile name field.",
        ),
        returnKeyType: .done,
    )

    @objc
    private func nameTextFieldChanged() {
        draftName = nameTextField.text ?? ""
    }

    init(mode: Mode) {
        self.mode = mode
        switch mode {
        case .create:
            profileId = nil
            draftName = ""
            emoji = nil
            color = Self.presetColors.first!.value
            allowAllCalls = true
            allowAllMentions = false
            scheduleEnabled = false
            scheduleStartTime = 900
            scheduleEndTime = 1700
            scheduleDays = .weekdays
            recipientRowIds = []
            groupIds = []
        case .edit(let rowId):
            var loaded: NotificationProfileRecord?
            var members: [NotificationProfileAllowedMember] = []
            SSKEnvironment.shared.databaseStorageRef.read { tx in
                loaded = DependenciesBridge.shared.notificationProfileManager.fetchProfile(rowId: rowId, tx: tx)
                members = DependenciesBridge.shared.notificationProfileManager.fetchAllowedMembers(profileRowId: rowId, tx: tx)
            }
            let p = loaded ?? NotificationProfileRecord(id: rowId, profileId: Data(count: 16), name: "")
            profileId = p.profileId
            draftName = p.name
            emoji = p.emoji
            color = p.color
            allowAllCalls = p.allowAllCalls
            allowAllMentions = p.allowAllMentions
            scheduleEnabled = p.scheduleEnabled
            scheduleStartTime = p.scheduleStartTime
            scheduleEndTime = p.scheduleEndTime
            scheduleDays = p.scheduleDays
            recipientRowIds = members.compactMap { $0.recipientRowId }
            groupIds = members.compactMap { $0.groupId }
        }
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        switch mode {
        case .create:
            title = OWSLocalizedString("NOTIFICATION_PROFILE_NEW_TITLE", comment: "Title for the new notification profile screen.")
            navigationItem.leftBarButtonItem = .cancelButton { [weak self] in
                self?.navigationController?.popViewController(animated: true)
            }
        case .edit:
            title = OWSLocalizedString("NOTIFICATION_PROFILE_EDIT_TITLE", comment: "Title for the edit notification profile screen.")
        }
        navigationItem.rightBarButtonItem = .doneButton { [weak self] in self?.save() }
        nameTextField.text = draftName
        nameTextField.delegate = self
        nameTextField.addTarget(self, action: #selector(nameTextFieldChanged), for: .editingChanged)
        updateTableContents()
    }

    // MARK: - Contents

    private func updateTableContents() {
        let contents = OWSTableContents()

        // Name / emoji / color.
        let identitySection = OWSTableSection()
        identitySection.add(.textFieldItem(nameTextField))
        identitySection.add(.item(
            name: OWSLocalizedString("NOTIFICATION_PROFILE_EMOJI", comment: "Row to choose a notification profile emoji."),
            accessoryText: emoji ?? OWSLocalizedString("NOTIFICATION_PROFILE_EMOJI_NONE", comment: "Accessory shown when no emoji is chosen."),
            actionBlock: { [weak self] in self?.presentEmojiPicker() },
        ))
        identitySection.add(.item(
            name: OWSLocalizedString("NOTIFICATION_PROFILE_COLOR", comment: "Row to choose a notification profile color."),
            accessoryText: Self.presetColors.first(where: { $0.value == color })?.name,
            actionBlock: { [weak self] in self?.presentColorPicker() },
        ))
        contents.add(identitySection)

        // Allow toggles.
        let allowSection = OWSTableSection()
        allowSection.headerTitle = OWSLocalizedString("NOTIFICATION_PROFILE_EXCEPTIONS_HEADER", comment: "Header for the allow-exceptions section.")
        allowSection.add(.switch(
            withText: OWSLocalizedString("NOTIFICATION_PROFILE_ALLOW_ALL_CALLS", comment: "Toggle to allow all calls while a profile is on."),
            isOn: { [weak self] in self?.allowAllCalls ?? false },
            actionBlock: { [weak self] toggle in self?.allowAllCalls = toggle.isOn },
        ))
        allowSection.add(.switch(
            withText: OWSLocalizedString("NOTIFICATION_PROFILE_ALLOW_ALL_MENTIONS", comment: "Toggle to allow all mentions while a profile is on."),
            isOn: { [weak self] in self?.allowAllMentions ?? false },
            actionBlock: { [weak self] toggle in self?.allowAllMentions = toggle.isOn },
        ))
        contents.add(allowSection)

        // Allowed members.
        let membersSection = OWSTableSection()
        membersSection.headerTitle = OWSLocalizedString("NOTIFICATION_PROFILE_ALLOWED_HEADER", comment: "Header for the allowed members section.")
        SSKEnvironment.shared.databaseStorageRef.read { tx in
            for rowId in recipientRowIds {
                guard let address = DependenciesBridge.shared.recipientDatabaseTable.fetchRecipient(rowId: rowId, tx: tx)?.address else { continue }
                let name = SSKEnvironment.shared.contactManagerRef.displayName(for: address, tx: tx).resolvedValue()
                membersSection.add(self.allowedMemberItem(
                    avatarDataSource: .address(address),
                    name: name,
                    removeAccessibilityName: name,
                    onRemove: { [weak self] in self?.removeRecipient(rowId) },
                ))
            }
            for groupId in groupIds {
                let groupThread = TSGroupThread.fetch(groupId: groupId, transaction: tx)
                let name = groupThread?.groupNameOrDefault
                    ?? OWSLocalizedString("NOTIFICATION_PROFILE_UNKNOWN_GROUP", comment: "Fallback name for an unknown group.")
                membersSection.add(self.allowedMemberItem(
                    avatarDataSource: groupThread.map { .thread($0) },
                    name: name,
                    removeAccessibilityName: name,
                    onRemove: { [weak self] in self?.removeGroup(groupId) },
                ))
            }
        }
        membersSection.add(.disclosureItem(
            withText: OWSLocalizedString("NOTIFICATION_PROFILE_ADD_MEMBERS", comment: "Row to add allowed people or groups."),
            actionBlock: { [weak self] in self?.presentMemberPicker() },
        ))
        contents.add(membersSection)

        // Schedule.
        let scheduleSection = OWSTableSection()
        scheduleSection.headerTitle = OWSLocalizedString("NOTIFICATION_PROFILE_SCHEDULE_HEADER", comment: "Header for the schedule section.")
        scheduleSection.add(.switch(
            withText: OWSLocalizedString("NOTIFICATION_PROFILE_SCHEDULE_ENABLED", comment: "Toggle to enable the weekly schedule."),
            isOn: { [weak self] in self?.scheduleEnabled ?? false },
            actionBlock: { [weak self] toggle in
                self?.scheduleEnabled = toggle.isOn
                self?.updateTableContents()
            },
        ))
        if scheduleEnabled {
            scheduleSection.add(.item(
                name: OWSLocalizedString("NOTIFICATION_PROFILE_SCHEDULE_START", comment: "Row for the schedule start time."),
                accessoryText: Self.format(hhmm: scheduleStartTime),
                actionBlock: { [weak self] in
                    self?.presentTimePicker(current: self?.scheduleStartTime ?? 0) { self?.scheduleStartTime = $0; self?.updateTableContents() }
                },
            ))
            scheduleSection.add(.item(
                name: OWSLocalizedString("NOTIFICATION_PROFILE_SCHEDULE_END", comment: "Row for the schedule end time."),
                accessoryText: Self.format(hhmm: scheduleEndTime),
                actionBlock: { [weak self] in
                    self?.presentTimePicker(current: self?.scheduleEndTime ?? 0) { self?.scheduleEndTime = $0; self?.updateTableContents() }
                },
            ))
            for (dayName, dayBit) in Self.weekdays {
                scheduleSection.add(.switch(
                    withText: dayName,
                    isOn: { [weak self] in self?.scheduleDays.contains(dayBit) ?? false },
                    actionBlock: { [weak self] toggle in
                        guard let self else { return }
                        if toggle.isOn { self.scheduleDays.insert(dayBit) } else { self.scheduleDays.remove(dayBit) }
                    },
                ))
            }
        }
        contents.add(scheduleSection)

        // Manual activation + delete (edit mode only).
        if case .edit = mode, let profileId {
            let activeSection = OWSTableSection()
            activeSection.add(.switch(
                withText: OWSLocalizedString("NOTIFICATION_PROFILE_ACTIVE_NOW", comment: "Toggle to manually turn the profile on now."),
                isOn: { [weak self] in self?.isManuallyOn(profileId) ?? false },
                actionBlock: { [weak self] toggle in self?.setManuallyOn(toggle.isOn, profileId: profileId) },
            ))
            contents.add(activeSection)

            let deleteSection = OWSTableSection()
            deleteSection.add(.item(
                name: OWSLocalizedString("NOTIFICATION_PROFILE_DELETE", comment: "Row to delete a notification profile."),
                textColor: .ows_accentRed,
                actionBlock: { [weak self] in self?.confirmDelete() },
            ))
            contents.add(deleteSection)
        }

        setContents(contents)
    }

    // MARK: - Pickers

    private func presentEmojiPicker() {
        let picker = EmojiPickerSheet(message: nil, allowReactionConfiguration: false) { [weak self] emoji in
            self?.emoji = emoji?.rawValue
            self?.updateTableContents()
        }
        present(picker, animated: true)
    }

    private func presentColorPicker() {
        let actionSheet = ActionSheetController(title: OWSLocalizedString("NOTIFICATION_PROFILE_COLOR", comment: "Row to choose a notification profile color."))
        for preset in Self.presetColors {
            actionSheet.addAction(ActionSheetAction(title: preset.name) { [weak self] _ in
                self?.color = preset.value
                self?.updateTableContents()
            })
        }
        actionSheet.addAction(OWSActionSheets.cancelAction)
        presentActionSheet(actionSheet)
    }

    private func presentMemberPicker() {
        let vc = NotificationProfileMembersViewController()
        vc.onAddRecipient = { [weak self] rowId in
            guard let self else { return }
            if !self.recipientRowIds.contains(rowId) { self.recipientRowIds.append(rowId) }
            self.updateTableContents()
        }
        vc.onAddGroup = { [weak self] groupId in
            guard let self else { return }
            if !self.groupIds.contains(groupId) { self.groupIds.append(groupId) }
            self.updateTableContents()
        }
        navigationController?.pushViewController(vc, animated: true)
    }

    private func presentTimePicker(current: Int, completion: @escaping (Int) -> Void) {
        let picker = TimePickerViewController(hhmm: current, completion: completion)
        present(OWSNavigationController(rootViewController: picker), animated: true)
    }

    /// Builds a row for an allowed member: avatar + name, with an explicit
    /// trailing remove control. Removal only happens via the trailing button,
    /// not by tapping the row body, so removal is never accidental.
    private func allowedMemberItem(
        avatarDataSource: ConversationAvatarDataSource?,
        name: String,
        removeAccessibilityName: String,
        onRemove: @escaping () -> Void,
    ) -> OWSTableItem {
        return OWSTableItem(customCellBlock: {
            let cell = OWSTableItem.newCell()
            cell.selectionStyle = .none

            let avatarView = ConversationAvatarView(sizeClass: .thirtySix, localUserDisplayMode: .asUser)
            if let avatarDataSource {
                avatarView.updateWithSneakyTransactionIfNecessary { config in
                    config.dataSource = avatarDataSource
                }
            }

            let nameLabel = UILabel()
            nameLabel.text = name
            nameLabel.font = .dynamicTypeBody
            nameLabel.textColor = Theme.primaryTextColor
            nameLabel.lineBreakMode = .byTruncatingTail
            nameLabel.setContentHuggingHorizontalLow()
            nameLabel.setCompressionResistanceHorizontalLow()

            let removeButton = OWSButton { onRemove() }
            removeButton.setImage(Theme.iconImage(.groupMemberRemoveFromGroup), for: .normal)
            removeButton.tintColor = .ows_accentRed
            removeButton.dimsWhenHighlighted = true
            removeButton.autoSetDimensions(to: .square(24))
            removeButton.setContentHuggingHorizontalHigh()
            removeButton.setCompressionResistanceHorizontalHigh()
            removeButton.accessibilityLabel = String(
                format: OWSLocalizedString(
                    "NOTIFICATION_PROFILE_REMOVE_MEMBER_ACCESSIBILITY",
                    comment: "Accessibility label for the button that removes a person or group from a notification profile's allowed list. Embeds {{ the name of the person or group }}.",
                ),
                removeAccessibilityName,
            )

            let stack = UIStackView(arrangedSubviews: [avatarView, nameLabel, removeButton])
            stack.axis = .horizontal
            stack.alignment = .center
            stack.spacing = ContactCellView.avatarTextHSpacing
            cell.contentView.addSubview(stack)
            stack.autoPinEdgesToSuperviewMargins()
            return cell
        }, actionBlock: nil)
    }

    private func removeRecipient(_ rowId: Int64) {
        recipientRowIds.removeAll { $0 == rowId }
        updateTableContents()
    }

    private func removeGroup(_ groupId: Data) {
        groupIds.removeAll { $0 == groupId }
        updateTableContents()
    }

    // MARK: - Manual override

    private func isManuallyOn(_ profileId: Data) -> Bool {
        SSKEnvironment.shared.databaseStorageRef.read { tx in
            if case let .enabled(pid, until) = manager.manualOverride(tx: tx), pid == profileId {
                if let until { return Date().ows_millisecondsSince1970 < until }
                return true
            }
            return false
        }
    }

    private func setManuallyOn(_ on: Bool, profileId: Data) {
        SSKEnvironment.shared.databaseStorageRef.write { tx in
            manager.setManualOverride(on ? .enabled(profileId: profileId, enabledUntilMs: nil) : .none, tx: tx)
        }
        updateTableContents()
    }

    // MARK: - Save / delete

    private func save() {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            OWSActionSheets.showErrorAlert(message: OWSLocalizedString(
                "NOTIFICATION_PROFILE_NAME_REQUIRED",
                comment: "Error shown when saving a notification profile without a name.",
            ))
            return
        }
        SSKEnvironment.shared.databaseStorageRef.write { tx in
            let rowId: Int64
            switch mode {
            case .create:
                rowId = manager.createProfile(name: name, emoji: emoji, color: color, allowAllCalls: allowAllCalls, allowAllMentions: allowAllMentions, tx: tx).id
            case .edit(let r):
                rowId = r
                if var rec = manager.fetchProfile(rowId: r, tx: tx) {
                    rec.name = name
                    rec.emoji = emoji
                    rec.color = color
                    rec.allowAllCalls = allowAllCalls
                    rec.allowAllMentions = allowAllMentions
                    manager.updateProfile(rec, tx: tx)
                }
            }
            manager.setSchedule(profileRowId: rowId, enabled: scheduleEnabled, startTime: scheduleStartTime, endTime: scheduleEndTime, days: scheduleDays, tx: tx)
            manager.setAllowedMembers(profileRowId: rowId, recipientRowIds: recipientRowIds, groupIds: groupIds, tx: tx)
        }
        navigationController?.popViewController(animated: true)
    }

    private func confirmDelete() {
        guard case .edit(let rowId) = mode else { return }
        let sheet = ActionSheetController(title: OWSLocalizedString("NOTIFICATION_PROFILE_DELETE_CONFIRM", comment: "Confirmation prompt for deleting a notification profile."))
        sheet.addAction(ActionSheetAction(
            title: OWSLocalizedString("NOTIFICATION_PROFILE_DELETE", comment: "Row to delete a notification profile."),
            style: .destructive,
        ) { [weak self] _ in
            SSKEnvironment.shared.databaseStorageRef.write { tx in
                guard let record = self?.manager.fetchProfile(rowId: rowId, tx: tx) else { return }
                self?.manager.deleteProfile(record, tx: tx)
            }
            self?.navigationController?.popViewController(animated: true)
        })
        sheet.addAction(OWSActionSheets.cancelAction)
        presentActionSheet(sheet)
    }

    // MARK: - Helpers

    private static let weekdays: [(String, NotificationProfileDays)] = [
        (OWSLocalizedString("WEEKDAY_MONDAY", comment: "Monday"), .monday),
        (OWSLocalizedString("WEEKDAY_TUESDAY", comment: "Tuesday"), .tuesday),
        (OWSLocalizedString("WEEKDAY_WEDNESDAY", comment: "Wednesday"), .wednesday),
        (OWSLocalizedString("WEEKDAY_THURSDAY", comment: "Thursday"), .thursday),
        (OWSLocalizedString("WEEKDAY_FRIDAY", comment: "Friday"), .friday),
        (OWSLocalizedString("WEEKDAY_SATURDAY", comment: "Saturday"), .saturday),
        (OWSLocalizedString("WEEKDAY_SUNDAY", comment: "Sunday"), .sunday),
    ]

    private static func format(hhmm: Int) -> String {
        String(format: "%02d:%02d", hhmm / 100, hhmm % 100)
    }
}

extension NotificationProfileViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return false
    }
}

// MARK: - Time picker

private class TimePickerViewController: OWSViewController {
    private let picker = UIDatePicker()
    private let completion: (Int) -> Void

    init(hhmm: Int, completion: @escaping (Int) -> Void) {
        self.completion = completion
        super.init()
        picker.datePickerMode = .time
        picker.preferredDatePickerStyle = .wheels
        var comps = DateComponents()
        comps.hour = hhmm / 100
        comps.minute = hhmm % 100
        if let date = Calendar.current.date(from: comps) {
            picker.date = date
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.backgroundColor
        view.addSubview(picker)
        picker.autoCenterInSuperview()
        navigationItem.leftBarButtonItem = .cancelButton { [weak self] in self?.dismiss(animated: true) }
        navigationItem.rightBarButtonItem = .doneButton { [weak self] in
            guard let self else { return }
            let comps = Calendar.current.dateComponents([.hour, .minute], from: self.picker.date)
            self.completion((comps.hour ?? 0) * 100 + (comps.minute ?? 0))
            self.dismiss(animated: true)
        }
    }
}
