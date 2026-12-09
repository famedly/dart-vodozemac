# Dart Vodozemac bindings

This library provides bindings to Olm and Megolm libraries from Dart. Currently only vodozemac is implemented as a
backend. Both web and native are supported. You need to provide the path to the built rust library yourself.

### Contribution guide

1. Make necessary changes in `rust/src/bindings.rs`
2. Then run `flutter_rust_bridge_codegen generate` to generate the rust bindings
3. Now use those code generated in `dart/lib/generated/` to write/modify documented wrapper code in `dart/lib/api.dart`
4. Then, cd into `dart` directory and run `dart run import_sorter:main` to sort imports
5. Nothing to commit for the native binaries: releases build them in CI
   (`.github/workflows/build_assets.yml`, which also runs on pull requests that
   touch `rust/`) and attach them to the GitHub release. To try the SPM
   XCFramework locally, run `./scripts/build_xcframework.sh` (see
   `flutter/README.md`)
6. Run tests locally and then open a PR

### Running tests
```
# To test it locally for your platform (MacOS/Linux/Windows)
./scripts/run_io_tests.sh

# To test it for dart web
./scripts/run_web_tests.sh
```
### Other
dart-vodozemac is licensed under the GNU Affero General Public License v3.0 or later. Famedly GmbH grants an additional permission, the Application Store Exception, for distribution through the Apple App Store: see APP_STORE_EXCEPTION.md.
