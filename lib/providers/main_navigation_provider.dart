import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Permission key of the tab currently shown by MainPage (`members`,
/// `reservations`, `payments`, `attendances`, `reports`, `settings`), or null
/// before the first frame / outside the main shell. Lets tab pages fetch
/// lazily on first visibility and refresh on revisit instead of at startup.
final activeMainTabProvider = StateProvider<String?>((ref) => null);

/// Setup requirement key (`salons`, `equipment`, `memberTypes`,
/// `paymentMethods`, `lessonPackages`, `teachingUsers`) of the Settings
/// section currently shown, or null for non-resource sections. Published by
/// SettingsPage so the guided tour can skip "open this section" when the
/// user is already there.
final settingsActiveSectionProvider = StateProvider<String?>((ref) => null);
