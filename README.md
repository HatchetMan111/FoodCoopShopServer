# FoodCoopShop Hofladen – Proxmox LXC Installer

Ein-Klick-Installer für **FoodCoopShop** (Open-Source-Hofladen- und Foodcoop-Management,
AGPL-3.0) als Hofladen-System in einem unprivilegierten Debian-13-LXC auf Proxmox VE.
FoodCoopShop läuft im **offiziellen Production-Docker-Setup** (nginx, PHP 8.5, MySQL 8.4,
Cron, Backup) – Docker-in-LXC, per systemd-Unit `foodcoopshop.service` gestartet.

![Vorschaubild der Web-UI von FoodCoopShop Hofladen](docs/preview.png)

<details>
<summary>Mobile Ansicht (390×844, Loginseite mit Selbstbedienungs-Start)</summary>

![Mobile Ansicht der FoodCoopShop-Anmeldeseite](docs/preview-mobile.png)

</details>

## Ehrlicher Realitätscheck: Wünsche vs. Machbares

FoodCoopShop ist ein Bestell-, Lager-, Guthaben- und Selbstbedienungssystem. Es ist **keine**
Kassensoftware mit deutscher TSE und **kein** Türzugangssystem:

| Gewünschte Funktion | Status | Details |
|---|---|---|
| **QR-Code-Eingang / Türöffnung** | ❌ **nicht möglich** | FoodCoopShop hat keine Zutrittssteuerung und keine QR-Türanbindung. Die Selbstbedienung funktioniert stattdessen über **Code39-Barcodes** (Mitglieds-/Produktkarten), die per Smartphone-Kamera (Quagga: Code39/EAN) oder USB-Scanner gelesen werden. |
| **Barcode-Selbstbedienung / Hofladen** | ✅ **aktiviert** | `FCS_SELF_SERVICE_MODE_FOR_STOCK_PRODUCTS_ENABLED=1` (Testmodus aus), Abholtag-Wahl an, Bankdaten geleert, Foodcoop-Map/Backlink aus, App-Name „Hofladen“. |
| **Bestellungen, Lager, Abrechnung** | ✅ **enthalten** | Produkte, Hersteller, Bestellungen, Abholtage, Guthabenkonto, Banküberweisung, Rechnungen/PDF, Mitgliederverwaltung, de_DE + deutsche Steuersätze. |
| **PayPal-Abrechnung** | ⚠️ **nur Link** | Kein PayPal-Checkout. `--paypal-me <name>` fügt nur einen **PayPal.me-Link** in Rechnungs-E-Mails ein. Bezahlt wird über Guthaben oder Überweisung. |
| **Kartenterminal / sonstiges Bezahlterminal** | ❌ **nein** | Keine Terminal-/SumUp-/PayPal-POS-Anbindung; Kartenzahlung ist Upstream-Baustelle (Issues #1018, #1156). Die **HelloCash**-Integration (SumUp-Terminals) ist nur für Österreich (Registrierkasse) gedacht und braucht ein eigenes HelloCash-Konto samt Zugangsdaten. |
| **Deutsche TSE / KassenSichV** | ❌ **nein** | FoodCoopShop erfüllt **nicht** die deutsche Kassensicherungsverordnung. Für bar-/kartenrelevanten Kassenbetrieb zusätzlich eine zertifizierte Kasse einsetzen; FoodCoopShop dient als Bestell-/Guthaben-/Abrechnungssystem. |
| **QR-Code Guthaben aufladen (GiroCode)** | ⏳ **noch nicht** | Steht im Upstream-`develop`/CHANGELOG unter „unreleased“ (Guthaben per Banking-App-QR aufladen) und ist in der getesteten Version **4.3.1** noch nicht enthalten. |

> Kurz: Alles, was FoodCoopShop real kann, ist eingerichtet. QR-Türzugang, PayPal-Terminal
> und deutsche TSE werden nicht vorgetäuscht und sind nicht Teil dieses Installers.

## Installation (auf dem Proxmox-Host als root)

Genau dieser Befehl wurde live getestet:

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/FoodCoopShopServer/main/install/foodcoopshop.sh)"
```

Mit eigenen Optionen (hinter dem schließenden Anführungszeichen, mit `--`):

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/FoodCoopShopServer/main/install/foodcoopshop.sh)" -- \
  --id 120 --ip 10.120.1.50/24 --gateway 10.120.1.1 \
  --admin-email chef@hofladen.de --paypal-me mein-hofladen \
  --smtp-host smtp.example.de --smtp-user shop@example.de --smtp-from shop@example.de
```

