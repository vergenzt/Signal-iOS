//
// Copyright 2026 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import SignalServiceKit
import SignalUI

/// Lists the user's Notification Profiles, indicates which (if any) is active,
/// and offers creation. Tapping a profile pushes the create/edit form.
class NotificationProfilesListViewController: OWSTableViewController2 {

    private var profiles: [NotificationProfileRecord] = []
    private var activeProfileId: Data?

    private var manager: NotificationProfileManager { DependenciesBridge.shared.notificationProfileManager }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = OWSLocalizedString(
            "NOTIFICATION_PROFILES_TITLE",
            comment: "Title for the notification profiles list screen.",
        )
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private func reload() {
        SSKEnvironment.shared.databaseStorageRef.read { tx in
            profiles = manager.allProfiles(tx: tx).sorted { $0.createdAtMs < $1.createdAtMs }
            activeProfileId = manager.activeProfile(tx: tx)?.profileId
        }
        updateTableContents()
    }

    private func updateTableContents() {
        let contents = OWSTableContents()

        if !profiles.isEmpty {
            let section = OWSTableSection()
            section.headerTitle = OWSLocalizedString(
                "NOTIFICATION_PROFILES_SECTION_HEADER",
                comment: "Header for the list of notification profiles.",
            )
            for profile in profiles {
                let isActive = (profile.profileId == activeProfileId)
                let displayName = [profile.emoji, profile.name]
                    .compactMap { $0?.nilIfEmpty }
                    .joined(separator: "  ")
                section.add(.disclosureItem(
                    withText: displayName.nilIfEmpty ?? profile.name,
                    accessoryText: isActive ? OWSLocalizedString(
                        "NOTIFICATION_PROFILES_ACTIVE_BADGE",
                        comment: "Badge text indicating a notification profile is currently active.",
                    ) : nil,
                    actionBlock: { [weak self] in
                        guard let self else { return }
                        let vc = NotificationProfileViewController(mode: .edit(profileRowId: profile.id))
                        self.navigationController?.pushViewController(vc, animated: true)
                    },
                ))
            }
            contents.add(section)
        }

        let addSection = OWSTableSection()
        addSection.add(.disclosureItem(
            withText: OWSLocalizedString(
                "NOTIFICATION_PROFILES_CREATE",
                comment: "Row that creates a new notification profile.",
            ),
            actionBlock: { [weak self] in
                guard let self else { return }
                let vc = NotificationProfileViewController(mode: .create)
                self.navigationController?.pushViewController(vc, animated: true)
            },
        ))
        contents.add(addSection)

        setContents(contents)
    }
}
