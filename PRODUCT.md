# NightWatch

<!-- impeccable:product-schema 1 -->

## Platform
macOS, native desktop utility.

## Users
The owner of this Mac, limiting app use at night while retaining communication, music and terminal access.

## Product Purpose
Enforce a daily local-time 01:00–07:00 schedule by hiding apps without quitting them. Each timed app has an independent 30-minute foreground allowance per night, persisted across restarts.

## Capabilities and Constraints
Unlimited: Ghostty, Spotify, Finder, Hammerspoon, Maps, Messages, Phone, Raycast. Timed: ChatGPT, My Notes, Signal, Telegram Desktop, WhatsApp. All other user apps are hidden at night. Hide timed apps on night entry, but allow reopening while allowance remains. After 07:00, all unlimited night apps and all five timed apps remain available without metering while other apps stay hidden until a manual 15-minute morning task session finishes, or the user skips it in NightWatch. The task page opens in Chrome app mode using the existing/current Chrome profile. Only the configured task window is allowed during morning focus; other Chrome windows are minimized without quitting or closing tabs. The private URL must remain in local configuration outside Git and application bundles. The deadline persists across restarts. Warn at 15, 10, 5, 1 minute remaining and 60, 30, 15, 5 minutes before 01:00.

No Hammerspoon or FocusMe dependency. No quitting other apps, administrator service, input interception, or permanent fullscreen lock. Normal app closing must leave enforcement running. Console removal remains possible. User confirmed native macOS menu-bar UI, a compact timer in the menu bar, and prominent temporary reminders.

## Stack
Implementation choice: Swift, AppKit and SwiftUI; no external dependencies. Minimum macOS 14.

## Safety
Fail open globally when state cannot be saved or window inventory cannot be read. If one app cannot be hidden, fail open for that target, show its name, and retry after 30 seconds or by an explicit button while keeping other restrictions active. Confirm suppression from app/window observations; a fullscreen flag alone is not visibility. Preserve system UI, Finder and Ghostty as recovery routes. Do not enable enforcement until the user enables it in onboarding.

Release builds use one private local code-signing identity, scoped user-domain code-signing trust, and a certificate-bound requirement. Secrets stay outside Git.
