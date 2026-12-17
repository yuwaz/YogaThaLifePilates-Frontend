import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Permission key of the tab currently shown by MainPage (`members`,
/// `reservations`, `payments`, `attendances`, `reports`, `settings`), or null
/// before the first frame / outside the main shell. Lets tab pages fetch
/// lazily on first visibility and refresh on revisit instead of at startup.
final activeMainTabProvider = StateProvider<String?>((ref) => null);
