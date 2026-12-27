# Gaseous – Proxmox LXC Installer

Ein-Klick-Installer für **[Gaseous](https://github.com/gaseous-project/gaseous-server)** (AGPL-3.0)
auf Proxmox VE – im Stil der Proxmox-VE-Community-Scripts. Gaseous ist ein
**ROM-Manager mit eingebautem Browser-Emulator** (EmulatorJS): Bibliothek
verwalten, Metadaten/Cover von IGDB laden, ROMs im Browser starten, Save-States
speichern – selbst gehostet im eigenen LAN.

Der Installer legt einen **unprivilegierten Debian-13-LXC** (Fallback Debian 12) an
und startet darin das **offizielle Docker-Setup** von Gaseous:
`gaseousgames/gaseousserver` + `mariadb:11.4`. Kein Fork, keine kopierten
Upstream-Dateien: die Images kommen aus der offiziellen Docker-Hub-Registry,
Version und Konfiguration werden zur Laufzeit verwaltet.

## Der Einzeiler

Auf dem Proxmox-Host als `root` (Proxmox-Shell oder `ssh root@<host>`):

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/GaseousProxmox/main/install/gaseous.sh)"
```

Danach ist Gaseous erreichbar unter `http://<CT-IP>:5198/`. Der **erste Besuch**
startet den First-Run-Wizard: dort wird das Admin-Konto angelegt und die
Signatur-/Metadaten-Quelle gewählt. Der Installer zeigt am Ende **URL, Port, CTID
und Ressourcen** an.

Mit Optionen (direkt hinter dem schließenden Anführungszeichen, mit `--` getrennt):

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/GaseousProxmox/main/install/gaseous.sh)" -- \
  --id 150 --ip 10.120.1.50/24 --gateway 10.120.1.1 --port 5198 --version 2.0.1