`SMTP_PASS` wird nur per Umgebungsvariable übergeben (nicht in die Shell-History schreiben).

### Wichtige Optionen

| Option | Bedeutung |
|---|---|
| `--id <ctid>` | Container-ID (Standard: nächste freie) |
| `--cores <n>` / `--memory <mb>` / `--swap <mb>` / `--rootfs <gb>` | Ressourcen (Standard: 2 / 2048 / 2048 / 12) |
| `--storage <name>` | Rootfs-Storage (Standard: automatisch; Thin-Pool nur mit 25 % Reserve, sonst `local`) |
| `--ip <ip/cidr>` + `--gateway <ip>` | Statische IP (dringend empfohlen, siehe Stolpersteine) |
| `--port <port>` | HTTP-Port im Container (Standard: `8080`) |
| `--public-url <url>` | Externe URL ohne Trailing-Slash, z. B. `https://hofladen.example.de` (für `App.fullBaseUrl`) |
| `--admin-email <mail>` / `--admin-password <pw>` | Superadmin-Konto (E-Mail Standard `admin@hofladen.local`, Passwort sonst zufällig) |
| `--paypal-me <name>` | PayPal.me-Benutzername **nur für Rechnungs-E-Mails** (kein Checkout) |
| `--payment-methods cashless\|cash\|both` | Standard `cashless` (Guthaben/Überweisung); `both` ist laut Upstream nicht empfohlen |
| `--smtp-host/-port/-user/-from` | SMTP für Rechnungen/Benachrichtigungen; ohne SMTP werden keine Mails versendet |
| `--tz <zone>` | Zeitzone (Standard `Europe/Berlin`) |
| `--non-interactive`, `--yes`, `--force`, `--debug` | Betriebsmodi (siehe `--help`) |

### Was der Installer macht

- Prüft Host-Umgebung, wählt Storage (Thin-Reserve-Regel), lädt Debian-13-Template (passende Architektur).
- Erstellt **unprivilegierten** LXC: `nesting=1,keyctl=1`, `onboot=1` (explizit gesetzt und geprüft), systemd-Unit `foodcoopshop.service`.
- Installiert Docker CE aus dem offiziellen Debian-Repo (Log-Rotation via `daemon.json`).
- Klont `foodcoopshop/foodcoopshop-docker`, baut App-Image (PHP 8.5 + Extensions) und Backup-Image aus dem aktuellen GitHub-Release, startet MySQL 8.4, nginx, Cron, Backup.
- Richtet de_DE + deutsche Steuersätze ein, patcht den Upstream-Seed-Bug aus 4.3.1 abgesichert (siehe Stolpersteine), setzt Hofladen-Defaults, legt Superadmin an und schreibt `admin.credentials` (Rechte 600).
- Prüft `/healthcheck` (HTTP 200) und `/` (HTTP 200/302) und gibt URL, Login, Update-/Status-/Uninstall-Befehle aus.

## Ressourcen

| Ressource | Standard | Minimum | Hinweis |
|---|---|---|---|
| vCPU | 2 | 1 | Erster Build ist CPU-intensiv (PHP-Extensions `intl`, `imagick`) |
| RAM | 2048 MB | 2048 MB | 5 Container (MySQL 8.4, App, Cron, Backup, nginx) |
| Swap | 2048 MB | – | Puffer für Build und MySQL |
| Disk | 12 GB | 8 GB | Nach Build ca. 4,6 GB belegt (Docker-Images + Volume); Backups liegen im Container unter `/var/backups/foodcoopshop-backup` |
| Netzwerk | DHCP oder statisch | – | Statische IP empfohlen; Port 8080 (HTTP, **kein HTTPS**) |
| LXC | unprivileged | – | Docker-in-LXC mit `nesting=1,keyctl=1` |

