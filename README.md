# OSD365 Installer Orchestrator: setup scripts

The five scripts your organisation's Azure and Entra administrators run in
Azure Cloud Shell to set up OSD365 Installer Orchestrator, in your own
tenant and subscription, under your own names.

**Start from the documentation, not from here:**
https://osd365.com/installer-orchestrator-documentation/

Each part's page gives one line to paste into Cloud Shell. That line
downloads the script from this repository at a fixed version, checks its
SHA-256 fingerprint, and runs it only if the fingerprint matches, in
memory, without saving it. Later runs (part 4 after identity validation,
part 5 with -RequireSigning) have checked lines of their own.

| Script | Part |
| --- | --- |
| `1-Organisation.ps1` | The app's sign-in and the packagers group (Microsoft Entra ID) |
| `2-Storage.ps1` | Package storage (Azure Storage) |
| `3-Foundry.ps1` | The AI (Microsoft Foundry) |
| `4-Signing.ps1` | Azure Artifact Signing (optional) |
| `5-Connect-Packagers.ps1` | Checks every part and writes the connection file |

The Intune and Group Policy template (ADMX and ADML) is in `policy/`: import
it in Intune under Devices, Configuration, Import ADMX.

Every script shows its plan and changes nothing until you type Y; add
`-WhatIf` to see the plan only. Fingerprints are in `SHA256SUMS`.

This repository holds only the setup scripts. Changes are made by OSD365
and published here as new versions; earlier versions stay available.
