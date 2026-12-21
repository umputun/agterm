---
worth: yes
where: agterm/Views/PhonesSettingsView.swift:PhonesSettingsView
added: 2026-12-21
---
# Phones tab keeps "No ssh server answers" after Remote Login is turned on

The Phones tab probes for an ssh server only from `.task(id: model.settings.pairingSshd)` and after a
successful pairing. A user who clicks Open Sharing Settings, turns Remote Login on and comes back to the
still-open tab keeps reading "No ssh server answers at 127.0.0.1 port 22.", although Add Phone now
issues a code. Turning Remote Login on changes no saved setting, so nothing reruns the probe.

Fix: rerun `settings.refresh()` when the app becomes active again (`didBecomeActiveNotification`),
at least after Open Sharing Settings was clicked. Found reviewing PR #1316, which fixed the Add Phone
sheet's own message for the same situation.
