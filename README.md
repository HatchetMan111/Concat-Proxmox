# 🎬 Concat – Proxmox-Installer

> **Concat ist eine Desktop-App, kein Webserver.** [Concat](https://github.com/jub0t/Concat)
> von [jub0t](https://github.com/jub0t/Concat) (AGPL-3.0-or-later) ist ein nativer
> Videoeditor (Rust/Slint, FFmpeg) mit eingebautem MCP-Server für KI-Agenten.
> Es gibt keinen Web-Port, keine React-UI, kein PWA. Dieser Installer betreibt deshalb die
> **echte Desktop-App im LXC** unter einem virtuellen Bildschirm (Xvfb + openbox) und liefert
> sie per **noVNC im Browser** aus – plus einen Headless-MCP-Wrapper (`concat-mcp`) für
> Agenten im selben Container, ohne Display und ohne GPU.

One-Click-Installer für **Concat** auf Proxmox VE – als unprivilegierter Debian-13-LXC im Stil
der Community-Scripts. Kein Docker, kein Cloud-Konto: Der Container lädt das offizielle
Linux-Release (`.deb`) von GitHub (SHA-256-geprüft), installiert Xvfb + openbox + x11vnc +
noVNC sowie GTK 3 / Mesa / Vulkan und richtet den systemd-Service `concat-gui` ein. Daten
liegen ausschließlich im Container unter `/var/lib/concat/` (`projects/`, `media/`, Modelle,
Einstellungen). Optional wird ein Render-Node unter `/dev/dri` vom Host in den Container
durchgereicht (automatisch, wenn vorhanden) – er steht dem Headless-MCP-Weg zur Verfügung;
die noVNC-GUI selbst läuft unter Xvfb im Software-Renderer (`--software`), weil der
Vulkan-/wgpu-Weg DRI3 braucht (siehe Stolpersteine).

![Vorschaubild der Concat-GUI im Browser](docs/preview.png)

<details>
<summary>Mobile Ansicht (390×844 – noVNC skaliert den Desktop)</summary>

![Mobile Ansicht von Concat im Browser](docs/preview-mobile.png)

</details>

## Installation

Auf dem Proxmox-Host als root:

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Concat-Proxmox/main/install/concat.sh)"
```

Mit Optionen (direkt hinter dem schließenden Anführungszeichen, gern mit `--`):

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Concat-Proxmox/main/install/concat.sh)" -- --id 133 --rootfs 16 --port 8093 --vnc-password 'MeinPass8'
```

Komplett ohne Rückfragen (Defaults + Umgebungsvariablen):

```bash
CTID=133 CPU=4 RAM=4096 DISK=8 PORT=8093 VNC_PASSWORD='MeinPass8' \
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Concat-Proxmox/main/install/concat.sh)" -- --non-interactive
```

Der Installer fragt interaktiv nach Container-ID, CPU, RAM, Disk, optionaler statischer IP,
GPU-Passthrough (`auto`/`none`), Root-Passwort (verdeckt, leer = generieren, mind. 12 Zeichen)
und **VNC-Passwort** (verdeckt, 6–8 Zeichen, leer = generieren). Die Zusammenfassung mit den
Passwörtern wird nur auf das Terminal geschrieben, nicht in die Logdatei.

## Was das Script tut

1. Prüft Host-Architektur (`amd64` → `x86_64`, `arm64` → `aarch64`; Concat-Linux-Releases gibt
   es für beide), Templates (`pveam update`/`available`/`download`, Debian 13 passend zur
   Architektur) und wählt den Storage automatisch: Thin-Pools (`lvmthin`/`zfs`/`btrfs`) zuerst,
   aber nur mit Reserve (mind. 25 % bzw. 5 GB müssen frei bleiben; sonst `dir`/`lvm` mit genug
   Platz; reicht nirgends genug, bricht es **vor** `pct create` ab).
2. Ermittelt die neueste Version von `jub0t/Concat` über die GitHub-API (`/releases/latest`,
   Fallback `v0.2.15`) inklusive **SHA-256-Digest** des Release-Assets
   `Concat-<version>-linux-<arch>.deb` – ohne Prüfsumme wird nichts heruntergeladen.
3. Erkennt ein Render-Gerät unter `/dev/dri` (`renderD*`, z. B. `renderD128`) und reicht es mit
   einer festen, nur dafür angelegten **Container-GID 38999** durch (`pct create … --dev0
   path=…,gid=38999`). Im CT legt das Setup die Gruppe `concat-render` mit genau dieser GID
   an und nimmt `concat` auf; ist die GID bereits durch eine andere Gruppe belegt, wird diese
   weder verwendet noch verändert (Warnung). Mit `--gpu none` (oder ohne `/dev/dri`) keine
   Durchreichung.
4. Erstellt unprivilegierten LXC (`--unprivileged 1`, `nesting=1,keyctl=1`, `onboot=1`,
   `start=1`, Hostname `concat`), prüft `onboot=1` nach `pct create`.
5. Installiert im CT `xvfb`, `x11vnc`, `novnc`, `websockify`, `openbox`, `x11-utils`,
   `dbus-x11`, `fonts-dejavu-core`, `procps`, `python3`, `xauth`, `libgtk-3-0t64`,
   `libfontconfig1`, `libfreetype6`, `libxkbcommon0`, `libxkbcommon-x11-0`, `libgl1`,
   `libgl1-mesa-dri`, `mesa-vulkan-drivers`, `libasound2t64`.
6. Lädt das offizielle `.deb` von GitHub, prüft die **SHA-256**, installiert es per `apt-get`
   (`/opt/concat/concat`, `/usr/bin/concat`), schreibt `/opt/concat/VERSION`.
7. Legt Systemuser `concat` (Home `/var/lib/concat`, `nologin`), Datenverzeichnisse
   `/var/lib/concat/{projects,media}`, `.config`, `.local/share`, `.run` (jeweils 0700) und
   die VNC-Passwortdatei `/var/lib/concat/.vncpass` (0600) an. Schreibt
   `.installer.conf` (Port/Screen, 0600), damit `--update`/`--status` die Installationswerte
   behalten.
8. Legt den MCP-Wrapper `/usr/local/bin/concat-mcp` (+ Symlink `/usr/bin/concat-mcp`, weil
   `pct exec` einen minimalen PATH nutzt) an: startet `/usr/bin/concat --mcp headless` als
   Benutzer `concat` mit `HOME`/`XDG_*` unter `/var/lib/concat` und
   `CONCAT_MCP_ROOTS=/var/lib/concat`.
9. Schreibt das GUI-Startskript (Xvfb `:99` + openbox + x11vnc nur auf `127.0.0.1:5900` +
   websockify/noVNC auf `:PORT`). Concat startet darin mit `--software` (Software-Renderer,
   weil Xvfb kein DRI3 bietet) und wird bei Absturz nach 5 s neu gestartet; der
   systemd-Service `concat-gui` läuft als `User=concat` mit `Restart=always`.
10. Verifiziert: Service `concat-gui` `active`, noVNC `HTTP 200` (`/vnc.html` und
    `/app/ui.js`), GUI-Prozess als `concat` mit sichtbarem Fenster `Concat` auf Xvfb `:99`
    und nach 6 s noch am Leben (kein Sofort-Absturz), MCP-Wrapper antwortet auf JSON-RPC
    `initialize`, Version vorhanden und `concat --smoke` läuft unter Xvfb als Benutzer
    `concat` mit `CONCAT_GPU=software` (Software-Vulkan lavapipe, Exit 0).
11. Zeigt URL, VNC-Passwort, Root-Passwort, Datenpfad, MCP-Aufrufe und Update-/Status-/
    Deinstall-Kommandos.

## Optionen

| Option | Default | Bedeutung |
|---|---|---|
| `--id ID` | nächste freie / gefundener CT | Container-ID |
| `--hostname NAME` | `concat` | Container-Hostname (auch für Auto-Finden) |
| `--cores N` | `4` | vCPUs |
| `--memory MB` | `4096` | RAM in MB (Swap = RAM) |
| `--rootfs GB` | `8` | Disk in GB (für Videomedien ggf. deutlich mehr) |
| `--storage NAME` | automatisch | Storage explizit (Reserve-Regel wird übergangen, mit Hinweis) |
| `--template-storage S` | `local` | Template-Storage |
| `--bridge NAME` | `vmbr0` | Netzwerk-Bridge |
| `--ip CIDR` | DHCP | statische IP, z. B. `192.168.1.50/24` |
| `--gateway IP` | – | Gateway bei statischer IP |
| `--port PORT` | `8093` | noVNC-Port im Browser (5900 ist intern reserviert) |
| `--screen WxH` | `1440x900` | virtueller Bildschirm (entspricht dem App-Fenster) |
| `--gpu MODE` | `auto` | `auto` = `/dev/dri` durchreichen, wenn vorhanden; `none` = aus |
| `--vnc-password PW` | interaktiv/generiert | VNC-Passwort, **6–8 Zeichen** (RFB-Limit) |
| `--version VER` | `latest` | Concat-Version pinnen, z. B. `0.2.15` |
| `--password PW` | interaktiv/generiert | Root-Passwort des Containers (mind. 12 Zeichen) |
| `--update` | – | vorhandene Installation aktualisieren (Daten + VNC-Passwort bleiben) |
| `--status` | – | Zustand, Service, HTTP, Version anzeigen |
| `--uninstall` | – | Container inkl. Daten entfernen (non-interactive: `--yes`) |
| `--yes`, `-y` | – | Rückfragen automatisch mit ja beantworten |
| `--non-interactive` | – | keine Rückfragen, Defaults + Env-Variablen |
| `--debug` | – | `set -x`-Trace für die Fehlersuche |

Umgebungsvariablen: `CTID`, `CT_HOSTNAME`, `CPU`, `RAM`, `DISK`, `STORAGE`,
`TEMPLATE_STORAGE`, `BRIDGE`, `STATIC_IP`, `GATEWAY`, `UNPRIV`, `CT_PASSWORD`,
`VNC_PASSWORD`, `PORT`, `SCREEN`, `GPU_MODE`, `VERSION`.

## Ressourcen

Upstream nennt als Systemanforderungen 4 GB RAM (16 GB für flüssiges Arbeiten, besonders bei
4K), einen beliebigen 64-Bit-Prozessor (6+ Kerne empfohlen), keine zwingende GPU (eine
moderne hilft) und 500 MB freien Speicher plus Platz für die Videos (ca. 3 GB pro weiterer
Stunde; Stand der Upstream-Doku, Januar 2027).

| Lastprofil | vCPU | RAM | Disk |
|---|---|---|---|
| Standard (Einzelperson, empfohlen) | 4 | 4096 MB | 8 GB |
| 4K / große Projekte | 6–8 | 8192–16384 MB | 32–128 GB |
| Nur Headless-MCP (ohne GUI) | 2 | 2048 MB | 8 GB + Medien |

Der Installer-Default (4 vCPU / 4 GB / 8 GB) deckt die Upstream-Minimalanforderungen ab;
1080p-Schnitt mit GPU-Passthrough läuft damit, 4K-Export braucht mehr RAM/Kerne/Platz. Der
Rest des RAMs ist Debian + Xvfb + noVNC-Puffer. Video-Importe und Exporte landen unter
`/var/lib/concat/` und belegen die CT-Disk – für echte Projekte `--rootfs` erhöhen oder ein
Mount-Point auf einen größeren Storage legen.

## Zugriff

- **Browser (volle Concat-GUI):** `http://<CT-IP>:8093/vnc.html` – VNC-Passwort eingeben.
  Single-User-Fernsteuerung einer Desktop-Instanz (wie ein Remote-Desktop), kein Multi-User,
  keine mobile Oberfläche. x11vnc lauscht nur auf `127.0.0.1` im Container, nach außen ist
  nur websockify/noVNC offen.
- **MCP im Container:** `pct exec <CTID> -- concat-mcp` (stdio, JSON-RPC; beendet sich nach
  EOF, z. B. `printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' | pct exec <CTID> -- concat-mcp`).
- **MCP von außen (stdio über SSH):**
  ```bash
  claude mcp add concat -- ssh -T root@<CT-IP> concat-mcp
  ```
  Der Wrapper startet `concat --mcp headless` als Benutzer `concat` mit denselben
  Home-/Config-Pfaden wie die GUI. `CONCAT_MCP_ROOTS` ist auf `/var/lib/concat` begrenzt,
  Agenten schreiben also nur unter `/var/lib/concat` (Projekte, Exporte, Vorschaubilder).
  Headless braucht weder Display noch GPU. Konfiguration für andere MCP-Clients (gleiches
  Muster wie Upstream, nur anderer Befehl):
  ```json
  {
    "mcpServers": {
      "concat": { "command": "ssh", "args": ["-T", "root@<CT-IP>", "concat-mcp"] }
    }
  }
  ```
  Wichtig: Concat sperrt geöffnete Projektordner (`concat.lock`). Ein Projekt, das gerade in
  der GUI offen ist, lehnt der Headless-MCP-Server ab – und umgekehrt. Für Agenten eigene
  Projekte nutzen oder das Projekt in der GUI schließen; Upstream plant einen „Live-Modus“
  für genau das offene Fenster (Issue #337, Stand der Doku).
- **GPU (optional):** `/dev/dri/renderD*` wird bei `--gpu auto` (Default) automatisch
  durchgereicht – mit eigener CT-Gruppe `concat-render` (GID 38999), nicht mit der Host-GID.
  Die noVNC-GUI läuft unter Xvfb immer mit `--software` (CPU); der Render-Node dient dem
  Headless-MCP-Weg (`concat-mcp` startet ohne `--software`) bzw. Experimenten mit
  `CONCAT_GUI_FLAGS`. Ohne GPU oder mit `--gpu none` funktioniert alles genauso, nur
  langsamere Exporte.
- **Daten im Container:** `/var/lib/concat/` – `projects/`, `media/`, `.config/`,
  `.local/share/` (Modelle, Caches), `.vncpass`, `.installer.conf`, `concat-gui.log`.

### Update, Status, Deinstallation

```bash
# Update (lädt das neueste Release, prüft SHA-256, ersetzt das Paket; Daten + VNC-Passwort bleiben)
CTID=<id> bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Concat-Proxmox/main/install/concat.sh)" -- --update

# Status (Zustand, Service, IP, HTTP, GUI-Prozess, MCP-Wrapper, Version)
CTID=<id> bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Concat-Proxmox/main/install/concat.sh)" -- --status

# Entfernen inkl. Daten
CTID=<id> bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Concat-Proxmox/main/install/concat.sh)" -- --uninstall --yes
```

Ohne `CTID`/`--id` findet der Installer den Container über den Hostnamen `concat` (`pct list`).
Ein erneuter Installationsaufruf auf einem bestehenden eigenen CT bietet ein Update an.
`--update`/`--status` übernehmen Port und Bildschirmgröße aus `.installer.conf`, explizit
gesetzte Werte haben Vorrang. Das Update startet die GUI neu – vorher in Concat speichern.

## Produktiv nutzen – Schritt für Schritt

1. **Vorbereiten & sichern:** Vor der Installation Snapshot/Backup des Proxmox-Hosts bzw. der
   bestehenden CTs/VMs anlegen (`vzdump`), genug Storage-Platz prüfen (`pvesm status` – die
   Reserve-Regel des Installers beachten), feste IP oder DHCP-Reservierung einplanen und
   ausreichend Disk für Videomaterial einplanen.
2. **Installieren:** One-Liner auf dem Proxmox-Host als root ausführen, Abfragen
   (ID, CPU/RAM/Disk, GPU `auto`/`none`, Root- und VNC-Passwort) beantworten, Ausgabe mit
   URL/CTID/Passwörtern **einmalig** notieren (die Passwörter stehen nicht im Log).
3. **Erster Login:** `http://<CT-IP>:8093/vnc.html` öffnen, VNC-Passwort eingeben. Es gibt
   kein App-Konto/Login – der VNC-Zugang ist die gesamte Zugriffskontrolle. In Concat ein
   Projekt anlegen und Medien importieren; die GUI läuft als Benutzer `concat`.
4. **Netzwerk & Absicherung:** Port `8093` nur im LAN/VPN erreichbar lassen; keine direkte
   Internet-Freigabe. Für Zugriff von außen VPN (WireGuard/Tailscale) oder einen
   HTTPS-Reverse-Proxy (Caddy/nginx mit Basicauth/Zertifikat) davorsetzen. Die GUI spricht
   selbst kein TLS.
5. **Passwörter pflegen:** VNC-Passwort ändern per `--update --vnc-password '<NeuesPW>'`
   (6–8 Zeichen; RFB-Limit). Das Root-Passwort des CTs nach dem ersten Login ändern
   (`passwd` in `pct enter <id>`).
6. **Medienspeicher planen:** Videos sind groß. Standard-Disk ist 8 GB (App + kleine Tests).
   Für produktive Nutzung `--rootfs` erhöhen oder einen Mount-Point auf einen großen Storage
   legen, z. B. `pct set <id> -mp0 local-lvm:64,mp=/var/lib/concat/media` und danach im CT
   `chown -R concat:concat /var/lib/concat/media` (Mount-Points werden als root angelegt).
   Backups davon mitplanen – oder Medien bewusst außerhalb des Backups halten.
7. **GPU (optional):** Läuft der Host mit Intel/AMD-GPU, wird `/dev/dri/renderD*`
   automatisch durchgereicht; im Container bekommt der Node die Gruppe `concat-render` mit
   der festen GID 38999 (Proxmox mappt die Host-GID per idmap). Ist die GID im CT schon
   vergeben, warnt der Installer und legt keine Gruppe an. Die noVNC-GUI zeichnet unter Xvfb
   immer in Software (CPU, `--software`); die Durchreichung hilft dem Headless-MCP-Weg
   (GPU-Exporte) und hält die Option für `CONCAT_GUI_FLAGS` offen. NVIDIA-GPUs werden über
   `/dev/dri` nicht abgedeckt – dafür die Desktop-App am Arbeitsplatz nutzen.
8. **MCP/Agenten (optional):** `claude mcp add concat -- ssh -T root@<CT-IP> concat-mcp`
   (oder `pct exec <id> -- concat-mcp`). Vor Agenten-Läufen das Zielprojekt in der GUI
   schließen (Projekt-Lock) und eigene Agenten-Projekte nutzen. `CONCAT_MCP_ROOTS` erlaubt
   Schreibzugriff nur unter `/var/lib/concat`.
9. **Backup einrichten & testen:** Gesichert werden muss `/var/lib/concat/` (Projekte,
   Medien, Modelle, Einstellungen; Passwörter in `.vncpass`/`.installer.conf` nicht
   vergessen). Nächtlicher `vzdump`-Job auf ein zweites Ziel; einmal eine Wiederherstellung
   proben (3-2-1-Regel). Große Medien ggf. separat sichern.
10. **Updates:** Regelmäßig `--update` über denselben veröffentlichten One-Liner ausführen;
    vorher Backup; nach jedem Update `--status` und Browser-Zugriff prüfen. Updates setzen
    weder Daten noch VNC-Passwort zurück.
11. **Betrieb & Monitoring:** `--status` (Service/HTTP/Version/MCP), `systemctl status
    concat-gui` und `journalctl -u concat-gui`, das GUI-Log `/var/lib/concat/concat-gui.log`,
    `pct status <id>`, Disk-Auslastung beobachten; einmal `pct reboot <id>` testen
    (Autostart + Erreichbarkeit).
12. **Sicherheit regelmäßig prüfen:** OS-/App-Updates, starke individuelle Passwörter, keine
    Standard-Zugänge, Logs ohne Secrets, Backups auf Ransomware-Schutz (unveränderliches/
    offline Ziel) prüfen, CT-Firewall (PVE-Firewall-Regeln) für Port 8093 auf LAN
    beschränken.
13. **Deinstallation / Datenlöschung:** `--uninstall --yes` entfernt Container und Daten.
    Eigene Backups/Kopien separat löschen; Aufbewahrungsfristen prüfen.
14. **Rechtliches & Grenzen:** Lizenzen, Codec-Hinweis und Datenschutz unten lesen; öffentliche
    oder gewerbliche Bereitstellung nur nach rechtlicher Prüfung (Impressum/
    Datenschutzerklärung/AVV).

## Offline / PWA / HTTPS – ehrlich

- **Kein PWA, kein Service Worker, kein Manifest.** Concat ist eine native Desktop-App; im
  Browser siehst du per noVNC ein ferngesteuertes Desktop-Fenster (Canvas-Stream). „Zum
  Home-Bildschirm hinzufügen“ legt höchstens einen Browser-Lesezeichen-Shortcut an.
- **Offline:** Ohne Netz zum Container ist nichts nutzbar (noVNC braucht die laufende
  Verbindung). Die App selbst läuft im Container weiter, auch wenn kein Browser verbunden
  ist. Concat bearbeitet importierte Medien und exportiert offline; einige Upstream-Features
  (z. B. Captions/Stimmen/Background-Removal-Modelle) laden beim ersten Einsatz Modelle nach
  – dafür braucht der Container einmalig Internetzugang. Es gibt keine Telemetrie und keine
  CDN-Abhängigkeit dieser Oberfläche; der Installer lädt nur GitHub-Release (HTTPS) und
  Debian-Pakete.
- **Mobile:** noVNC skaliert den 1440×900-Bildschirm auf Handygrößen herunter; das ist eine
  Notlösung, keine mobile UI. Die App ist für Desktop-Bedienung gedacht (Maus/Tastatur).
- **HTTPS:** `http://<CT-IP>:8093` ist LAN-HTTP. Für Zugriff über unsichere Netze einen
  HTTPS-Reverse-Proxy (Caddy/nginx/Tailscale) davorsetzen; der Container selbst spricht kein
  TLS. noVNC über nicht-lokale HTTP-Seiten zeigt den Browser-Hinweis, dass ein sicherer
  Kontext (TLS) empfohlen ist.

## Sicherheitshinweis

Vorher Backup/Snapshot der bestehenden CTs/VMs bzw. der PVE-Konfiguration anlegen. Der
Installer ändert nur den neu angelegten Container. noVNC/VNC ist eine Fernsteuerung mit
einfacher RFB-Passwortprüfung (max. 8 Zeichen) – nicht ohne VPN/Proxy ins Internet stellen.
Der Dienst läuft als eigener Systemuser `concat`, nicht als root. Das Root-Passwort des CTs
wird verdeckt abgefragt (mind. 12 Zeichen) oder generiert; die Zusammenfassung mit den
Passwörtern geht nur auf das Terminal (fd 3), nicht in die Installer-Logdatei und nicht in
`/var/log/concat-setup.log`. Der Installer lädt ausschließlich das offizielle
Upstream-Release über HTTPS und bricht ab, wenn keine gültige SHA-256-Prüfsumme vorliegt oder
sie nicht stimmt. Das Skript selbst immer über die offizielle Raw-URL dieses Repos beziehen
und die Prüfsumme bei Bedarf vergleichen.

## Bekannte Stolpersteine

- **Debian 13 (trixie) nötig:** Das Release braucht GTK 3 / GLIBC aus Debian 13; Debian 12
  ist zu alt für die hier genutzten Paketnamen (`libgtk-3-0t64`, `libasound2t64`).
- **Architektur:** Concat-Linux-Releases gibt es für `x86_64` und `aarch64`; der Installer
  wählt das Asset passend zur Host-Architektur (`dpkg --print-architecture`). Andere
  Architekturen brechen mit klarer Meldung ab.
- **Storage-Reserve:** Thin-Pools werden nur genutzt, wenn nach der Disk mindestens 25 %
  (min. 5 GB) frei bleiben. Ist der Host knapp, wählt der Installer `dir`/`lvm` oder bricht
  ab; mit `--storage` + `--rootfs` lässt sich das bewusst übersteuern (mit Warnung).
- **Sha-256 ohne Digest:** Fehlt im GitHub-Release der Asset-Digest (z. B. API-Rate-Limit),
  nutzt der Installer nur für das gepinnte `v0.2.15`/amd64 die eingebaute Prüfsumme; sonst
  bricht er ab statt ungeprüft zu laden.
- **VNC-Passwort max. 8 Zeichen:** RFB-Limit; längere Eingaben lehnt der Installer ab;
  Leerzeichen, Anführungszeichen und Backslashes sind nicht erlaubt. Root-Passwort mind. 12
  Zeichen (interaktiv), `--password` wird unverändert übernommen.
- **VNC-Passwort bei Update:** Ohne `--vnc-password` bleibt das bestehende Passwort erhalten.
- **Port/Screen bei Update/Status:** Kommen aus `/var/lib/concat/.installer.conf`; explizit
  gesetzte Optionen überschreiben sie nur für diesen Lauf.
- **MCP nur stdio:** `concat-mcp` spricht stdin/stdout – von außen per SSH
  (`ssh -T root@<CT-IP> concat-mcp`) oder im Container per `pct exec`. Kein TCP-Port.
- **MCP und Projekt-Lock:** Ein Projekt, das in der GUI offen ist, kann der Headless-MCP
  nicht öffnen (und umgekehrt). Agenten eigene Projekte nutzen lassen oder das Projekt in der
  GUI schließen.
- **Headless = `--mcp headless`:** Der Wrapper nutzt bewusst nicht `--mcp auto`, damit kein
  GUI-Zugriff über `automation.json` nötig ist; Agenten editieren eigene Projekte, nicht das
  offene Fenster (Live-Modus ist Upstream-Planung).
- **GUI unter Xvfb immer Software-Renderer:** Der Vulkan-/wgpu-Weg von Concat braucht DRI3;
  Xvfb im LXC bietet das nicht (Live-Test: `vulkan: No DRI3 support detected - required for
  presentation` → Fenster beendet sich sofort). Der Service startet Concat deshalb mit
  `--software` und startet es bei Absturz nach 5 s neu; `concat --smoke` läuft mit
  `CONCAT_GPU=software` (lavapipe). Großes 4K-Editing ist im Browser daher zäh – dafür die
  Desktop-App am Arbeitsplatz nutzen.
- **GPU nur `/dev/dri` + eigene CT-GID:** Intel/AMD-Render-Nodes werden durchgereicht, mit
  fester **Container-GID 38999** und Gruppe `concat-render` (`pct` `dev0 …,gid=` meint die
  CT-GID, nicht die Host-GID; dieselbe Zahl kann im CT eine ganz andere Gruppe treffen, im
  Live-Test wäre Host-GID 104 `postdrop` gewesen). Eine bereits vergebene GID wird nicht
  wiederverwendet. NVIDIA ist nicht abgedeckt. Die noVNC-GUI nutzt
  die GPU wegen `--software` nicht; ohne GPU ist nur der Headless-/Experimentierpfad
  langsamer.
- **App lädt Modelle nach:** Einige KI-Features (Captions, Stimmen, Background-Removal)
  brauchen beim ersten Nutzen Internet im Container; danach arbeiten sie offline. Modelle
  können mehrere hundert MB groß sein und landen in `/var/lib/concat/.local/share` bzw.
  `.config`.
- **Medien-Platz:** 8 GB Default-Disk ist für echte Videoprojekte knapp – `--rootfs` erhöhen
  oder Mount-Point nutzen. `--uninstall` löscht alles im CT inklusive Medien.
- **Kein Multi-User:** Eine gemeinsame Desktop-Sitzung; mehrere noVNC-Clients (x11vnc
  `-shared`) sehen und steuern denselben Bildschirm. Kein Login in der App – Zugriffsschutz
  ist allein das VNC-Passwort → LAN/VPN only.
- **Update unterbricht die Sitzung:** `--update` stoppt/startet `concat-gui`; vorher in
  Concat speichern.
- **Bildschirmgröße:** Standard `1440x900`; andere Größe per `--screen WxH`. Die App startet
  maximiert im virtuellen Bildschirm.
- **Strikter umask im Wrapper (z. B. `umask 077`):** `pct create` entpackt das Template mit
  dem umask des Aufrufers; bei `077` bekam `/etc` im CT Modus `700`, dadurch konnte `apt`
  (User `_apt`) `/etc/resolv.conf` nicht lesen (DNS-Fehler, Live-Test 2.1). Der Installer
  setzt für seine Unterprozesse daher explizit `umask 022`; Geheimnisse (`.vncpass`,
  `.installer.conf`) werden weiterhin in Subshells mit `umask 077` geschrieben.

## Tests / Verifikation

### Mock-PVE-Harness

`bash harness/run.sh` testet den Installer gegen gemockte Proxmox-/Container-Umgebungen
(Fake-`pct`/`pvesm`/`pveam`/`pvesh`/`qm`/`curl`, echter Inner-Setup-Lauf in einem Mock-Root):
**385/385 Assertions in 82 Cases grün** – u. a. One-Liner-Formen (`--`/ohne/`$0`-Fallback/
`--opt=val`), Storage-Parsing (PVE-9-KiB, Bytes, Reserve, inaktiv, Fallback), Template-
Arch-Filter, ID-Kollisionen (CT + VM), Idempotenz/Update (Daten + VNC-Passwort bleiben,
gestoppter CT startet), `.installer.conf`-Persistenz (Port/Screen), Status, Uninstall-Schutz/
`--yes`, Fehlerketten/ERR-Trap, SHA-256-Mismatch, API-Fallback, GPU-Passthrough (feste CT-GID
38999, Gruppe `concat-render`, Kollisionsfall), Aufrufer-`umask 077` (`pct create` läuft
mit `022`, Geheimnisse bleiben `600`), GUI-Startskript (Software-Renderer,
Supervisor-Schleife, kein `exec websockify`), Verifikation von GUI-Fenster `Concat` auf
Xvfb :99, Stabilitäts-Nachprüfung (Fenster fehlt / Prozess stirbt / Prozess fehlt),
MCP-Wrapper (`--mcp headless`, JSON-RPC `initialize`), Smoke-Check (`concat --smoke` mit
`CONCAT_GPU=software`, Timeout 240 s), `bash -n`/`shellcheck` für Installer und Inner-Script.

### Live-Test ProxSmartHome

<!-- LIVE-EVIDENCE:START -->

**Datum:** 2027-01-02 · **Host:** ProxSmartHome, Proxmox VE 9.1.1, Kernel 6.17.2-2-pve, 4 Cores,
~7,6 GiB RAM, Intel GeminiLake UHD 600 · **Getesteter Stand:** Commit `e1c4d8a`,
`install/concat.sh` SHA-256 `8c340f6b8dbba8a73634284c0c1084e1ad86588d5670889001096f09c59b2a81`
(Raw-URL HTTP 200, SHA-256 identisch mit der lokalen Datei).

**Durchgeführter Lauf (frischer One-Liner, veröffentlichte Raw-URL):**

```bash
CTID=133 bash -c "$(wget --no-cache --no-cookies -qLO - \
  https://raw.githubusercontent.com/HatchetMan111/Concat-Proxmox/main/install/concat.sh)" -- \
  --non-interactive --id 133 --gpu auto --vnc-password '<8 Zeichen>' --password '<20 Zeichen>'
```

- **Lauf 2.0 (gescheitert, Ursache gefunden und behoben):** Der Wrapper rief den Installer mit
  `umask 077` auf (um das Log mit Passwörtern zu schützen). `pct create` entpackte das Template
  mit diesem umask → `/etc` im CT hatte Modus `700`. `apt` läuft als `_apt` und konnte
  `/etc/resolv.conf` nicht lesen → `Temporary failure resolving 'deb.debian.org'`, 5
  `apt`-Versuche, Exit 1 nach 16 min. **Fix in `e1c4d8a`:** Der Installer setzt für seine
  Unterprozesse `umask 022` (Host und Inner-Script); `.vncpass`/`.installer.conf` werden
  weiterhin explizit in Subshells mit `umask 077` geschrieben. Harness-Case „umask 077 des
  Aufrufers → pct create mit umask 022“ (82 Cases / 385 Assertions grün). Der halbfertige
  CT 133 wurde mit dem veröffentlichten `--uninstall --yes --id 133` entfernt (`+ Container
  133 (Concat) entfernt.`).
- **Lauf 2.1 (grün, 08:53:31–09:03:40 CET, 10 min 09 s), erneut unter `umask 077`:** Exit 0.
  Ausgabe u. a.: Version `v0.2.15 (Concat-0.2.15-linux-x86_64.deb, SHA256 b91563bca038…)`,
  Storage automatisch `local` (24,5 GB frei, Thin-Pool wegen Reserve nicht gewählt), Template
  `local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst`, CT 133 erstellt und gestartet
  (`onboot=1`), Container-IP `10.120.1.148`, `concat 0.2.15 installiert`,
  `noVNC antwortet auf Port 8093`, `Setup abgeschlossen.`
  Verifikationsblock: Service `concat-gui` läuft · noVNC `/vnc.html` HTTP 200 ·
  `/app/ui.js` HTTP 200 · GUI-Fenster auf Xvfb `:99` sichtbar und stabil · Headless-MCP
  antwortet auf JSON-RPC `initialize` · `concat 0.2.15` · Smoke-Test Exit 0. Passwörter sind
  hier nicht dokumentiert.
- **CT-Konfiguration (`pct config 133`):** `unprivileged: 1`, `onboot: 1`,
  `features: nesting=1,keyctl=1`, `cores: 4`, `memory: 4096`, `swap: 4096`,
  `rootfs: local:133/vm-133-disk-0.raw,size=8G`,
  `dev0: path=/dev/dri/renderD128,gid=38999` (CT-GID, nicht Host-GID 104).
- **Im Container:** `/etc` `755 root:root`, `/etc/resolv.conf` `644`, `runuser -u _apt --
  getent ahostsv4 deb.debian.org` → `151.101.130.132` (DNS funktioniert trotz umask 077);
  `id concat` → `uid=999(concat) gid=991(concat) groups=991(concat),44(video),992(render),38999(concat-render)`;
  `getent group concat-render` → `concat-render:x:38999:concat`; `.vncpass`
  `600 concat:concat`; `systemctl is-active/enabled concat-gui` → `active`/`enabled`;
  Prozess `concat 10959 … /opt/concat/concat --software`; GUI-Log:
  `memory of llvmpipe … wanted a GPU and the adapter is a software rasteriser`,
  `done in 3.11 s · the window is up`, `the window drew and ran 3.00 s more`;
  Sockets: `websockify` auf `0.0.0.0:8093`, `x11vnc` nur `127.0.0.1:5900` (+ `::1`);
  Disk `1.9G` von `7.8G` belegt.
- **HTTP vom Arbeitsplatz:** `/vnc.html` → HTTP 200 `text/html`; `/app/ui.js` → HTTP 200
  `text/javascript`.
- **MCP (`printf '{"jsonrpc":"2.0","id":1,"method":"initialize",…}' | pct exec 133 --
  concat-mcp`):** Antwort mit `capabilities.tools.listChanged=false` und den
  Projekt-/Edit-`instructions` (Headless-Modus, kein Display/GPU nötig).
- **Reboot-Test:** `pct reboot 133` um 09:04:17 → CT um 09:04:28 erreichbar, um 09:04:35
  `service=active`, `enabled`, GUI-Prozess PID 321, Fenster
  `0xe00003 "Concat": ("" "concat") 1440x900+0+0`, GUI-Log `done in 1.99 s · the window is
  up`; MCP-`initialize` erneut OK.
- **Update (`--update --id 133`):** Exit 0, `.deb` erneut SHA-256-geprüft, alle
  Verifikationszeilen grün, `Update auf v0.2.15 abgeschlossen - Daten und VNC-Passwort bleiben
  erhalten.` SHA-256 von `/var/lib/concat/.vncpass` vor/nach identisch
  (`edf9dccb…`), Testmarker in `/var/lib/concat/projects/update-probe/` blieb erhalten
  (danach entfernt), Service `active`, Fenster sichtbar.
- **Status:** `--status --id 133` und `--status` ohne ID (Auto-Erkennung: `Container 133
  (concat) automatisch gefunden`) → jeweils Exit 0; Ausgabe: Zustand `running`, Service
  `active (concat-gui)`, IP `10.120.1.148`, noVNC `HTTP 200`, GUI läuft, MCP-Wrapper
  vorhanden, Version `concat 0.2.15`.
- **UI-Check (`harness/ui_check.py` gegen `http://10.120.1.148:8093/vnc.html`,
  Playwright/Chromium):** `UI-CHECK: 56 grün, 0 Probleme, 58 noVNC/Upstream-Hinweise` –
  Desktop 1024/1280/1440/1920 px, Tablet 768 px, Mobil 320–430 px: kein horizontaler
  Overflow/Scroll, noVNC-Canvas verbunden und Desktop gerendert; ohne Passwort erscheint die
  VNC-Credentials-Abfrage; kein Manifest/Service Worker (PWA nicht anwendbar). Die 58
  Hinweise sind noVNC-eigene Kleinigkeiten (Control-Bar-Überläufer 0–15 px, mobile
  Touch-Ziele 35 px < 40 px) plus der noVNC-Hinweis „requires a secure context (TLS)“ für
  LAN-HTTP – nicht durch den Installer änderbar.
- **Vorschaubilder:** `docs/preview.png` (1440×900, 122 KB) und `docs/preview-mobile.png`
  (390×844, 51 KB) wurden aus der laufenden Live-Instanz erzeugt; die mobile Ansicht zeigt
  den skalierten Desktop mit grauen Rändern (noVNC-Grenze, keine mobile UI).
- **Aufgeräumt:** Der bei der Ursachensuche angelegte Test-CT 104 wurde entfernt; auf dem
  Host bleiben nur CT 133 (läuft) sowie `/root/concat-live3.log`/`.creds` (Modus 600) als
  lokale Testartefakte.

Stand nach dem Test: **CT 133 (`concat`, 10.120.1.148) läuft mit `concat 0.2.15`** und kann
behalten oder mit dem veröffentlichten `--uninstall --yes --id 133` entfernt werden.

<!-- LIVE-EVIDENCE:END -->

UI-Check selbst ausführen:

```bash
VNC_URL=http://<CT-IP>:8093/vnc.html VNC_PASSWORD='<pw>' python3 harness/ui_check.py
VNC_URL=http://<CT-IP>:8093/vnc.html VNC_PASSWORD='<pw>' OUT_DIR=docs python3 harness/capture_preview.py
```

## Aufbau & Erweiterung

### Repository-Struktur

| Pfad | Inhalt |
|---|---|
| `install/concat.sh` | Einzeldatei-Installer: Host-Teil + Inner-Container-Setup als gequotetes Heredoc (`INNEREOF`) |
| `harness/run.sh` | Mock-PVE-Harness (Fake-`pct`/`pvesm`/`pveam`/`pvesh`/`qm`/`curl`, Mock-Root, 82 Cases/385 Assertions) |
| `harness/ui_check.py` | Playwright/noVNC-Prüfung (Viewports 320–1440, Overflow, Canvas, Passwortschutz, Konsole, PWA) |
| `harness/capture_preview.py` | Vorschaubilder `docs/preview.png` (1440×900) und `docs/preview-mobile.png` (390×844) |
| `docs/preview*.png` | Vorschaubilder der Live-Instanz |
| `LICENSE`, `THIRD_PARTY_NOTICES.md` | Lizenz (MIT für Installer/Doku) und Drittkomponenten-Übersicht |

### Ablauf im Installer

- **Host-Teil:** `parse_args` → `validate_config` → `resolve_existing_ctid` (bei Update/Status)
  → Host-Checks (`detect_arch`, Root/PVE-Werkzeuge, `pveam update`) → `select_storage` →
  `resolve_version` → `ensure_template` → `detect_gpu_device` → `create_container` →
  `run_inner_setup` → `verify_installation` → `summary`. Fehler landen über den ERR-Trap
  (`on_error`) mit Phase, Zeilennummer, Befehl und Logdatei-Pfad; der Container wird nicht
  automatisch gelöscht, damit man hineinschauen kann.
- **Inner-Teil (`setup-inner.sh`):** idempotent – Pakete, Systemuser, Verzeichnisse, GPU-
  Gruppe, `.installer.conf`, `.deb`-Download + SHA-256, apt-Installation, VNC-Passwort,
  MCP-Wrapper, Startskript, systemd-Unit, noVNC-Selbsttest. Lässt sich für `--update` erneut
  ausführen; `VNC_PASSWORD` leer bedeutet „vorhandenes Passwort behalten“.
- **Ausgabe:** `info`/`ok`/`warn`/`err`/`header`; die Zusammenfassung mit Passwörtern wird
  gezielt auf fd 3 geschrieben, damit `| tee` in die Logdatei sie nicht erfasst.
- **Test-Hooks:** `CONCAT_DRI_DIR` (Standard `/dev/dri`, nur für das Harness),
  `CONCAT_LOG_FILE` (Logpfad) und `HARNESS_STATE` (Mock-Zustand). Auf echten Hosts nicht
  nötig.

### Erweitern

- **Neue Option:** in `usage()`, `parse_args()` (beide Zweige: `--opt val` und `--opt=val`),
  ggf. `validate_config()`, env-Durchreichung in `run_inner_setup()` und Inner-Heredoc
  ergänzen; wenn sie `--update`/`--status` überleben soll, in `.installer.conf` schreiben und
  in `load_install_config()` laden; im Harness einen Case ergänzen.
- **Neue Version / Asset:** `resolve_version()` nutzt die GitHub-API; Asset-Name
  `Concat-<version>-linux-<arch>.deb`, Digest aus `.assets[].digest`; Fallback nur für das
  gepinnte `PINNED_TAG`/`amd64`. Neue Upstream-Tags werden automatisch erkannt, sofern die
  Asset-Namen gleich bleiben.
- **Neuer Dienst / Pfad im CT:** Unit im Inner-Heredoc schreiben, in
  `verify_installation()` prüfen, Logpfad in die Diagnose aufnehmen und im Summary nennen.
- **Ressourcen-/GPU-Pfad:** `detect_gpu_device()` + `GPU_GID`-Übergabe an das Inner-Skript;
  im Harness mit `CONCAT_DRI_DIR` und `HARNESS_STATE` testbar.
- **Qualitätsprüfungen vor jedem Push:**
  ```bash
  bash -n install/concat.sh && shellcheck -S warning install/concat.sh
  python3 -m py_compile harness/ui_check.py harness/capture_preview.py
  bash harness/run.sh
  ```

## Rechtliches

- **Lizenz:** Der Installer, das Harness und die Doku dieses Repos stehen unter **MIT** – siehe
  [LICENSE](LICENSE). Upstream [jub0t/Concat](https://github.com/jub0t/Concat) steht unter
  **AGPL-3.0-or-later**, © Jareer Abdullah; Upstream bietet daneben eine Free Licence (u. a.
  für Closed-Source-Produkte unter US$ 100.000 Jahresumsatz) und eine kommerzielle Lizenz an
  ([LICENSING.md](https://github.com/jub0t/Concat/blob/main/LICENSING.md)). Dieser Installer
  verändert Concat nicht, sondern lädt und startet das offizielle Release. Wer eine
  veränderte Concat-Version über ein Netzwerk bereitstellt, muss den Quellcode unter der
  AGPL anbieten.
- **Codecs / Patente:** Concat bindet FFmpeg ein; je nach Distribution und Land können für
  H.264/HEVC/AAC/AV1 u. ä. Patent- oder Lizenzfragen bestehen. Das Upstream-Release wird
  unverändert vom Hersteller geladen; die Verantwortung für die Nutzung der Codecs im
  eigenen oder gewerblichen Kontext liegt beim Betreiber. Keine Rechtsberatung.
- **Drittkomponenten:** Siehe [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) – u. a.
  FFmpeg (LGPL), Slint, whisper.cpp/Silero/DeepFilterNet/Beat This, Debian-Pakete (Xvfb,
  x11vnc, noVNC, openbox, GTK, Mesa/Vulkan, …) und optional nachgeladene Modelle (je nach
  Upstream-Lizenz).
- **Datenschutz:** Läuft vollständig lokal im Container; keine Telemetrie, keine Analytics,
  keine externen CDNs/Schriften in der Oberfläche. Der Installer lädt nur das offizielle
  GitHub-Release (HTTPS) und Debian-Pakete. Gespeicherte Daten: Projekte, Medien, Modelle und
  Einstellungen unter `/var/lib/concat/` im Container. Concat selbst kann für optionale
  Upstream-Funktionen Modelle von den Upstream-Servern laden (nur auf Nutzung, nicht durch
  diesen Installer); Details in der Upstream-Datenschutzerklärung. Löschung per
  `--uninstall --yes` bzw. `pct destroy`; eigene Backups separat löschen. Es werden keine
  personenbezogenen Daten durch den Installer an Dritte übermittelt.
- **Betrieb:** Nur im eigenen Netz/VPN betreiben (VNC-Fernsteuerung!). Öffentliche oder
  gewerbliche Bereitstellung (Impressum, Datenschutzerklärung, AVV, TOM) liegt in der
  Verantwortung des Betreibers.
- **Haftung:** Software wird ohne Gewähr bereitgestellt; Nutzung auf eigene Verantwortung.
  Keine Rechtsberatung.