**Dauer:** Der erste Lauf dauert ca. **20–25 Minuten** (im Live-Test 23 Minuten: PHP-8.5-Image mit `intl`/`imagick` kompilieren, Quellcode `chown`, MySQL-Erststart, Migrationen/Seeds). Updates sind durch den Docker-Build-Cache deutlich schneller (im Live-Test 1,5 Minuten).

## Ersteinrichtung nach der Installation

1. `http://<CT-IP>:8080/` öffnen und mit dem Admin-Login aus der Installer-Ausgabe anmelden.
2. **Admin-Passwort ändern** (Admin-Bereich → „Meine Daten“) und `admin.credentials` sichern/löschen.
3. **Homepage-Verwaltung → Einstellungen**: App-Name/App-E-Mail, ggf. Adresse, Bankdaten (IBAN/BIC/Halter und Zusatzinfos für Guthaben-Überweisungen), Steuersätze prüfen. Die Selbstbedienung ist bereits aktiviert; Foodcoop-spezifische Seed-Texte (Testbank, „Vereinsmitglied“, Abholzeiten) sind geleert.
4. **Hersteller** und **Lagerprodukte** anlegen, Abholtage/Abholzeiten konfigurieren.
5. Optional **SMTP** konfigurieren (`--smtp-*` oder `config/custom_config.php`), sonst schlagen Rechnungs-Mails fehl (die App bleibt nutzbar). SMTP-Passwort steht in `/run/secrets/email_pass` auf dem Host im Ordner `docker/secrets/email_pass.txt`.
6. Selbstbedienung testen: `/selbstbedienung` (angemeldet); Mitglieds- und Produktkarten mit **Code39-Barcodes** drucken. Optional Laufkundschaft-Button (Barzahlung) siehe unten.

### Produkte anlegen, Kunden anlegen und lokal im Markt verkaufen

Ja – sobald ein Produkt **aktiv** ist, sehen und kaufen es Kunden im Shop bzw. im **Selbstbedienungsmodus** direkt im Laden. Es gibt zwei Wege: Kunden mit eigenem Konto (Standard, hier eingerichtet: Guthaben) und – optional – Laufkundschaft über einen gemeinsamen Selbstbedienungs-Kunden (Barzahlung).

#### 1. Produkte einrichten

Reihenfolge im Admin-Bereich:

1. **Hersteller anlegen** (jedes Produkt gehört einem Hersteller):
   - Admin → **Hersteller** → **Neuen Hersteller erstellen** (z. B. „Hofladen“ als eigenen Betrieb).
   - Im Zahnrad-Menü des Herstellers den **Standard-Steuersatz** setzen (z. B. 7 % oder 19 %).
   - Für Ware, die vor Ort im Regal liegt, die **erweiterte Lagerstandsverwaltung** aktivieren.
   - Hersteller-Passwort: über „Passwort vergessen“ auf der Anmeldeseite (braucht funktionierendes SMTP) – oder Produkte direkt als Admin anlegen.
2. **Kategorien** (optional): Admin → **Kategorien**; „Alle Produkte“ existiert bereits.
3. **Produkt anlegen**:
   - Admin → **Hersteller** → beim Hersteller auf **x Produkte** → **Neues Produkt**
   - Name und Beschreibung eingeben, speichern.
   - Danach das Produkt bearbeiten: **Steuersatz**, **Preis** (pro Stück/Einheit oder nach Gewicht), **Einheit/Variante**, **Menge**, **Kategorie**, **Status aktiv**.
   - Wichtig für den Ladenverkauf: **„Lagerprodukt“** aktivieren. Nur aktive Lagerprodukte erscheinen im Selbstbedienungsmodus.
   - Lagerstand: Bei Lagerprodukten kannst du die verfügbare Menge pflegen; sie sinkt bei jedem Selbstbedienungskauf. „Immer verfügbar“ ist eher für Vorbestellware gedacht.
