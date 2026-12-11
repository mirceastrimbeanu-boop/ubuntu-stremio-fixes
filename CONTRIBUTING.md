# Contributing

Thanks for helping improve these fixes! This repository collects tested fixes for
Ubuntu 24.04 with Secure Boot, plus Stremio (Flatpak) fixes.

## Privacy rule (mandatory)

**Never include personal data** in issues, pull requests, docs or scripts:

- real name, username, absolute home path (`/home/<user>`), hostname;
- email addresses, API keys / tokens / passwords;
- disk or partition UUIDs, serial numbers, `machine-id`, EFI boot IDs;
- IP / MAC addresses, phone numbers, or any unique device identifier.

Use placeholders (`<ROOT_UUID>`, `<ESP>`, `<hash>`, `<user>`) and `$HOME` / `~`.
Real values must be detected at runtime (`findmnt -no UUID /`, etc.).

Before opening a PR, run:

```bash
grep -rniE '/home/[a-z]|nvme[0-9]|Boot000|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|@[a-z0-9.-]+\.[a-z]{2,}|authKey|Bearer ' \
  --include='*.md' --include='*.sh' .
```

## Reporting a bug

Open an issue and fill in the **Bug report** template. Please include:

- Ubuntu version and kernel (`lsb_release -ds`, `uname -r`);
- Secure Boot state (`mokutil --sb-state`);
- Stremio / Flatpak version, if relevant (`flatpak info com.stremio.Stremio`);
- laptop model (optional);
- which `FIX-*.md` / script you used;
- exact steps to reproduce, expected vs. actual;
- relevant logs, **sanitized** (remove usernames, UUIDs, serials, tokens).

## Contributing a fix

1. Fork the repo and create a branch.
2. Keep the companion scripts **idempotent**, with:
   - a backup before any change;
   - a quick-path that does nothing if already applied;
   - fail-safe behavior (refuse unknown layouts rather than corrupting files);
   - `set -euo pipefail`.
3. Run `bash -n script.sh` and, if available, `shellcheck script.sh`.
4. Update the documentation. Ideally provide both Romanian (`FIX-*.md`) and English
   (`FIX-*.en.md`) versions.
5. Open a pull request describing what was tested and on which hardware/versions.

## Script conventions

- Target Ubuntu 24.04 with Secure Boot; never run unsigned `grub-install`.
- Detect machine-specific values at runtime; never hardcode UUIDs/serials.
- Write only what is needed, with absolute paths, and restore on revert.
- Prefer `systemctl` / `udevadm` over ad-hoc loops, and keep everything persistent.
- Document revert steps for every change.

## License

By contributing, you agree that your contributions are licensed under the MIT License
(see [LICENSE](LICENSE)).