```

Update / Status / Entfernen (die CTID wird bei der Installation angezeigt):

```bash
CTID=150 bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/GaseousProxmox/main/install/gaseous.sh)" -- --update
CTID=150 bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/GaseousProxmox/main/install/gaseous.sh)" -- --status
CTID=150 bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/GaseousProxmox/main/install/gaseous.sh)" -- --uninstall
```

## Was der Installer macht

1. Prüft Proxmox-Umgebung, Argumente und Storage (Thin-Pools nur mit 25 %/min. 5 GB Reserve; sonst `dir`/`lvm`).
2. Wählt das Debian-Template automatisch nach Host-Architektur (Debian 13, Fallback 12).
3. Erstellt den LXC: unprivilegiert, `nesting=1,keyctl=1`, `onboot=1`, feste CTID/Storage/IP nach Wunsch.
4. Installiert im Container Docker CE + Compose-Plugin aus dem offiziellen Docker-Apt-Repo und begrenzt die Docker-Logs (`10m`/3 Dateien).
5. Ermittelt die Zielversion vom offiziellen GitHub-Release (`gaseous-project/gaseous-server`) oder nutzt `--version`; Fallback ist `v2.0.1`.
6. Erzeugt `/opt/gaseous/` mit `docker-compose.yml`, `.env` (`chmod 600`), starken Zufalls-Passwörtern für MariaDB (Root + App-User) und Bind-Mounts für Konfiguration/Bibliothek (`/opt/gaseous/data/config`) und Datenbank (`/opt/gaseous/data/db`).
7. Lädt `gaseousgames/gaseousserver:<version>` und `mariadb:11.4`, wartet auf die MariaDB-Healthchecks und startet den Stack.
8. Installiert `gaseous.service` (systemd, `Type=oneshot`, `RemainAfterExit=yes`, `Requires/After=docker.service`) für Autostart und sauberes Stoppen.
9. Verifiziert Service, Healthcheck (`/api/v1.1/HealthCheck` = HTTP 200) und Startseite (`/`) vom Proxmox-Host aus.

## Container & Ressourcen

| | |
|---|---|
| CTID / Hostname | nächste freie ID (oder `--id`), Hostname `gaseous` |
| Container | unprivilegiert, `nesting=1,keyctl=1`, `onboot=1`, `firewall=0` in `net0` |
| Standard-Ressourcen | **2 vCPU · 4096 MB RAM · 2048 MB Swap · 20 GB Disk** (RAM min. 2048 MB, Disk min. 12 GB) |
| Betriebssystem | Debian 13 (Fallback 12), Template-Storage `local` (oder `--template-storage`) |
| Storage | automatisch: Thin-Pool nur mit Reserve (25 %/min. 5 GB), sonst `dir`/`lvm`; oder `--storage` |
| Web-Port | **5198** → Container-Port 80 (`--port` änderbar) |
| Stack | 2 Container: `gaseous-server` (`gaseousgames/gaseousserver:<version>`, .NET 10 + EmulatorJS + ffmpeg), `gsdb` (`mariadb:11.4`) |
| Daten | Bind-Mounts: `/opt/gaseous/data/config` → `/home/gaseous/.gaseous-server` (Config, Bibliothek, Save-States, Data-Protection-Keys), `/opt/gaseous/data/db` → `/var/lib/mysql` |
| Konfiguration | `/opt/gaseous/docker-compose.yml`, `/opt/gaseous/.env` (`chmod 600`: Port, Version, TZ, DB-Passwörter, optionale IGDB-Zugänge) |
| systemd | `gaseous.service` (`Type=oneshot`, `RemainAfterExit=yes`, `ExecStart=docker compose … up -d --remove-orphans`) |
| Admin-Zugang | kein Vorab-Passwort: der **First-Run-Wizard** im Browser legt den ersten Admin an |
| Architektur | amd64 und arm64 (offizielle Images sind Multi-Arch) |

**Ressourcen-Empfehlung nach Bibliotheksgröße:**

| Lastprofil | vCPU | RAM | Disk |
|---|---|---|---|
| klein (wenige ROMs, 1–2 Systeme) | 2 | 2 GB (knapp) | 16 GB |
| **Standard (empfohlen, Installer-Default)** | 2 | 4 GB | 20 GB (+ ROM-Platz) |
| groß (viele hundert/tausend ROMs, Scan) | 4 | 8 GB | 32–64 GB + ROM-Storage |

## Optionen

| Option | Bedeutung |
|---|---|
| `--id <ctid>` | Container-ID (Standard: nächste freie) |
| `--cores <n>` / `--memory <mb>` / `--swap <mb>` / `--rootfs <gb>` | Ressourcen (Standard 2 / 4096 / 2048 / 20) |
| `--storage <name>` / `--template-storage <name>` | Storage explizit wählen |
| `--bridge <name>` | Netzwerk-Bridge (Standard `vmbr0`) |
| `--ip <cidr>` / `--gateway <ip>` | Statische IP statt DHCP (z. B. `10.120.1.50/24`) |
| `--port <port>` | HTTP-Port (Standard `5198`; bei `--update` nicht änderbar) |
| `--tz <zone>` | Zeitzone (Standard `Europe/Berlin`) |
| `--version <x.y.z>` | Gaseous-Version pinnen (z. B. `2.0.1` oder `v2.0.1`; Standard: neuestes GitHub-Release) |
| `--igdb-client-id <id>` / `--igdb-client-secret <s>` | IGDB/Twitch-API-Zugang vorbelegen (optional, sonst im Web-Wizard) |
| `--update` / `--status` / `--uninstall` | Bestehende Installation aktualisieren / prüfen / löschen |
| `--force` | Bestehenden Container gleichen Hostnamens löschen und neu anlegen (Datenverlust; Bestätigung oder `--yes`) |
| `--yes` / `--non-interactive` / `--debug` | Rückfragen überspringen / keine Eingaben / Bash-Trace |
| `--help` | Hilfe |

Umgebungsvariablen: `CTID`, `CPU`, `RAM`, `SWAP`, `DISK`, `BRIDGE`, `STATIC_IP`, `GATEWAY`,
`STORAGE`, `TEMPLATE_STORAGE`, `CT_PASSWORD`, `TZ`, `APP_PORT`, `GASEOUS_VERSION`,
`IGDB_CLIENT_ID`, `IGDB_CLIENT_SECRET`.

Hinweis: `IGDB_CLIENT_SECRET` und `CT_PASSWORD` nur per Umgebungsvariable setzen
(nicht als Argument in die Shell-History).

## Nach der Installation

- **First-Run-Wizard:** `http://<CT-IP>:5198/` öffnen. Der **erste Nutzer, der den
  Wizard abschließt, wird Administrator** – deshalb den Container nicht vorher ins
  Internet stellen. Schritt 1 legt das Admin-Konto an, Schritt 2 wählt
  Signaturquelle (Hasheous oder LocalOnly) und Metadatenquelle (IGDB). Für IGDB
  reicht der Hasheous-Proxy (ohne eigenen Key); ein eigenes Twitch/IGDB-Konto
  (Client-ID + Secret) lässt sich im Wizard unter „Advanced“ eintragen.
