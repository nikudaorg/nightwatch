# NightWatch

A macOS app that hides application windows during a nightly schedule and gives selected apps a daily time allowance. It does not terminate processes.

Requires macOS 14+ and Xcode command-line tools:

```sh
scripts/build.sh
```

Use the generated installer in `dist/`, grant Accessibility access, and enable the schedule. The included 01:00–07:00 schedule and app lists are examples; edit `Sources/NightWatchCore/Policy.swift` before building. Usage state stays local. Builds are ad hoc signed, not notarized.
