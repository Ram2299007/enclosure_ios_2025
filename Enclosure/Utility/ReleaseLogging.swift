import Foundation

#if !DEBUG
// Release builds: the app's own print() and NSLog() calls do nothing. Many of them print chat
// data (notification text, shared text) and media links, which carry the end-to-end media
// key (#e2e=...); NSLog would also put them in the phone's system log. Same idea as the
// Android ProGuard rule that strips Log.d/v/i. Debug builds keep logging.

func print(_ items: Any..., separator: String = " ", terminator: String = "\n") {}

func NSLog(_ format: String, _ args: CVarArg...) {}
#endif
