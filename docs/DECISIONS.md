# docs/DECISIONS.md — Deliberate Product & Architecture Decisions

> **Human Sovereignty Zone — Do not reverse deliberate decisions.**
> Record only finalized product, UX, interaction, and architectural trade-offs here.
> - **AI Constraint**: Always check the relevant section before changing UI, interaction, or architecture. **Never reverse any recorded choice during refactoring or "cleanup" without explicit user instruction.**
> - When recording a decision, capture both **what was chosen** and **which alternatives were explicitly rejected and why**.

## Architecture & Scope Boundaries

<!-- Example entry:
- **Decision title (YYYY-MM-DD)**: Chosen approach and rationale. **Rejected**: Option A (reason), Option B (reason).
-->

- **No QoS raise code in the launcher (2026-12-29)**: Under same-user CPU storms (e.g. terminal-context audit workers), the ALAS tree already runs at `USER_INTERACTIVE` (0x21) — the top darwin band — via LaunchServices birth inheritance; no raise mechanism exists above it on darwin 27 (self-raise to 0x20/0x10 returns EINVAL, `posix_spawnattr` QoS API is dead, `taskpolicy` only lowers; see `docs/FACTS.md` 2026-12-29). Zero code was added. **Rejected**: Swift `posix_spawnattr_set_qos_class_np` at `ProcessGroupSpawner` (API returns EINVAL on darwin 27), ctypes `pthread_set_qos_class_self_np` raise at bridge/engine entry (already at 0x21; 0x20/0x10 unreachable), default-switching OCR backend to ANE (no meaningful CPU saving at ~4 ms/call parity; stays opt-in via Settings). QoS cannot arbitrate between ALAS and same-band storm load; the only lever there — clamping the other side to UTILITY — is out of scope by explicit user constraint.
