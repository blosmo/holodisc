# Security Policy

## Supported Versions

Security fixes are applied to the latest release on the default branch.

| Version | Supported |
| --- | --- |
| 2.x (latest) | Yes |
| < 2.0 | No |

## Reporting a Vulnerability

Please do **not** open public GitHub issues for security vulnerabilities.

1. Use **GitHub Security Advisories** ("Report a vulnerability" in the repository's **Security** tab) to submit a private report.
2. Include reproduction steps, affected macOS / Swift versions, and potential impact.
3. You can expect an acknowledgment within 72 hours and a coordinated remediation plan before public disclosure.

## Security & Privacy Architecture

HoloDisc is designed to work **100% offline** by default for designing, previewing, exporting `.iso` images, exporting Zoetrope decals, and burning BD-R discs.

### Why HoloDisc Is Unsandboxed
- Direct optical burning uses Apple's `IOKit` `SCSITask` MMC-5 interface (`Sources/CSCSIBurner`), which macOS App Sandbox blocks.
- HoloDisc only opens optical MMC-5 burner devices explicitly selected by the user and defaults to a safe in-memory **Virtual Dry-Run** drive when no physical burner is attached.

### Hardware Burn Safety Invariants
- Never initiates a physical write without explicit user confirmation in the Burn sheet.
- In headless MCP mode (`holodisc-mcp`), `burn_disc` defaults to `dry_run: true` and refuses all physical BD-R writes unless the server process is explicitly launched with `--allow-physical-burn` **and** the caller passes both `dry_run: false` and `confirm_physical_burn: true`.
- In `--read-only` mode, `holodisc-mcp` disables all mutating tools and blocks disk writes (including `render_preview` `save_dir`). All MCP write targets reject sensitive credential/system paths, symlinks, and silent overwrites.
- Verifies blank single-layer 25 GB BD-R media starting at LBA 0 with zero spare areas before writing.
- Enforces single-owner drive locking so concurrent probes cannot interrupt an active burn.

### Credentials, Optional Feedback & AI Integrations
- **No Keychain ACL popups or proprietary vaults:** Optional API keys (Gemini, Vercel AI Gateway, Meshy) and optional OpenAI OAuth tokens are read from standard environment variables or stored locally in `~/Library/Application Support/HoloDisc/credentials.json` with strict owner-only `0600` file permissions inside a `0700` directory and excluded from Time Machine and cloud backups (`isExcludedFromBackup = true`).
- **Redirect & TLS protection:** API clients and Google Fonts downloads use ephemeral `URLSession` instances that block or host-pin HTTP redirects so credentials are never forwarded cross-origin, and enforce HTTPS-only remote downloads.
- **Optional Send Feedback:** Official release builds include an optional in-app **Send Feedback** form that submits user-authored text (plus optional email, screenshot, or voice memo) to `https://accounts.cosmoscharf.com/api/feedback` over an ephemeral no-redirect `URLSession` with an owner-only `0600` offline retry outbox; standalone open-source builds route **Send Feedback** directly to GitHub Issues with zero external feedback dependencies or microphone permissions.
- **Zero subscription token access & read-only CLI sandboxing:** Local agent integrations (Antigravity, Codex, Claude) invoke each provider's official CLI headlessly in read-only / sandboxed mode with HoloDisc API-key environment variables stripped; HoloDisc never reads, copies, or stores CLI OAuth tokens.
- **On-device depth by default:** Photo-to-depth estimation defaults to on-device Apache-2.0 Depth Anything V2 Core ML weights pinned to an immutable Hugging Face commit and verified against expected byte sizes before installation; cloud depth estimation is strictly opt-in.
- **Isolated testing:** Set `HOLODISC_SUPPORT_DIR=/path/to/scratch` to isolate all state, caches, and credentials (used automatically by `./script/e2e.sh`).
- **Automated hygiene gate:** `./script/e2e.sh` checks every build to ensure zero private secret managers, hardcoded credentials, or Keychain ACL APIs enter the source tree.

### Release Integrity
- Official releases ship with `SHA256SUMS.txt`. Verify downloads with `shasum -a 256 --check SHA256SUMS.txt` before launching.