4. **Sichtbarkeit**:
   - Aktive Produkte erscheinen im Shop für **angemeldete Kunden**.
   - Standardmäßig sind Produkte und Preise für anonyme Gäste ausgeblendet (`FCS_SHOW_PRODUCTS_FOR_GUESTS=0`, `FCS_SHOW_PRODUCT_PRICE_FOR_GUESTS=0`). Für einen öffentlichen Schaukasten lässt sich das in den Einstellungen aktivieren.
5. **Karten drucken** (für die Selbstbedienung):
   - **Produktkarten** (Code39): Admin → **Produkte** → Produkte anhaken → **Produktkarten generieren**
   - **Mitgliedskarten** (Code39): Admin → **Mitglieder** → Mitglieder anhaken → Karten generieren

#### 2. Kunden anlegen und Guthaben aufladen

1. Kunden registrieren sich selbst über `/anmelden` → **Registrierungsformular**.
2. Neue Konten sind standardmäßig **inaktiv** (`FCS_DEFAULT_NEW_MEMBER_ACTIVE=0`). Der Admin aktiviert sie unter **Mitglieder**.
3. Bezahlung im Standard-Setup (aktuell `paymentMethods = cashless`): **Guthaben**.
   - Kunde überweist auf das Hofladen-Konto oder zahlt bar beim Betreiber.
   - Der Admin bucht die Einzahlung: **Mitglieder** → auf den Kontostand des Kunden klicken → Aufladung buchen.
   - IBAN/BIC/Halter und Zusatzinfos hinterlegst du vorher unter **Homepage-Verwaltung → Einstellungen**.
4. **SMTP konfigurieren**, sonst funktionieren Passwort-vergessen-Mails (auch für Hersteller) und Benachrichtigungen nicht.

#### 3. So kauft der Kunde lokal im Markt

**Variante A – Kunden mit eigenem Konto (Standard, so ist es eingerichtet):**

1. Im Laden steht ein Tablet oder PC mit Browser auf `http://<CT-IP>:8080/selbstbedienung` (oder der Kunde nutzt sein Handy).
2. Der Kunde meldet sich an: per **Mitgliedskarte scannen** (USB-Barcode-Scanner fungiert als Tastatur) oder mit E-Mail/Passwort.
3. Der Kunde scannt Produktkarten bzw. tippt Produkte an; sie landen sofort im Warenkorb.
4. **Einkauf abschließen** → der Betrag wird vom Guthaben abgezogen, der Lagerstand sinkt, die Ware kann direkt mitgenommen werden.
5. Bei Gewichtsprodukten trägt der Kunde das Gewicht vor dem Abschluss ein.

Wichtig für den Scanner: Ein **USB-Barcode-Scanner funktioniert auch über HTTP im LAN**. Die **Smartphone-Kamera** als Scanner braucht HTTPS (Reverse Proxy), weil der Browser Kamerazugriff nur im Secure Context erlaubt.

**Variante B – Laufkundschaft ohne eigenes Konto (optional, Barzahlung):**

Dafür gibt es in FoodCoopShop den gemeinsamen **Selbstbedienungs-Kunden**. Auf CT 120 ist standardmäßig Variante A eingerichtet; Variante B ist Upstream-Konfiguration und nicht live getestet:

1. Einen Kunden anlegen (lassen) und der Gruppe **„Selbstbedienungs-Kunde“** (Gruppe 2) zuordnen. Die Gruppe wird in der Mitglieder-Oberfläche nur angeboten, wenn `FCS_SEND_INVOICES_TO_CUSTOMERS=1` gesetzt ist; alternativ direkt in der DB setzen:
   ```sql
   UPDATE fcs_customer SET id_default_group = 2 WHERE email = 'laufkundschaft@example.de';
   ```