- **ROMs hinzufügen:** Drei Wege (siehe [Upstream-Wiki](https://github.com/gaseous-project/gaseous-server/wiki/Adding-ROMs)):
  - **Web-Upload** über den Upload-Button in der Bibliothek (landet in der verwalteten Bibliothek unter `/opt/gaseous/data/config/Data/…`).
  - **Import-Verzeichnis:** Dateien nach `/opt/gaseous/data/config/Data/Import/` legen; ein Hintergrundtask verschiebt sie einmal pro Minute in die Bibliothek.
  - **Custom Library:** in den Einstellungen einen Pfad im Container angeben (z. B. einen zusätzlich gemounteten ROM-Ordner). Dafür auf dem Host z. B. `pct set <CTID> -mp0 /pfad/zum/roms,mp=/mnt/roms` ergänzen und in Gaseous `/mnt/roms` als Bibliothek eintragen.
- **Speicherplatz:** Die Bibliothek liegt im Config-Bind-Mount. Wächst sie, Disk vergrößern: `pct resize <CTID> rootfs +20G` (danach im Container `resize2fs` bzw. bei LVM-Thin automatisch; Gaseous neu starten). Alternativ ROMs per Mountpoint auslagern.
- **Signatur-DATs:** Ohne Hasheous-Proxy können TOSEC/MAME/No-Intro/Redump-DATs unter `/opt/gaseous/data/config/Data/Signatures/…` abgelegt werden (Upstream-Wiki: Signatures).
- **BIOS/Firmware:** Manche Systeme brauchen BIOS-Dateien (Upstream-Wiki: BIOS-System-Firmware).
- **Backups:** Regelmäßig `vzdump`/Snapshot des CT **und** konsistentes MariaDB-Backup, z. B.:
  ```bash
  pct exec <CTID> -- bash -c 'cd /opt/gaseous && docker compose exec -T gsdb sh -c "exec mariadb-dump -uroot -p\"\$MARIADB_ROOT_PASSWORD\" --single-transaction --databases gaseous" > /root/gaseous-db-$(date +%F).sql'
  ```
  Wichtig mitzusichern: `/opt/gaseous/data/config` (enthält `config.json`, Bibliothek, Save-States und `data-protection-keys` – ohne die werden Sessions ungültig) und `/opt/gaseous/.env` (DB-Passwörter).
- **HTTPS/Internet:** Der Stack spricht HTTP auf Port `5198`. Gaseous bringt optional eigenes HTTPS mit (`Https__Enabled`, Zertifikatspfade – siehe Upstream-README), üblicher ist ein Reverse Proxy (Caddy/nginx/Traefik) davor. Ohne HTTPS und ohne Wizard-Abschluss **nicht** ins Internet stellen. Trusted Proxies in `config.json` (`ReverseProxyConfiguration.KnownProxies`/`KnownNetworks`) bzw. per Env `knownproxies`/`knownnetworks` konfigurieren, wenn ein Reverse Proxy davorsteht.

## Update, Status, Deinstallieren

- **Update (`--update`):** Ermittelt das neueste Gaseous-Release (oder `--version`), lädt die neuen Images, startet den Stack neu und behält **Port, DB-Passwörter, `config.json`, Bibliothek und Save-States** (Bind-Mounts + `.env` bleiben unangetastet; Secrets werden nicht neu erzeugt). Vorher ein Backup/Snapshot empfehlen.
- **Status (`--status`):** Zeigt Container-Zustand, systemd-Service, CT-IP, Port, Health-/Startseiten-HTTP-Codes und die Compose-Dienste. Exit-Code 0 nur wenn alles gesund ist.
- **Deinstallieren (`--uninstall`):** Stoppt und zerstört den Container inkl. aller Daten (`pct destroy --purge`). Fragt nach; mit `--yes` ohne Rückfrage.
- **Idempotenz:** Ein erneuter Lauf auf einem vorhandenen Container mit Hostname `gaseous` startet automatisch den Update-Modus (auch ohne `--id`). `--force` löscht den bestehenden Container bewusst und legt ihn neu an.

## PWA / Offline / Mobile

_UI-Check mit Playwright gegen die Live-Instanz; Ergebnisse werden nach dem Live-Test ergänzt._

## Sicherheit & Betrieb

- **Unprivilegierter LXC + Docker:** Docker-in-LXC braucht `nesting=1,keyctl=1` (setzt der Installer) und OverlayFS-Unterstützung im Kernel (Standard bei Proxmox VE 9).
- **Keine Secrets im Repo:** MariaDB-Passwörter werden im CT zufällig erzeugt und liegen nur in `/opt/gaseous/.env` (`chmod 600`, root). Die App-Container laufen nicht als Host-root; der Gaseous-Prozess im Container läuft als `gaseous` (uid 1000), MariaDB als `mysql`.
- **Vor dem Internet:** Erst Wizard abschließen, HTTPS/Reverse Proxy davor, keine Portfreigabe für 5198/5199 ins Internet.
- **Externe Verbindungen:** Gaseous kontaktiert optional `hasheous.org` (Signatur-Lookup/Metadaten-Proxy) und `id.twitch.tv`/`api.igdb.com` (IGDB). Standardmäßig steht die Signaturquelle auf `LocalOnly`; Hasheous wird im Wizard gewählt. Offline-Betrieb ohne Metadaten ist möglich, dann bleiben Titel „Unknown“, bis DATs importiert oder Metadaten ergänzt sind.
- **ROMs:** Nur eigene/legal erworbene ROMs und BIOS-Dateien verwenden.
- **Ressourcen-Hinweis:** Upstream-Issue #587 dokumentiert einen möglichen Memory-Anstieg beim Scan sehr großer Bibliotheken (viele Custom-Library-Ordner). Bei großen Sammlungen RAM großzügig wählen (8 GB) und den Scan beobachten.
- **Backup/Snapshot:** Vor Updates und Änderungen `vzdump`/Snapshot des CT anlegen.

## Stolpersteine

| Thema | Hinweis |
|---|---|
| Erster Zugriff | Der erste abgeschlossene Wizard wird Admin – Container bis dahin nicht öffentlich erreichbar machen. |
| Healthcheck | Gaseous braucht beim ersten Start inkl. DB-Migration etwas Zeit; der Installer wartet bis zu 10 Minuten auf `/api/v1.1/HealthCheck` (erster Start im LXC: Container-Entrypoint + DB-Migrationen). |
| Disk | ROM-Bibliothek + Save-States + DB wachsen; Default 20 GB reicht für den Start, nicht für große Sammlungen. |
| Port ändern | `--port` gilt nur bei der Installation; bei `--update` bleibt der bestehende Port erhalten (`.env`). |
| Metadaten | Ohne IGDB-Key/Hasheous-Proxy werden ROMs nur per Dateiname zugeordnet; Cover/Infos fehlen. |
| MariaDB | Die Datenbank ist nur im internen Docker-Netz (`gsdb:3306`) erreichbar, nicht auf dem Host veröffentlicht. |
| Docker-in-LXC | Bei extremen I/O-Lasten ist eine VM die robustere Wahl; für den normalen Betrieb (Bibliothek, Metadaten, Browser-Emulation clientseitig) reicht der LXC. |

## Tests / Verifikation

- **Mock-Harness:** `bash harness/run.sh` – testet Host-Installer und In-Container-Setup ohne Proxmox (gemockte `pct`/`pvesm`/`pveam`/`qm`/`docker`/`apt-get`/`curl`): 133 Checks grün (In-Container-Suite: 115 Checks).
  - Host: One-Liner-Formen (mit/ohne `--`, `$0`-Fallback, überzähliges Anführungszeichen), Storage-Wahl mit Thin-Reserve/Fallback, Template-Arch-Filter + Debian-12-Fallback, VM-ID-Kollision, `onboot`, Idempotenz/Update-Modus, `--force`, Download-Fallback (wget → curl → Abbruch), Update-Port-Erhalt, Status, Uninstall, Fehlerkette.
  - Inner: `.env`/Secrets (48-Hex, 600), Compose-Datei (Images, Ports, Volumes, Healthcheck), systemd-Unit, Pull/Up, Healthcheck-/Startseiten-Fehler, Update-Erhalt (Secrets, Config, Port), Versions-Pinning, API-Fallback, IGDB-Erhalt, Validierung.
- **Live-Test auf Proxmox VE 9.1.1 (ProxSmartHome):** _wird nach dem Live-Test ergänzt._

## Lizenz

Der Installer in diesem Repo steht unter der **MIT-Lizenz** (siehe `LICENSE`).
**Gaseous** selbst ist **AGPL-3.0** (Copyright gaseous-project und Mitwirkende);
der LXC lädt die offiziellen Docker-Images zur Laufzeit von Docker Hub.
