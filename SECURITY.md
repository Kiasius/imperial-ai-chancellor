# Security Policy

## Scope & Design Guarantees

Imperial AI Chancellor is a local macOS window-orchestration utility. By design:

- It uses only sanctioned macOS APIs (`NSWorkspace`, `AXUIElement`, `CGWindowList`, Carbon `RegisterEventHotKey`, `SMAppService`, `Security.framework`) and official local vendor CLIs (`codex` and `agy` bundled in their apps, and the separately installed Claude Code `claude`).
- Before executing a bundled vendor CLI, it verifies both symlink-resolved containment inside the `.app` bundle and the bundle's macOS code signature / Apple Developer Team ID (`OpenAI` for Codex, `Google` for Gemini). The standalone Claude Code CLI is resolved through its symlink, strictly verified as a Mach-O signed by Anthropic's Team ID, and that resolved path is what runs. It runs with a minimal environment from an empty private folder, with `--setting-sources project`, `--strict-mcp-config` and `--no-session-persistence`, so user hooks, plugins and MCP servers do not start and nothing is added to session history. Auto-sync pauses if the CLI ever stops answering `/usage` as a local command.
- It does **not** inject code into or modify third-party `.app` bundles.
- It does **not** read, decrypt, or transmit browser cookies, Keychain items, or chat transcripts.
- **Network behavior**: Imperial AI Chancellor itself sends no telemetry and has no backend server. When quota sync is active, the official vendor CLIs (`codex`, `agy`, `claude`) contact their respective vendor services using the user's own already-signed-in local session; optional WebView tabs load only the user-configured URLs and only open external links on explicit user clicks for `http`/`https` URLs.
- **Accessibility scope**: Used to position/resize managed AI windows beneath the tab bar and, optionally when Claude Desktop is frontmost, to inspect short UI labels (`<= 56` chars) while skipping editable text fields (`AXTextArea`/`AXTextField`) to detect Claude's `Settings -> Usage` view. Scanned labels remain strictly in memory and are never logged, saved to disk, or sent over the network.

## Supported Versions

Only the latest tagged release on `main` receives security and compatibility updates.

## Reporting a Vulnerability

If you discover a security issue (for example, command injection, unsafe file handling, or unintended data exposure):

1. Please **do not** open a public issue with exploit details.
2. Use GitHub's private vulnerability reporting via the **Security -> Advisories -> Report a vulnerability** tab in this repository.
3. Include macOS version, steps to reproduce, and expected impact.

We will acknowledge reports promptly and coordinate a fix before public disclosure.
