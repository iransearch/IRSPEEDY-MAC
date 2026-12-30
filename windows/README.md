# Windows reference

[IRSPEEDY-WIN 1.4.168](https://github.com/iransearch/IRSPEEDY-WIN/tree/b3957697da441785d1cc7682344f9b635bd226b2)
is pinned as the private Git submodule `windows/IRSPEEDY-WIN`. Run
`git submodule update --init -- windows/IRSPEEDY-WIN` with Windows repository
access for the complete reference checkout. The macOS build does not need
access to Windows, its signing files, its CI credentials or its executable.

| Windows source | macOS implementation |
| --- | --- |
| WebServices, NewServiceController, NewServiceDecryptor | lib/account.dart |
| CountrySubscription, ServerCountryTitle, pool selection | lib/account.dart, lib/catalog.dart |
| AccountSessionMaintenance and UCLogin | lib/main.dart, lib/login.dart, lib/appearance.dart, native/MainFlutterWindow.swift |
| ServerCountryPicker and connection status | lib/views.dart, lib/flags.dart, lib/connected.dart, lib/connection.dart |
| SettingsHub, connection methods, split tunnel, Shield, sharing and password | lib/settings*.dart, lib/maintenance.dart |
| Windows core launch and WPF OS services | core/, native/, lib/core.dart |
| Resources/Irspeedy/Logo, Resources/Irspeedy/Flags/Iso, Fonts/Vazirmatn | branding/ |

Each ISO entry in branding/flags.json is the unmodified base64-encoded PNG
from the pinned Windows revision. Keys are uppercase ISO identifiers. The
flag license in branding/FlagsLicense.txt ships in the Flutter asset bundle.

The service request identifiers are injected only into the Flutter client build.
Binary clients can be inspected. Never put privileged server secrets there.
The Dart port uses the existing Windows client protocol over HTTPS.
See [macOS feature status](../docs/mac-features.fa.md) for routing, sharing,
diagnostics, update verification and remaining device checks.
