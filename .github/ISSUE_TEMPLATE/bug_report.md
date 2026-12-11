---
name: Bug report
about: Report a problem with one of the fixes
title: "[bug] "
labels: bug
assignees: ""
---

<!--
Privacy: do not paste personal data. Remove usernames, home paths, UUIDs,
serial numbers, tokens and IP/MAC addresses from logs.
-->

## Which fix / script are you using?

<!-- e.g. FIX-boot-standby-stremio.md + repara-boot-standby.sh -->

## Environment

- Ubuntu version: <!-- lsb_release -ds -->
- Kernel: <!-- uname -r -->
- Secure Boot: <!-- mokutil --sb-state -->
- Laptop model (optional):
- Stremio / Flatpak version (if relevant): <!-- flatpak info com.stremio.Stremio -->

## Describe the bug

<!-- What happens, and where. -->

## Steps to reproduce

1.
2.
3.

## Expected behavior

<!-- What should happen. -->

## Actual behavior

<!-- What happens instead. -->

## Logs (sanitized)

```text
<!-- journalctl / script output, with personal data removed -->
```

## Checklist

- [ ] I searched existing issues.
- [ ] I removed all personal data (names, paths, UUIDs, serials, tokens, IP/MAC).
- [ ] I included the Ubuntu/kernel/Secure Boot versions.
- [ ] I mentioned which `FIX-*.md` / script I used.
