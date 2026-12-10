/// The endpoint a fresh install starts with: none.
///
/// Deliberately empty — a personal server's address is the user's to
/// enter once in Settings, never a value compiled into the app. The
/// sync dialog shows the expected format as a hint instead. (The
/// constant stays so the dialog has one named place for the starting
/// value if a future build ever ships a public default.)
const kDefaultLibrarySyncEndpoint = '';
