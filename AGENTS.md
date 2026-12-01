# Main Hub updates

- Classify each released change and update `CFBundleShortVersionString` in
  `Info.plist` before building. Fixes and polish use a patch bump, compatible
  new functionality uses a minor bump, and breaking releases use a major
  bump. Packaging and repeat test builds keep the release version.
- Use the existing Main Hub Check app for desktop UI verification. Refresh
  it in place with `bash build-check.sh`. The packaging script assigns build
  numbers to Main Hub Check and Main Hub from their shared local counter.
- Record the change, release version, source status, and verified installed
  build in the sibling experiments checkout's
  `docs/engineering/main-hub-versions.md`. Publish the ledger on `main`.
