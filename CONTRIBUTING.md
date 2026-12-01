# Contributing to CoreGuard

CoreGuard is a free and independent open-source project
built in the spirit of Bitcoin.

Contributions are welcome.

## Project principles

- Privacy and self-sovereignty.
- Local-first architecture.
- Read-only Bitcoin Core monitoring.
- No advertising, tracking or telemetry.
- No unnecessary dependencies.
- Native macOS functionality.

## Development

- Use the existing Swift and Xcode project structure.
- Preserve macOS 14 and Apple Silicon compatibility.
- Follow the existing Swift formatting configuration.
- Add regression tests for behavioral changes.
- Keep changes focused and documented.
- Never include credentials or personal information.

## Local validation

Run `./Scripts/build.sh`, `./Tests/run-tests.sh` and `./Tests/run-localization-tests.sh` before submitting changes. Live Tor integration is optional and requires a compatible local environment.

## Pull requests

Explain the purpose of the change, its implementation
and the tests performed.

Contributions must be compatible with the MIT License.
Existing third-party notices must be preserved.
