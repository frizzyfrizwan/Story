# Folio 1.0.2 listing candidate

For review. Nothing in this folder is uploaded: the App Store workflow reads
`fastlane/metadata` and `fastlane/screenshots` only.

- `en-US/`, `zh-Hans/`: name, subtitle, keywords, promotional text, description, release notes.
  The Chinese text and interface are waiting for a fluent reviewer.
- `purchases.md`: purchase names and descriptions. Product IDs and prices don't change.
- `support.md`: draft questions for the support page.
- Check the limits: `python3 fastlane/candidates/check.py fastlane/candidates/1.0.2`

## Images

Every image is a real screen of the app with one made-up application in it.

```
TEST_RUNNER_FOLIO_STORE_IMAGES=en xcodebuild test -project Folio.xcodeproj -scheme Folio \
  -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:FolioUITests/StoreImageTests \
  -resultBundlePath shots.xcresult
xcrun xcresulttool export attachments --path shots.xcresult --output-path shots
swift fastlane/candidates/compose.swift shots out en iPhone light
```

Use `zh` for Chinese and `en-dark` or `zh-dark` for dark captures. The iPad crops
are set for the 13-inch size.

## Recordings

Two tests walk through a form at a pace that can be watched. They print when
the walk starts and ends, and the film is cut there:

```
xcrun simctl io booted recordVideo --codec h264 --force raw.mov &
TEST_RUNNER_FOLIO_STORE_IMAGES=en-movie xcodebuild test -project Folio.xcodeproj -scheme Folio \
  -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:FolioUITests/StoreImageTests/testMovieForm
kill -INT %1
swift fastlane/candidates/movie.swift raw.mov form.mp4 <start> <end> iPhone
```
