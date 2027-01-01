# Drittkomponenten & Lizenzen

Dieses Repository enthält **nur** den Installer, das Mock-Harness, die UI-Prüfskripte
und die Doku. Es bündelt keine Upstream-Binaries. Der Installer lädt das offizielle
Concat-Linux-Release von GitHub (SHA-256-geprüft) und installiert im Container
Debian-13-Pakete.

## Laufzeit im Container

| Komponente | Version | Lizenz | Quelle |
|---|---|---|---|
| Concat (Linux-Release, `.deb`, Rust/Slint + FFmpeg) | v0.2.15 (bzw. `latest`) | AGPL-3.0-or-later, © Jareer Abdullah (Alternativen: Free/Commercial Licence, siehe `LICENSING.md` im Upstream-Repo) | https://github.com/jub0t/Concat |
| FFmpeg (im Concat-Release mitgeliefert, BtbN `lgpl-shared`) | 8.x | LGPL-3.0-or-later (u. a. libvpx BSD-3-Clause, SVT-AV1 BSD-3-Clause-Clear, Opus BSD-3-Clause, dav1d BSD-2-Clause, libaom BSD-2-Clause, OpenH264 BSD-2-Clause, Kvazaar BSD-3-Clause) | https://ffmpeg.org/download.html, https://github.com/BtbN/FFmpeg-Builds |
| Slint (GUI-Framework im Concat-Release) | im Release enthalten | GPL-3.0 (Option) / kommerzielle Lizenz der Slint-Macher | https://slint.dev |
| whisper.cpp / ggml, Silero VAD v6.2.0, DeepFilterNet 3 (ONNX), Beat This! (ONNX) | im Release enthalten | MIT (Details siehe Upstream-`THIRD_PARTY_NOTICES.md`) | https://github.com/jub0t/Concat/blob/main/THIRD_PARTY_NOTICES.md |
| Modelle auf Abruf (z. B. Whisper-Modelle, Parakeet TDT, Robust Video Matting) | vom Nutzer geladen | MIT / CC-BY-4.0 / GPL-3.0 (Modelle jeweils laut Upstream) | Upstream-`THIRD_PARTY_NOTICES.md` |
| `libgtk-3-0t64`, `libfontconfig1`, `libfreetype6`, `libxkbcommon0`, `libxkbcommon-x11-0`, `libgl1`, `libgl1-mesa-dri`, `mesa-vulkan-drivers`, `libasound2t64` | Debian 13 | LGPL / MIT / Apache / diverse freie Lizenzen | Debian-Paketquelle |
| Xvfb (`xvfb`) | Debian 13 | MIT | Debian-Paketquelle |
| x11vnc | Debian 13 | GPL-2.0-or-later | Debian-Paketquelle |
| noVNC + websockify | Debian 13 | MPL-2.0 (noVNC), Apache-2.0/BSD (websockify) | Debian-Paketquelle |
| openbox | Debian 13 | GPL-2.0-or-later | Debian-Paketquelle |
| x11-utils (`xdpyinfo`) | Debian 13 | MIT/X11 | Debian-Paketquelle |
| dbus-x11 (`dbus-launch`) | Debian 13 | AFL-2.1 / GPL-2.0+ | Debian-Paketquelle |
| fonts-dejavu-core | Debian 13 | Bitstream Vera / DejaVu (frei) | Debian-Paketquelle |
| procps, python3, xauth, ca-certificates, curl | Debian 13 | GPL / PSF / MIT / MPL / curl | Debian-Paketquelle |
| Debian 13 (trixie) Basis-Template | 13.x | diverse freie Lizenzen | Proxmox-Template-Repo |

Die vollständige, tagesaktuelle Drittkomponentenliste des Upstream-Release steht in
[`THIRD_PARTY_NOTICES.md`](https://github.com/jub0t/Concat/blob/main/THIRD_PARTY_NOTICES.md)
von Concat.

## Harness

Das Mock-Harness (`harness/run.sh`) und die UI-Prüfskripte (`harness/ui_check.py`,
`harness/capture_preview.py`) nutzen ausschließlich lokale Werkzeuge (bash, Python 3,
Playwright/Chromium, Pillow) und enthalten keine Upstream-Binaries. Die Mock-Fixture
`.deb` ist eine erfundene Textdatei.

## Installer/Harness dieses Repos

MIT, siehe [LICENSE](LICENSE). Die Skripte nutzen Standardwerkzeuge von Proxmox VE
(`pct`, `pvesm`, `pveam`, `pvesh`, `qm`) und Debian (`curl`, `dpkg`, `sha256sum`).

## Hinweis

Die Lizenzen der im Container installierten Pakete gelten unverändert; die jeweiligen
Copyright-/Lizenzdateien liegen unter `/usr/share/doc/<paket>/copyright` im Container.
Concat selbst steht unter AGPL-3.0-or-later: Wer Concat verändert und Dritten über ein
Netzwerk bereitstellt, muss diesen den Quellcode der veränderten Version unter derselben
Lizenz anbieten. Für den unveränderten Betrieb des offiziellen Releases über diesen
Installer genügt der Verweis auf das Upstream-Repository.
