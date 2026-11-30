# Security Policy

## Scope & Design Guarantees

Imperial AI Chancellor is a local macOS window-orchestration utility. By design:

- It uses only sanctioned macOS APIs (`NSWorkspace`, `AXUIElement`, `CGWindowList`, Carbon `RegisterEventHotKey`, `SMAppService`) and official bundled local CLIs (`codex`, `agy`).
- It does **not** inject code into or modify third-party `.app` bundles.
- It does **not** read, decrypt, or transmit browser cookies, Keychain items, or chat history.
- It sends **no** telemetry and makes **no** outbound network requests of its own (beyond optional user-configured WebView tabs).

## Supported Versions

Only the latest tagged release on `main` receives security and compatibility updates.

## Reporting a Vulnerability

If you discover a security issue (for example, command injection, unsafe file handling, or unintended data exposure):

1. Please **do not** open a public issue with exploit details.
2. Use GitHub's private vulnerability reporting via the **Security -> Advisories -> Report a vulnerability** tab in this repository.
3. Include macOS version, steps to reproduce, and expected impact.

We will acknowledge reports promptly and coordinate a fix before public disclosure.
