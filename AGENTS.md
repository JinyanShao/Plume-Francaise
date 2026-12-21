# Plume Française — Project Agent Rules

## 1. Strict Desktop Non-Interference Rule (Mandatory)
- **Never** interfere with the user's active desktop, mouse, keyboard, or applications without **explicit user authorization**.
- Specifically, without explicit user permission in the current turn/task, agents **must NOT**:
  - Inject synthetic keyboard or mouse events (`CGEventPost`, `osascript` `keystroke` / `click`, etc.).
  - Switch the active macOS input source (`TISSelectInputSource`, `TISDeselectInputSource`).
  - Launch, focus, or switch GUI applications/windows (`open -a`, `NSRunningApplication.activate`, Apple Events to Mail/Chrome/WhatsApp/VS Code/TextEdit).
  - Capture screenshots (`screencapture`) of the user's workspace.
- Default all automated verification to **headless / background** checks: `bash unit-tests.sh`, standalone CLI probes in `/tmp/`, HTTP API tests against `localhost`, and static/code audits.
- When foreground GUI testing is required, prepare and list the exact pending test cases first, and wait for the user's explicit authorization before running them in a single concentrated batch.

## 2. Preserved Product Constraints
- **Pure French menu bar**: All menu bar items in `src/InputApplicationDelegate.m` must remain in French.
- **First-activation hint card**: Keep the floating first-activation quick-tips panel in `src/InputController.mm`.
- **Default keyboard layout**: Default `keyboardLayout` to `"system"` (`Clavier du système`), while always preserving any layout explicitly chosen by the user.

## 3. Build & Verification Commands
- Build universal `.app` bundle: `bash build.sh`
- Run headless unit tests: `bash unit-tests.sh`
- Never report a build or test as passing unless run after the final edit with zero failures.