2. In `/opt/foodcoopshop/docker/config/custom_config.php` im `'app' => [...]`-Block eintragen (bestehende Schlüssel wie `paymentMethods`/`paypalMeUsername` ergänzen, nicht doppelt anlegen):

   ```php
   'selfServiceLoginCustomers' => [
       ['id' => 1, 'label' => 'Hofladen', 'customerId' => 2], // customerId = ID des Selbstbedienungs-Kunden
   ],
   'selfServicePaymentTypes' => [
       ['id' => 1, 'payment_type' => 'Bar', 'payment_text' => 'Bitte an der Kasse bezahlen.'],
   ],
   'selfServiceEasyModeEnabled' => true,
   ```

3. Danach App und Cron neu starten:

   ```bash
   pct exec 120 -- bash -c 'cd /opt/foodcoopshop/docker && docker compose -p foodcoopshop restart foodcoopshop-app foodcoopshop-cron'
   ```

4. Auf der Anmeldeseite erscheint dann ein großer Button **„Hofladen“**: Kunde klickt drauf, wählt Produkte, bestätigt – die Käufe werden als **Bar** unter dem gemeinsamen Konto geführt; das Geld landet in der Kasse/Vertrauenskasse. Mit `selfServiceEasyModeEnabled => true` zeigt der Abschluss einen Zahlungsauswahl-Dialog mit dem Text aus `selfServicePaymentTypes`; ohne diese Option läuft der normale Abschluss.

**Wichtig zur Abgrenzung:** Das ist der Selbstbedienungsmodus für **Lagerprodukte**. Frischware mit Lieferrhythmus läuft weiterhin über **Vorbestellung + Abholtag** im normalen Shop (die Abholtag-Wahl ist aktiviert). Und weiterhin gilt: kein QR-Türzugang, kein Karten-/PayPal-Terminal, keine TSE – Bargeld oder Guthaben ja, Karte/PayPal-Checkout nein.

#### 4. Kurzer Ablauf zum Start

1. Admin-Login auf `http://<CT-IP>:8080/` (Test-Passwort zuerst ändern).
2. SMTP und Bankdaten in den Einstellungen hinterlegen.
3. Hersteller anlegen → erweiterte Lagerstandsverwaltung aktivieren.
4. 1–2 Lagerprodukte anlegen, Preis/Steuer/Menge/Lagerprodukt setzen, aktiv schalten.
5. Testkunde registrieren, aktivieren, Guthaben aufladen.
6. Am Tablet `/selbstbedienung` öffnen und den Kauf einmal durchspielen; optional Produktkarten und Mitgliedskarten drucken.

### Nachträgliche Änderungen an SMTP / PayPal.me / Zahlungsarten

Die Werte stehen im LXC unter `/opt/foodcoopshop/docker/config/custom_config.php` (per Bind-Mount als `/app/config/custom_config.php` im App-Container; bei `--update` erhalten). Nach Änderungen:

```bash
pct exec 120 -- bash -c 'cd /opt/foodcoopshop/docker && docker compose -p foodcoopshop restart foodcoopshop-app foodcoopshop-cron'
```

- `paypalMeUsername`: PayPal.me-Name für Rechnungsmails.
- `paymentMethods`: `['cashless']`, `['cash']` oder `['cashless', 'cash']`.
- SMTP: `EmailTransport.default` (Host, Port, User, Passwort aus `/run/secrets/email_pass`).

## Update, Status, Entfernen

```bash
# Update auf neueste FoodCoopShop-Release (Config, Secrets, Admin, Daten bleiben erhalten)
CTID=120 bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/FoodCoopShopServer/main/install/foodcoopshop.sh)" -- --update

# Status (Container, Service, HTTP, Dienste)
CTID=120 bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/FoodCoopShopServer/main/install/foodcoopshop.sh)" -- --status

# Entfernen inkl. Container-Daten (fragt nach; --yes ohne Rückfrage)
CTID=120 bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/FoodCoopShopServer/main/install/foodcoopshop.sh)" -- --uninstall --yes
```

Das Update merkt sich die Ziel-URL aus `install.env`; mit `--public-url` kann sie beim Update überschrieben werden. Vor dem Update wird – wenn der Backup-Container läuft – ein manuelles Backup unter `/var/backups/foodcoopshop-backup/manual` erstellt (Fehler blockieren das Update nicht).

