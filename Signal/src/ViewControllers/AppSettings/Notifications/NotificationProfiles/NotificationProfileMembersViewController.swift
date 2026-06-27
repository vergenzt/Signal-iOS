//
// Copyright 2026 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import SignalServiceKit
import SignalUI

/// Recipient/group picker for adding allowed members to a Notification Profile.
/// Tapping a contact or group reports it back via the `onAdd*` closures and pops.
class NotificationProfileMembersViewController: RecipientPickerContainerViewController {

    var onAddRecipient: ((Int64) -> Void)?
    var onAddGroup: ((Data) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = OWSLocalizedString(
            "NOTIFICATION_PROFILE_ADD_MEMBERS",
            comment: "Row to add allowed people or groups.",
        )
        recipientPicker.selectionMode = .default
        recipientPicker.groupsToShow = .allGroupsWhenSearching
        recipientPicker.delegate = self
        addRecipientPicker()
    }
}

extension NotificationProfileMembersViewController: RecipientPickerDelegate, UsernameLinkScanDelegate {

    func recipientPicker(
        _ recipientPickerViewController: RecipientPickerViewController,
        selectionStyleForRecipient recipient: PickedRecipient,
        transaction: DBReadTransaction,
    ) -> UITableViewCell.SelectionStyle {
        return .default
    }

    func recipientPicker(
        _ recipientPickerViewController: RecipientPickerViewController,
        didSelectRecipient recipient: PickedRecipient,
    ) {
        switch recipient.identifier {
        case .address(let address):
            let rowId = SSKEnvironment.shared.databaseStorageRef.read { tx in
                DependenciesBridge.shared.recipientDatabaseTable.fetchRecipient(address: address, tx: tx)?.id
            }
            guard let rowId else {
                OWSActionSheets.showErrorAlert(message: OWSLocalizedString(
                    "NOTIFICATION_PROFILE_ADD_MEMBER_FAILED",
                    comment: "Error shown when a selected person cannot be added to a notification profile.",
                ))
                return
            }
            onAddRecipient?(rowId)
            navigationController?.popViewController(animated: true)
        case .group(let thread):
            onAddGroup?(thread.groupId)
            navigationController?.popViewController(animated: true)
        }
    }
}