## Offline-Verhalten, PWA und HTTPS

- **Online-only:** FoodCoopShop hat **keinen Service Worker** (`/sw.js` → 404) und keinen Offline-Cache. Ohne Netzwerk ist keine App-Shell nutzbar; getestet mit Playwright `set_offline(true)` – Navigation schlägt fehl, es gibt keine Offline-Daten/Outbox/Synchronisation.
- **PWA-Bausteine:** `/site.webmanifest` (HTTP 200, `display: standalone`), Icons 192×192 und 256×256 (HTTP 200, PNG), `/apple-touch-icon.png` 180×180, Favicons und `theme-color` sind vorhanden. Das Upstream-Manifest hat aber **leere** `name`/`short_name`, keine `start_url`, kein 512×512-/maskable-Icon und keinen Service Worker. „Zum Home-Bildschirm hinzufügen“ funktioniert auf iOS über das Apple-Touch-Icon; eine vollständige PWA-Installierbarkeit/Offline-Fähigkeit ist das nicht.
- **HTTPS nötig für:** Service Worker/Offline, Kamera-Barcode-Scan im Browser (`getUserMedia` braucht einen Secure Context) und saubere PWA-Installation. `http://<CT-IP>:8080` ist LAN-only; für Internet/Handy-Kamera-Scan einen Reverse Proxy mit TLS (Caddy/nginx) davor setzen und `--public-url https://…` verwenden.
- **Mobile:** Mit realistischem Mobile-User-Agent (FoodCoopShop wählt das Mobile-CSS serverseitig per User-Agent!) passen Startseite und Loginseite bei 320–430 px ohne horizontales Scrollen; Desktop wurde 768–1920 px geprüft.

## Stolpersteine & bekannte Einschränkungen

- **Upstream-Bug in FoodCoopShop 4.3.1 (gepatcht):** `config/Seeds/InitDataSeed.php` enthält im Release ein überzähliges Komma (`…,3500),` vor `";`) → SQL-Syntaxfehler 1064 beim Seed. Ohne Fix fehlen alle FCS-Konfigurationen und die Startseite liefert HTTP 500. Der Installer patcht genau dieses Muster idempotent im App-Container, bevor er `InitDataSeed` ausführt, und prüft die Anzahl der Konfigurationen (`>= 40`).
- **Migrationen brauchen `--no-lock`:** Der Release-Code in `/app` gehört absichtlich `root` (nur Schreibordner gehören `application`). Ohne `--no-lock` scheitert der optionale Schema-Dump-Lock mit `Permission denied` und die Migration bricht ab. Der Installer nutzt bei Erstinstallation und Update `--no-lock`.
- **Erster Build dauert:** PHP-Extensions werden im Container kompiliert; nicht abbrechen, wenn einige Minuten nur Compiler-Ausgaben laufen.
- **DHCP-IP kann sich ändern:** `App.fullBaseUrl` wird auf die Installations-URL gesetzt. Bei DHCP-Wechsel stimmen Links in Mails nicht mehr; deshalb `--ip`/`--gateway` nutzen oder beim Update `--public-url` mitgeben. (Beim getesteten Host vergab DHCP bei jedem Neuaufbau eine andere Adresse.)
- **Kein HTTPS:** Standardzugang ist HTTP im LAN. Nicht direkt ins Internet stellen; Reverse Proxy davor, `--public-url` setzen.
- **Docker-in-LXC:** Unprivilegierter Container mit `nesting=1,keyctl=1`; Docker-Socket im CT entspricht Root im CT – CT-Zugriff schützen.
- **Backups wachsen im Container:** `/var/backups/foodcoopshop-backup/{daily,weekly,monthly,manual}` liegt im 12-GB-Rootfs. Regelmäßig Proxmox-Backup/Snapshot des CT machen und Backup-Größe prüfen.
- **PayPal/Karten/TSE:** siehe Realitätscheck oben – keine eingebaute Kartenzahlung, kein PayPal-Checkout, keine deutsche TSE; HelloCash nur Österreich (separates Konto nötig).
- **Zahlungsarten `both`:** von Upstream nicht empfohlen; Standard ist `cashless`.
- **Standard-SMTP ist ungültig:** `smtp.invalid` als Platzhalter; ohne echte SMTP-Konfiguration werden keine Mails zugestellt.
- **Test-Login:** Bei der Live-Installation wurde bewusst ein einfaches Admin-Passwort gesetzt – sofort ändern.

## Sicherheit & Backup

- Zugangsdaten: `/opt/foodcoopshop/admin.credentials` (600) und `/opt/foodcoopshop/docker/secrets/*.txt` (644, für PHP-FPM-UID 1000 lesbar; nur für Root im CT bestimmt).
- Vor Updates/Änderungen Snapshot oder Proxmox-Backup des CT anlegen; Update legt zusätzlich ein manuelles DB-/Datei-Backup an.
- Admin-Passwort nach der ersten Anmeldung ändern; unnötige Ports nicht veröffentlichen; Proxmox-Firewall/VLAN nutzen.
- Für öffentlichen Betrieb: TLS-Reverse-Proxy, `--public-url https://…`, sichere Admin- und SMTP-Passwörter, Backups extern sichern.

## Tests & Live-Nachweis

### Mock-Harness (lokal, ohne Proxmox)

- `bash harness/run.sh`: **Host-Tests 157/157 bestanden**, **Inner-Tests 120/120 bestanden**, Gesamt grün.
- `bash -n install/foodcoopshop.sh install/foodcoopshop-inner.sh`: syntaktisch sauber; `shellcheck` ohne Fehler/Warnungen (nur Info-Hinweise).
- Abgedeckt u. a.: Storage-/Thin-Reserve-Auswahl, Template-Architektur, CT-ID-Kollision, alle Aufrufformen der Einzeiler, statische IP, Validierungsfehler, Update/Status/Uninstall, `--force`, fremde CTs, Healthcheck-Fehler, Seed-Patch, `--no-lock`, Update-Erhalt von Config/Secrets/Admin, PayPal/SMTP, Seed-Fehlerabbruch.

### Live-Test auf ProxSmartHome (veröffentlichter GitHub-One-Liner)

- **Datum:** 2026-12-26
- **Host:** ProxSmartHome (`root@10.120.1.11`), PVE `pve-manager/9.1.1/42db4a6cf33dac83`, Kernel `6.17.2-2-pve`
- **Getesteter Stand:** Commit `3347fa8` (Installer-Skripte; danach nur README/Doku und der Laufzeit-Hinweistext im Installer, keine Logikänderung)
- **Container:** CT **120** `foodcoopshop`, unprivileged, `nesting=1,keyctl=1`, `onboot=1`, 2 vCPU, 2048 MB RAM, 2048 MB Swap, 12 GB auf `local`, DHCP → **10.120.1.216**
- **URL:** `http://10.120.1.216:8080/` (Port 8080, HTTP im LAN, kein HTTPS)
- **Erstinstallation:** veröffentlichter One-Liner mit `--non-interactive --id 120 --admin-email admin@hofladen.local --admin-password … --paypal-me hofladen-test --payment-methods cashless` → **Exit 0**; Dauer ca. **23 Minuten** (22:30:23–22:53:31). Upgrade-Hinweis: FoodCoopShop 4.3.1; Upstream-Seed-Fix angewendet; 59 Konfigurationen, 1 Superadmin; 5 Dienste healthy; `/healthcheck` 200, `/` 200, `/anmelden` 200.
- **Reboot-Test:** `pct reboot 120` um 22:58:19 → Status `running`, `/healthcheck` 200 nach wenigen Sekunden (Gesamt inkl. SSH 34 s), IP unverändert `10.120.1.216`, `foodcoopshop.service` active, alle 5 Container healthy. UI-Check danach erneut grün.
- **Update-Test:** veröffentlichter One-Liner mit `CTID=120 … -- --update` → **Exit 0** (Dauer 1,5 min). Version bleibt 4.3.1; manuelles Backup vor Update unter `/var/backups/foodcoopshop-backup/manual` erstellt (`db_2026-12-26_22-02.sql.zst`, `files_2026-12-26_22-02.tar.zst`). SHA-256 von `admin.credentials`, `install.env`, `custom_config.php`, `credentials.php` und allen 5 Secret-Dateien **vor/nach Update identisch**; DB weiterhin 59 Konfigurationen / 1 Kunde; Admin-Login und UI-Check danach grün.
- **Status-Test:** veröffentlichter One-Liner mit `CTID=120 … -- --status` → **Exit 0**, Zustand running, Service active, Health 200, Startseite 200, 5 Dienste running.
- **Disk nach Installation/Update:** 4,6 GB von 12 GB belegt (41 %).
- **Nachtrag 27.12.2026:** Installer leert zusätzlich `FCS_BANK_ACCOUNT_DATA` (österreichischer Testbank-Seed) sowie die Foodcoop-Seed-Texte `FCS_REGISTRATION_INFO_TEXT`, `FCS_RIGHT_INFO_BOX_HTML` und `FCS_DELIVERY_DETAILS_FOR_MANUFACTURERS`; auf CT 120 per SQL nachgezogen. Mock-Harness danach 157 Host-/123 Inner-Tests grün; keine weitere Logikänderung.

### UI-Check (Playwright/Chromium gegen die Live-Instanz)

`python3 harness/ui_check.py --base http://10.120.1.216:8080 --email admin@hofladen.local --password … --save-previews`

- Ergebnis: **22 bestanden, 0 fehlgeschlagen, 7 Warnungen** (alle Warnungen betreffen Upstream-PWA/Offline, siehe unten).
- Geprüft: Startseite 200 + Inhalt, Loginseite 200, Login- und Registrierungsformular, Admin-Login, `/admin` 200 + „Abmelden“, `/admin/configurations` 200 + „Selbstbedienungs-Modus“, `/selbstbedienung` (angemeldet) 200, keine JS-Konsolenfehler.
- **Mobile:** 320, 360, 375, 390, 414, 430 px (mit iPhone-User-Agent, damit FoodCoopShop serverseitig das Mobile-CSS ausliefert) auf `/` und `/anmelden`: kein horizontales Scrollen, Layout-Viewport bleibt bei der Gerätebreite, keine Inputs < 16 px, keine überlaufenden Bedienelemente.
- **Desktop:** 768, 1024, 1280, 1440, 1920 px auf `/`: kein horizontaler Überlauf. Admin-Einstellungen (`/admin/configurations`) sind desktop-orientiert und brauchen ca. 1430 px Breite (bei 1440 px passt es; bei 768 px horizontales Scrollen – Upstream-UI).
- **Screenshots visuell geprüft** bei 320, 390, 768 und 1440 px. `docs/preview.png` (1440×900, echtes Admin-Dashboard) und `docs/preview-mobile.png` (390×844, Loginseite mit Selbstbedienungs-Start) liegen im Repo.
- **PWA-Status:** `/site.webmanifest` 200 (`display: standalone`), Icons 192×192 und 256×256 laden per HTTP 200 als PNG, `/apple-touch-icon.png` 180×180 vorhanden, `theme-color` + Viewport-Meta gesetzt. **Einschränkungen (Upstream):** Manifest ohne `name`/`short_name`/`start_url`, kein 512×512-/maskable-Icon, `/sw.js` 404, kein Service Worker.
- **Offline-Test:** `navigator.serviceWorker.getRegistrations()` = 0; mit Playwright `set_offline(True)` schlägt die Navigation auf `/anmelden` fehl (keine App-Shell, keine Offline-Daten, keine Synchronisation) → **online-only**. Volle PWA-Installierbarkeit und Offline brauchen HTTPS (Reverse Proxy) plus eigenen Service Worker; das ist in FoodCoopShop nicht enthalten.


## Lizenz

- Installer-Skripte und Doku: **MIT** (siehe `LICENSE`).
- FoodCoopShop selbst: **AGPL-3.0** (Upstream: https://github.com/foodcoopshop/foodcoopshop, Docker-Setup: https://github.com/foodcoopshop/foodcoopshop-docker).
