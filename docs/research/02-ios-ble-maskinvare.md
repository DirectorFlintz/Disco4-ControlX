# 02 – iOS, BLE og maskinvare for Discovery Control X

Prosjekt: Discovery Control X (native iPhone-app i Swift/SwiftUI/Core Bluetooth) for Land Rover Discovery 4 (L319), MY2016.
Dato for research: 2026-12-10.

**Merking av påstander**
- **DOKUMENTERT**: står i primærkilde (produsentdatablad, Apple- eller Espressif-dokumentasjon, verkstedmanual).
- **SANNSYNLIG**: står i sekundærkilde (forum, forhandler, tredjepartsbibliotek), eller er en primærkilde for nærliggende modell/år.
- **HYPOTESE**: egen vurdering eller beregning basert på kildene. Må verifiseres.
- **UKJENT**: ikke funnet eller ikke verifisert.

Kildehenvisninger står som `[K12]`. Full URL står i «Kildeliste» nederst.

---

## Sammendrag og anbefaling

**Transport mot iPhone: BLE GATT, ikke Classic SPP.**
- iOS gir ikke tredjepartsapper tilgang til Bluetooth Classic SPP. Classic-tilbehør krever MFi og iAP2 via External Accessory. Billige SPP-kloner av ELM327 virker derfor ikke på iOS. [DOKUMENTERT; K9, K10, K11]
- BLE-adaptere krever ingen MFi. De brukes direkte med Core Bluetooth. [DOKUMENTERT; K10, K21]

**Fase 1 – kommersiell adapter (kan starte nå):**
- **OBDLink CX** er primærvalget for app-utvikling. BLE 5.1, dokumentert GATT (service `FFF0`, notify `FFF1`, write `FFF2`), STN-kommandosett og under 1 mA i BatterySaver. Pris $79.95. **Begrensning: bare HS-CAN (pinne 6/14), ikke MS-CAN.** [DOKUMENTERT; K1, K2]
- **vLinker MC+ (BLE 4.0-utgaven)** er tilleggsvalget for tidlige MS-CAN-forsøk. Den oppgir HS/MS/SW-CAN og ELM327/STN-kompatibilitet. Pris ca. $67–€94. GATT-UUID-er er bare SANNSYNLIGE. [K14, K15]
- **OBDLink MX+** har MS-CAN, men er Classic BT og MFi. App Store-distribusjon krever godkjenning fra OBDLink. Den egner seg derfor dårlig for en egen app. [DOKUMENTERT; K3, K10]

**Fase 2 – egen ESP32-gateway:**

| Valg | Anbefaling | Hovedgrunn |
|---|---|---|
| MCU | **ESP32-C6** (modul ESP32-C6-WROOM-1-N8) | 2 TWAI-kontrollere (HS-CAN og MS-CAN samtidig), BLE 5.3 med NimBLE, 34 µA light sleep med BLE (32 kHz-krystall), LP-core og vekking via LP GPIO, ingen TWAI-errata, Secure Boot v2 (RSA/ECDSA) og XTS-AES flash encryption |
| CAN-transceiver | **TCAN1042HGV-Q1** (eller TCAN1042V-Q1), én per buss | AEC-Q100, VIO 3,3 V, ±58 V bus fault (H: ±70 V), standby med remote wake (WUP) på RXD, VCC kan slås av i standby |
| Alternativ transceiver | TCAN1043A-Q1 | Mates fra batteriet, 18 µA i sleep, INH-utgang kan slå av hele forsyningen |
| Strøm | Sikring, P-FET (eller LM74700-Q1) mot revers polaritet, TVS SMCJ26A (SM8S26A for full load dump), **LMR36506-Q1** buck 3,3 V (4 µA Iq), **TPS7B81-Q1** 5 V LDO med EN for transceiver-VCC | Lav hvilestrøm og tåler bil-transienter |
| Vekking | Spenningsmåling (ADC) og CAN-WUP fra transceiver til LP GPIO | TWAI er ikke vekkekilde på C6 |
| Firmware | **ESP-IDF v6.1.x** (v6.1.1), nytt TWAI-API (`esp_twai.h`, `esp_twai_onchip.h`, `twai_new_node_onchip()`), NimBLE | v6.1 er «In Service». Legacy `driver/twai.h` er deprecated i v6.0. |
| Mål for hvilestrøm | ≤ 1 mA totalt, helst ≤ 0,3 mA | OEM-krav ca. 100 µA per ECU. D4 totalt < 30 mA. |

**Viktigste begrensninger i Core Bluetooth i bakgrunnen:**
1. Skann i bakgrunnen krever eksplisitte service UUID-er. `AllowDuplicates` ignoreres, og skanneintervallet øker. [DOKUMENTERT; K21, K22]
2. Appen får ca. 10 s per vekking. Design sesjonsbasert. [DOKUMENTERT; K21]
3. Et ventende `connect()` får aldri timeout. Dette er mønsteret for «koble til automatisk når jeg setter meg i bilen». [DOKUMENTERT; K28]
4. Etter **force quit** relauncher iOS ikke appen. Unntak fra iOS 26: apper som bruker **AccessorySetupKit**. [DOKUMENTERT; K23, K24]
5. Bruk state restoration (`CBCentralManagerOptionRestoreIdentifierKey`, `willRestoreState`). [DOKUMENTERT; K21, K23]
6. Gatewayen må følge Apples regler for connection parameters (ADG R32, kapittel 57). [DOKUMENTERT; K26]

**Anbefalt rekkefølge:**
1. Bygg appen mot OBDLink CX bak et transport-abstraksjonslag.
2. Kartlegg MS-CAN med vLinker MC+ og/eller CANable + SavvyCAN på Mac.
3. Bygg ESP32-C6-gatewayen med egen binær GATT-protokoll (eventuelt L2CAP CoC) og AccessorySetupKit.

[HYPOTESE, basert på kildene over]

---

## A. iOS og Bluetooth

### A.1 BLE GATT mot Classic SPP

**Generelle fakta**
- iOS støtter OBD-adaptere over BLE, Wi-Fi og MFi. Adaptere med Classic Bluetooth 1.x–3.x uten MFi virker ikke. [SANNSYNLIG; K9]
- External Accessory-rammeverket gjelder MFi-tilbehør over Lightning/30-pin eller Bluetooth. [DOKUMENTERT; K11]
  - Det er produsenten av MFi-tilbehøret som bestemmer hvilke tredjepartsapper som får kommunisere med det. [DOKUMENTERT; K11]
  - Appen må deklarere protokollstrengen i `UISupportedExternalAccessoryProtocols`. [DOKUMENTERT; K11]
- Apples FAQ, sitert i developer-forum:
  - App-utvikleren trenger ikke MFi-medlemskap.
  - Produsenten må registrere appens bundle ID og PPID før appen sendes til App Store.
  - Utviklingsbygg trenger bare protokollstrengen.

  [DOKUMENTERT via sitat; K10]
- OBDLink MX+ bruker SPP på Android/Windows og iAP2 på iOS (MFi). [SANNSYNLIG; K12, K3]
- BLE-apper må ha `NSBluetoothAlwaysUsageDescription` i Info.plist. Hvis deployment target er under iOS 13, trengs også `NSBluetoothPeripheralUsageDescription`. [DOKUMENTERT; K30]

**Hvorfor SPP-kloner ikke virker:** De fleste billige «ELM327 Bluetooth»-adaptere har Classic SPP og ingen MFi-brikke. iOS gir ingen API for generisk RFCOMM/SPP. Uten MFi-autentisering og iAP2 ser appen ikke adapteren. [SANNSYNLIG; K9, K11]

**Konsekvens for prosjektet:**
- Bruk bare BLE-adaptere, eller MFi-adaptere som produsenten godkjenner.
- Egen gateway skal være BLE GATT-peripheral.

[HYPOTESE]

### A.2 Kommersielle adaptere

| Adapter | iOS-transport | GATT service | Notify/lese | Skrive | Kommandosett | MS-CAN (pinne 3/11) | Hvilestrøm | Pris |
|---|---|---|---|---|---|---|---|---|
| **OBDLink CX** | BLE 5.1 only | `FFF0` | `FFF1` (notify) | `FFF2` (write og write without response) | STN2310 (AT + ST) | **Nei**, bare HS-CAN og ISO/KWP | < 1 mA (BatterySaver), 55 mA i drift | $79.95 |
| **OBDLink MX+** | Classic BT 3.0, MFi/iAP2 (External Accessory) | ikke relevant | – | – | STN2255/2256 (AT + ST) | **Ja**, og SW-CAN | 2 mA, 62 mA i drift | $139.95 (eBay.de ca. €120) |
| **Vgate iCar Pro BLE 4.0** | BLE 4.0 (dual med BT 2.0) | `18F0` | `2AF0` | `2AF1` | ELM327-klon | UKJENT | UKJENT | UKJENT |
| **vLinker MC+ (BLE)** | BLE 4.0 | `E7810A71-73AE-499D-8C15-FAA9AEF0C3F2` (annonserer `18F0`) | `BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F` (read/write/notify) | samme | «ELM327/ELM329 AT + STN ST-kompatibel» | **Ja** (HS/MS/SW-CAN) | ca. 3 mA, 51 mA i drift | $66.99 (Vgate) / ca. €94 (Fruugo) |
| **vLinker FS** | MFi (Classic) | – | – | – | ELM/STN-kompatibel | Ja, automatisk HS/MS-bytte | UKJENT | UKJENT |
| **Veepeak OBDCheck BLE/BLE+** | BLE på iOS, Classic på Android | `FFF0`, og/eller Microchip transparent `49535343-FE7D-4AE5-8FA9-9FAFD205E455` | `FFF1`, eller chars under Microchip-tjenesten (se merknad) | `FFF2` | ELM327-klon | UKJENT | UKJENT | ca. $63 (Newegg) |
| **PLX Kiwi 3** | BLE 4.1 | `E47C8027-CCA1-4E3B-981F-BDC47ABEB5B5` (annonsert), og `B2E7D564-C077-404E-9D29-B547F4512DCE` | `48CBE15E-642D-4555-AC66-576209C50C1E` (write/indicate/notify) | `1CCE1EA8-BD34-4813-A00A-C76E028FADCB` (write-only), `DB96492D-CF53-4A43-B896-14CBBF3BF4F3` (write) | ELM327-kompatibel | UKJENT (SW-CAN oppgitt) | UKJENT | $69.99–$99.99 |
| **Carista** | BLE | UKJENT | UKJENT | UKJENT | UKJENT | UKJENT | UKJENT | UKJENT |
| **WiCAN OBD** (meatPi, ESP32-C3) | BLE | `FEE0` | `FEE1` (read/write/notify) | `FEE1` / `FEE3` | ELM327-emulering | Nei (én TWAI) | Sleep ved < 13,1 V | UKJENT |
| **WiCAN Pro** (ESP32-S3 + OBD-IC) | BLE/Wi-Fi | UKJENT (se K66) | – | – | ELM327 | **Ja** (MS-CAN, SW-CAN, J1850, K-line) | 2,8 mA (cnx) / < 1 mA (README) | ca. $80 |

**Kilder og merking per rad**
- **OBDLink CX:**
  - Service-, notify- og write-UUID-er er DOKUMENTERT [K1].
  - Det samme gjelder FEF5 (intern), 180A (Device Information), MTU opptil 247, ingen queued writes, bonding bare de første 5 minuttene etter oppstart med PIN 123456, og HS-CAN på pinne 6/14 og ISO/KWP på 7/15 [K1].
  - Pris og strømforbruk: DOKUMENTERT [K2]. «STN2310 OBD to BLE w/ support for HS CAN and ISO/KWP»: DOKUMENTERT [K5].
- **OBDLink MX+:** DOKUMENTERT [K3]. App-kompatibilitet (FORScan Lite, Car Scanner, OBD Fusion, BimmerCode, Carista m.fl.): DOKUMENTERT [K4].
- **Vgate iCar Pro:** SANNSYNLIG [K13]. Firmware eldre enn v4.1.02 har feil med CAN extended addressing: SANNSYNLIG [K9].
- **vLinker MC+:**
  - UUID-ene er SANNSYNLIGE [K14].
  - Protokoller, ELM/STN-kompatibilitet og pris $66.99 er DOKUMENTERT fra Vgate [K15].
  - 3 mA i sleep og ELM327 V2.2 er SANNSYNLIG fra forhandleroppføringer [K15b].
  - På iOS kobler man til BT4.0-utgaven inne i appen, ikke i Innstillinger: DOKUMENTERT [K15].
  - Kommandoen for å bytte til MS-CAN er UKJENT.
- **vLinker FS:** at den er MFi med HS/MS-bytte er SANNSYNLIG [K9].
- **Veepeak:**
  - UUID-ene er SANNSYNLIGE [K14b].
  - Merknad: vi fikk ikke verifisert den nøyaktige char-UUID-en for Microchip-tjenesten. K14b oppgir `49535343-6DAA-4D02-ABF6-19569ACA69FE` og `49535343-ACA3-481C-91EC-D85E28A60318`. Les dem ut med nRF Connect på fysisk enhet.
  - At adapteren kobles i appen og ikke i Innstillinger, er SANNSYNLIG [K17].
- **Kiwi 3:** UUID-ene er SANNSYNLIGE [K14c]. BLE 4.1, pris og protokoller er SANNSYNLIG [K16]. Chippen er UKJENT. Forhandlere oppgir «ELM327»/«PLXKiwi V2.0».
- **Carista:** Carista-appen virker med OBDLink og Kiwi3. Car Scanner anbefaler Kiwi 3, Viecar, Vgate, Carista, LELink og Veepeak (SANNSYNLIG; K9). Selve adapterens GATT er UKJENT.
- **WiCAN:** service `FEE0` og chars `FEE1`/`FEE3` er DOKUMENTERT i firmware-kildekoden (`main/ble.c`) [K66]. Hvilken char som har notify er SANNSYNLIG ut fra koden. Sleep-standard 13,1 V er DOKUMENTERT [K67]. WiCAN Pro er SANNSYNLIG [K68].

**Gatt-tips (OBDLink CX):**
- iOS sin maksimale ATT MTU var historisk 185. Les alltid `peripheral.maximumWriteValueLength(for: .withoutResponse)` og del opp skrivinger i biter. [DOKUMENTERT; K1]
- Bruk aldri «long/queued write». [DOKUMENTERT; K1]

**Andre Land Rover-spesifikke verktøy:** IIDTool BT/Pro har BLE («Bluetooth Smart») og en egen app (IIDControl). Protokollen er proprietær og lukket, og verktøyet er ikke en generell adapter for egen app. [SANNSYNLIG; K69]

### A.3 Kommandoer for monitorering og MS-CAN

**ELM327** [DOKUMENTERT; K7]
- `AT MA` gir monitor all. `AT CSM0/1` slår silent monitoring av/på. Standard er CSM1, som gir ingen ACK.
- `AT SH xyz` / `AT SH xxyyzz` setter header. `AT CP hh` setter priority-byte for 29-bit.
- `AT CRA hhh` / `AT CRA hhhhhhhh` setter receive-filter. `AT CF`/`AT CM` setter filter/mask.
- Protokoll **B** = USER1 CAN, 11-bit, 125 kbaud som standard (endres med `AT PP 2C/2D`).
- Sendebufferen er 512 byte. Ved for mye trafikk kommer `BUFFER FULL`. Reduser med `AT H0`, `AT S0` eller filtre.

**Viktig: kabling:**
- En generisk ELM327 har bare én CAN-transceiver på pinne 6/14. `AT SP B` på 125 kbit/s ser derfor HS-bussen, ikke MS-CAN på pinne 3/11.
- MS-CAN krever en adapter som fysisk kobler pinne 3/11 (MX+, MC+, WiCAN Pro).

[HYPOTESE, bygger på K1, K6, K7, K18]

**Linux `can327`:** dokumentasjonen bekrefter at `BUFFER FULL` avbryter monitoreringen, og at kloner kan oppgi feil versjon. [DOKUMENTERT; K8]

**STN / OBDLink (ST-kommandoer)** [DOKUMENTERT; K5]
- Monitorering:
  - `STMA` (monitor all) og `STM` (monitor med filtre). `ATMA` er deprecated på STN.
  - `STFPA` legger til pass-filter. `STCMM 0/1/2` velger CAN monitor mode. 0 = silent (standard), 1 = sender ACK.
- Sending: `STPX` sender en arbitrær melding. `STCSEGR`/`STCSEGT` styrer segmentering.
- Søvn: `STSLVL`, `STSLU` og `STSLX` styrer søvn og vekking (bl.a. på spenning).

**OBDLink MS-CAN-protokoller** [DOKUMENTERT; K6]
- `STP 51` = ISO 11898, 11-bit, 125 kbit/s.
- `STP 52` = ISO 11898, 29-bit, 125 kbit/s.
- `STP 53` = ISO 15765, 11-bit, 125 kbit/s.
- `STP 54` = ISO 15765, 29-bit, 125 kbit/s.
- HS-CAN er `STP 31`–`36`. SW-CAN er `STP 61`–`64`.

**Gjelder vLinker MC+:** om den støtter `STP 53` (STN-kompatibel) er UKJENT.

### A.4 CAN-busser i Discovery 4 (relevant for valg av adapter)

**Pinner i diagnosekontakten**
- I D4 MY2011-koblingsskjemaet (VIN fra 551545) ligger diagnosekontakten C0040-3/11 i avsnittet «CAN bus – medium speed» og C0040-6/14 i «CAN bus – high speed».
- C0040-16 mates via sikring 66P. C0040-4/5 er jord.
- [DOKUMENTERT for MY2011; K19b. SANNSYNLIG for MY2016]
- Samme pinner for L319 står i 418-00 [K18]. AutoPi viser samme pinout [K20].

**Hastigheter:** HS-CAN 500 kbit/s og MS-CAN 125 kbit/s, begge ISO 11898. [SANNSYNLIG for D4, DOKUMENTERT for LR3; K19]

**Moduler** (LR3-manualen) [SANNSYNLIG for D4; K19]
- MS-bussen: IHU, klimaanlegg (HVAC), fuel burning heater, PDC, TPMS og CJB.
- HS-bussen: blant annet ABS, transmisjon (TCM), transfer box, AFS, memory, BBuS, regnsensor og CJB.

**Konsekvens:**
- Funksjoner som klima, parkeringsvarmer og TPMS ligger sannsynligvis på MS-CAN. Da trengs MS-CAN-støtte i fase 1 eller fase 2.
- OBDLink CX alene dekker ikke dette.

[HYPOTESE]

---

## B. Core Bluetooth i bakgrunnen

### B.1 Bakgrunnsmodusen `bluetooth-central`

**Hva modusen tillater** (Info.plist `UIBackgroundModes` → `bluetooth-central`) [DOKUMENTERT; K21]
- Systemet vekker appen for delegate-hendelser: tilkobling, frakobling, notifications og skann-treff.
- I bakgrunnen ignoreres `CBCentralManagerScanOptionAllowDuplicatesKey`. Flere treff fra samme enhet blir slått sammen til ett.
- Skanneintervallet øker i bakgrunnen. Discovery tar derfor lengre tid.
- Appen har omtrent 10 sekunder per vekking. Apple anbefaler sesjonsbasert design: gjør jobben, og la appen suspendere igjen.

**Skanning:**
- Bakgrunnsskann krever en eksplisitt liste med service UUID-er. `scanForPeripherals(withServices: nil)` finner ingenting i bakgrunnen. [DOKUMENTERT; K22]
- Konsekvens for egen gateway: annonser en **egen 128-bit service UUID** i advertising-pakken (ikke bare i scan response).

  [HYPOTESE; bygger på K22, K26]

**Tilkobling uten skanning:**
- `connect(_:options:)` får **aldri timeout**. [DOKUMENTERT; K28]
- Det anbefalte mønsteret for bil:
  1. Lagre `peripheral.identifier`.
  2. Ved oppstart eller restore: kall `retrievePeripherals(withIdentifiers:)` og så `connect()`.
  3. iOS kobler til når adapteren dukker opp, også i bakgrunnen.

  [SANNSYNLIG; K21, K28]
- `CBConnectPeripheralOptionEnableAutoReconnect` (iOS 17+) lar systemet koble til igjen automatisk når linken faller. Hendelsen rapporteres via `didDisconnectPeripheral:timestamp:isReconnecting:error:`. [DOKUMENTERT; K29]

**Feilkilde:** Lesing og skriving kan feile hvis appen ikke er i forgrunnen og ikke har rett til å kjøre i bakgrunnen. [DOKUMENTERT; K26]

### B.2 State preservation og restoration

- Opprett `CBCentralManager` med `CBCentralManagerOptionRestoreIdentifierKey`. `centralManager(_:willRestoreState:)` kalles før `centralManagerDidUpdateState`. [DOKUMENTERT; K21]
- Systemet bevarer pågående skann (med service-liste), ventende tilkoblinger og abonnementer (notify). [DOKUMENTERT; K21]

**TN3115 (revidert 2025-09-15 for iOS 26): når relaunches appen?** [DOKUMENTERT; K23]

| Hendelse | Relaunch? |
|---|---|
| Appen fjernet fra minnet av systemet | Ja |
| Appen krasjet | Ja |
| **Brukeren force-quit appen** | **Nei.** Fra iOS 26: ja, men bare for apper som bruker AccessorySetupKit (note 5) |
| Bluetooth av/på i Innstillinger | Nei |
| Bluetooth av/på i Control Center | Ja. Fra iOS 26 bare for AccessorySetupKit-apper (note 5) |
| Flymodus | Ja (note 3). Fra iOS 26 bare for AccessorySetupKit-apper (note 5) |
| Omstart av telefonen | Ja, men først etter første opplåsing |

- Relaunch skjer bare når appen venter på en konkret hendelse (pending connect, notify, skann). [DOKUMENTERT; K23]
- Apple DTS bekrefter at force quit ikke gir relaunch, med mindre appen bruker AccessorySetupKit på iOS 26+. [DOKUMENTERT; K24]

**AccessorySetupKit (iOS 18+)** [DOKUMENTERT; K25]
- Gir systemstyrt paring og oppsett uten den generelle Bluetooth-tillatelsesdialogen.
- Info.plist-nøkler: `NSAccessorySetupKitSupports` (Bluetooth), `NSAccessorySetupBluetoothServices`, `NSAccessorySetupBluetoothNames` og `NSAccessorySetupBluetoothCompanyIdentifiers`.

**Konsekvens:**
- Bruk AccessorySetupKit for gatewayen i fase 2.
- For kommersielle adaptere med kjent service UUID (f.eks. `FFF0`) kan AccessorySetupKit trolig også brukes. Det forutsetter at UUID-en ligger i advertising-pakken. Dette er UKJENT per adapter.

[HYPOTESE]

### B.3 Energibruk og gjennomstrømning

**Gjennomstrømning** (Apple DTS) [DOKUMENTERT; K27]
- Tiltak: write without response, stor MTU, Data Length Extension (DLE), 15 ms intervall, 2M PHY, eventuelt L2CAP.
- Eksempel: 5 × 242 B per 15 ms ≈ 80 kB/s.
- iOS 15 forhandlet MTU 527, og iOS 16.1+ opptil 512. [SANNSYNLIG; forumrapporter i K27]

**Beregning for HS-CAN** [HYPOTESE]
- En 11-bit-ramme med 8 byte data er ca. 111–130 bit med stuffing. Det gir maks ca. 3 800–4 500 rammer/s ved 100 % last.
- Ved typisk 30–50 % last blir det ca. 1 500–2 000 rammer/s.
- ASCII-format (ELM, ca. 28 B/ramme) gir ca. 56 kB/s. Det overstiger det billige adaptere klarer, og gir `BUFFER FULL`.
- Binært format (ca. 16 B/ramme med tidsstempel) gir ca. 32 kB/s. Det går, men gir lite margin for to busser.
- Derfor: filtrer og aggreger i gatewayen (ID-filter, change detection, nedsampling).

**Energi i iPhone** [HYPOTESE]
- Hver notification i bakgrunnen kan vekke appen. En kontinuerlig strøm i bakgrunnen koster batteri.
- La gatewayen bufre og sende sammendrag. Appen henter detaljer i forgrunnen.

### B.4 Connection parameters og MTU (Accessory Design Guidelines R32 Update 1, kap. 57)

**Regler for connection parameters** [DOKUMENTERT; K26]
- Peripheral latency ≤ 30.
- Supervision timeout 6–18 s.
- Interval Min ≥ 15 ms, ≤ 2 s og et multiplum av 15 ms.
- Interval Max ≥ Interval Min + 15 ms, eller Min = Max = 15 ms.
- Interval Max × (latency + 1) ≤ 6 s.
- Supervision timeout > Interval Max × (latency + 1) × 3.
- HID kan få 11,25 ms. 15/15 ms kan bli 30 ms på enkelte enheter.

**Utdatert kilde:** QA1931 (2017) oppgir andre grenser (2–6 s supervision timeout). Bruk ADG. [DOKUMENTERT; K26b]

**DLE og MTU** [DOKUMENTERT; K26]
- Støtt DLE med 251 byte. Gjør DLE før MTU-utvekslingen.
- iOS ber om optimal MTU, og tilbehøret skal svare med en verdi ≥ den forespurte.

**Advertising** [DOKUMENTERT; K26]
- 20 ms i de første 30 sekundene.
- Deretter et av intervallene 152,5 / 211,25 / 318,75 / 417,5 / 546,25 / 760 / 852,5 / 1022,5 / 1285 ms.

**Andre krav** [DOKUMENTERT; K26]
- Implementer Device Information Service (`180A`).
- Ikke krev pairing for discovery.

**Forslag til parametre for gatewayen** (utledet fra reglene) [HYPOTESE]

| Modus | Min | Max | Latency | Timeout | Kontroll |
|---|---|---|---|---|---|
| Strømming | 15 ms | 15 ms | 0 | 6 s | 6 s > 0,045 s |
| Tomgang, tilkoblet | 180 ms | 195 ms | 4 | 6 s | 195 × 5 = 975 ms ≤ 6 s, og 6 s > 2,9 s |

- I NimBLE: sett `CONFIG_BT_NIMBLE_ATT_PREFERRED_MTU` høyt (f.eks. 512) og aktiver DLE. [HYPOTESE]

### B.5 L2CAP CoC

- `CBPeripheral.openL2CAPChannel(_:)` finnes fra iOS 11 og gir en strøm (`CBL2CAPChannel` med input/output streams). [DOKUMENTERT; K31]
- I ESP-IDF NimBLE er L2CAP CoC av som standard (`CONFIG_BT_NIMBLE_L2CAP_COC_MAX_NUM = 0`). Espressif har eksempler (`ble_conn_mgr`, `l2cap_coc_peripheral`/`central`, PSM `0x00EF`). [DOKUMENTERT; K45]
- Vanlig mønster: gatewayen publiserer PSM i en GATT-characteristic. Appen leser PSM og åpner kanalen. [SANNSYNLIG; K27]
- Om L2CAP-kanaler blir gjenopprettet ved state restoration er **UKJENT**. Trolig må appen åpne dem på nytt etter relaunch. Bruk derfor GATT som kontrollkanal og L2CAP bare til bulk/streaming. [HYPOTESE]

---

## C. Valg av ESP32-variant

### C.1 Sammenligning

| | ESP32 (classic) | ESP32-S3 | ESP32-C3 | **ESP32-C6** | ESP32-H2 | ESP32-C5 |
|---|---|---|---|---|---|---|
| TWAI-kontrollere | 1 | 1 | 1 | **2** | 1 | 2 |
| CAN FD | Nei | Nei | Nei | Nei (FD-rammer tolkes som feil) | Nei | Ja ifølge datablad (ISO 11898-1:2015). Driverstøtte UKJENT |
| BLE | 4.2 | 5 | 5 | **5.3** (1M/2M/Coded PHY, LE Power Control) | 5.3 | 5 |
| Wi-Fi | Wi-Fi 4 | Wi-Fi 4 | Wi-Fi 4 | Wi-Fi 6 (2,4 GHz) | Ingen | Wi-Fi 6 |
| NimBLE | Ja | Ja | Ja | Ja | Ja | Ja |
| Deep sleep (datablad) | 10 µA | 7 µA | 5 µA | 7 µA | 7 µA | UKJENT |
| Light sleep med BLE, 32 kHz-krystall | 1,9 mA | 230 µA | 140 µA | **34 µA** | 24 µA | UKJENT |
| Light sleep med BLE, hoved-XTAL | – | 3,3 mA | 2,3 mA | 3,3 mA | 4,0 mA | UKJENT |
| LP-core | (ULP) | ikke vurdert | Nei | Ja | ikke vurdert | Ja |
| TWAI-errata | **12, ingen fiks** | Ingen | ikke vurdert | **Ingen** | ikke vurdert | ikke vurdert |
| Secure Boot v2 | RSA-3072, bare fra chip-rev. v3.0 | Ja | Ja | RSA-PSS eller ECDSA P-256, opptil 3 nøkler som kan revokeres | Ja | ikke vurdert |

**Kilder:**
- TWAI, BLE, Wi-Fi og deep sleep: datablad [DOKUMENTERT; K32]. C6: BLE 5.3, hastigheter 125 k / 500 k / 1 M / 2 Mbit/s og 30 GPIO (QFN40) [K32].
- TWAI-antall og FD-oppførsel i driveren: ESP-IDF TWAI-dokumentasjonen [DOKUMENTERT; K33].
- Light sleep med BLE: NimBLE `power_save`-README [DOKUMENTERT; K41].
- Errata: K38, K39, K40 [DOKUMENTERT].
- Secure Boot: K43, K44 [DOKUMENTERT].

**ESP32 classic – TWAI-errata** [DOKUMENTERT; K38, K39]
- Errata TWAI-3.13.1 til 3.13.11 og TWAI-880 gjelder alle revisjoner fra v0.0 til v3.1. Ingen hardwarefiks er planlagt.
- Eksempler:
  - REC endres i reset-modus.
  - Feil etter bus-off.
  - Tapt TX-interrupt.
  - Ugyldige data etter en feilaktig ramme.
  - Problemer ved RX FIFO-overflow.
- Omvei for REC: sett `LISTEN_ONLY_MODE` når kontrolleren går i reset.

**ESP32-C6 – errata** [DOKUMENTERT; K40]
- Ingen TWAI-errata.
- Erratum CLK-8588: intern 32 kHz RC-oscillator kan unnlate å svinge. Dette er enda en grunn til å bruke en ekstern 32,768 kHz-krystall (pinner `XTAL_32K_P/N`, K32).

### C.2 Wake on CAN og sleep

- TWAI er **ikke** en vekkekilde. En aktiv TWAI-node holder en PM-lås (`CONFIG_PM_ENABLE`). TWAI stopper i sleep. [DOKUMENTERT; K33, K42]
- C6 kan vekke fra deep sleep via ext1 på LP GPIO 0–7. [DOKUMENTERT; K42]
- BLE-tilkoblinger holdes **ikke** i deep sleep. [DOKUMENTERT; K42, K41]

**Løsning** [HYPOTESE, basert på K47, K42]
1. Transceiveren settes i standby.
2. Ved busstrafikk gir den WUP på RXD.
3. RXD kobles også til en LP GPIO, som gir ext1-vekking.
4. ESP32 starter, initialiserer TWAI og annonserer BLE.
5. iPhone har en pending `connect()` og kobler til automatisk.

### C.3 Sikkerhet

**Plattform** [DOKUMENTERT; K43, K44]
- Secure Boot v2 på C6: RSA-PSS eller ECDSA P-256, opptil 3 revokerbare nøkler.
- Flash encryption: XTS-AES.

**BLE-lag** [HYPOTESE]
- Gatewayen kan skrive på bilens CAN-busser. Krev derfor:
  - LE Secure Connections-bonding (passkey eller numeric comparison),
  - en hviteliste av bonded enheter,
  - en challenge-response på applikasjonsnivå før kommandoer som skriver til CAN.
- Lytting er standard. Skriving krever eksplisitt sesjon.

### C.4 ESP-IDF-versjon og TWAI-API

**Versjoner** [DOKUMENTERT; K36, K37]
- v6.0 kom 2026-03-20 (Picolibc, advarsler blir feil, MbedTLS 4).
- v6.1 kom 2026-08-27, og v6.1.1 kom 2026-11-16.
- v6.2-beta1 kom 2026-12-08, og v5.5.6 kom 2026-10-16.
- Supportpolicy: 30 måneder per versjon (12 Service og 18 Maintenance). Nye prosjekter bør bruke en «In Service»-versjon.

**Anbefaling: ESP-IDF v6.1.x** (lås til tag `v6.1.1`, oppgrader innen 6.1-grenen). [HYPOTESE, basert på K36, K37]

**Nytt TWAI-API**

Det nye API-et kom i v5.5. Legacy-driveren får ingen nye funksjoner, er deprecated i v6.0 (kan dempes med `CONFIG_TWAI_SUPPRESS_DEPRECATE_WARN`), og kan ikke blandes med ny driver. [DOKUMENTERT; K34, K35]

```c
#include "esp_twai.h"
#include "esp_twai_onchip.h"

twai_node_handle_t hs_node;
twai_onchip_node_config_t hs_cfg = {
    .io_cfg = {
        .tx = GPIO_NUM_4,           // eksempelpinner
        .rx = GPIO_NUM_5,
        .quanta_clk_out = -1,
        .bus_off_indicator = -1,
    },
    .bit_timing = { .bitrate = 500000 },   // HS-CAN; MS-CAN: 125000
    .tx_queue_depth = 8,
    .flags = {
        .enable_listen_only = true,        // standard: bare lytte
    },
};
ESP_ERROR_CHECK(twai_new_node_onchip(&hs_cfg, &hs_node));
// filter: twai_node_config_mask_filter() / twai_node_config_range_filter()
// callbacks (ISR-kontekst): on_rx_done -> twai_node_receive_from_isr()
ESP_ERROR_CHECK(twai_node_enable(hs_node));
```

**Funksjoner og flagg** [DOKUMENTERT; K33]
- Oppretting og livssyklus: `twai_new_node_onchip()`, `twai_node_enable()`/`twai_node_disable()`/`twai_node_delete()`.
- Sending: `twai_node_transmit()`.
- Mottak: callbacks `on_tx_done`, `on_rx_done`, `on_state_change` og `on_error` (alle i ISR). Mottak skjer med `twai_node_receive_from_isr()` inne i `on_rx_done`.
- Filtre: `twai_node_config_mask_filter()` og `twai_node_config_range_filter()`.
- Flagg: `enable_listen_only`, `no_receive_rtr`, `sleep_allow_pd`, `enable_scheduled_tx`.
- Felt: `fail_retry_cnt`.

**Usikkert om API-et** [SANNSYNLIG; K33]
- Navnet på registreringsfunksjonen for callbacks (`twai_node_register_event_callbacks()`).
- Hvordan kontroller 0/1 velges på C6 (automatisk tildeling eller eget felt).

Verifiser begge mot `release-v6.1/esp32c6/.../twai.html`.

**Bluetooth-stack:** NimBLE (`CONFIG_BT_NIMBLE_ENABLED`). [DOKUMENTERT; K41]

### C.5 Anbefaling: ESP32-C6

1. **To TWAI-kontrollere.** HS-CAN (500 kbit/s, pinne 6/14) og MS-CAN (125 kbit/s, pinne 3/11) kan leses samtidig. Det kan ingen andre varianter uten ekstern kontroller, unntatt C5. [DOKUMENTERT; K32, K33]
2. **Lav BLE-hvilestrøm.** BLE 5.3 med NimBLE og 34 µA light sleep med 32 kHz-krystall. Gatewayen kan dermed være tilkoblet eller annonsere mens bilen står parkert. [DOKUMENTERT; K41]
3. **Vekking.** LP-core og ext1-vekking på LP GPIO. [DOKUMENTERT; K42]
4. **Ingen TWAI-errata**, i motsetning til ESP32 classic. [DOKUMENTERT; K38, K40]
5. **Wi-Fi 6** for OTA-oppdatering hjemme. Moden ESP-IDF-støtte. [DOKUMENTERT; K32]
6. **Pris:** modulen ESP32-C6-WROOM-1-N8 koster ca. $3,0–4,5 hos LCSC. [SANNSYNLIG; K70]

**Alternativer**
- **ESP32-C5** hvis CAN FD blir aktuelt. D4 MY2016 bruker etter alt å dømme ikke CAN FD (UKJENT).
- **ESP32-S3** hvis det trengs mye RAM/PSRAM eller USB OTG. Den har bare én TWAI.
- **Unngå ESP32 classic:** errata, BLE 4.2 og 1,9 mA i light sleep med BLE.

---

## D. CAN-transceivere for 3,3 V

| Transceiver | Forsyning / I/O | Moduser | Bus fault | ESD | Bil-kvalifisert | Merknad |
|---|---|---|---|---|---|---|
| SN65HVD230 | 3,3 V only | Normal, standby/listen-only via Rs (driver av, mottaker aktiv) | −4 til 16 V | 16 kV HBM | Q-variant finnes (SN65HVD230Q) | Tåler ikke 24 V jump start på bussen. 231 = sleep, 232 = ingen modus |
| TJA1051T/3 | VCC 4,5–5,5 V, VIO 2,8–5,5 V | Normal, **silent** (S-pinne) | ±58 V | 8 kV IEC | AEC-Q100 | Ingen standby eller wake |
| **TCAN1042(H)(G)V-Q1** | VCC 5 V (normal modus), **VIO 3,3/5 V** | Normal, **standby med WUP (ISO 11898-2:2016) på RXD** | **±58 V (H: ±70 V)** | ±15 kV IEC | AEC-Q100 grade 1 | V-varianter trenger ikke VCC i standby. IIO i standby ca. 12–17 µA |
| TCAN1043A-Q1 | **VSUP fra batteri 4,5–40 V**, VCC 5 V, VIO 1,7–5,5 V | Normal, silent, standby, **sleep**. INH-utgang, WAKE-pinne, SWE-timer | ±58 V | IEC ESD | AEC-Q100 | ISUP i sleep 18 µA typ / 30 µA maks. Støtter CAN FD 8 Mbit/s |
| TCAN334 / TCAN330 / TCAN337 | 3,3 V single supply | 334: standby med wake (15–20 µA). 330/337: silent | ±14 V | 25 kV HBM, 12 kV IEC | Nei (industri) | Svakere mot feil på bussen |
| MCP2562 | VDD 5 V, VIO 1,8–5,5 V | Normal, standby 5 µA med wake-filter | DC ±58 V. ISO 7637: −150/+100 V | ±8 kV IEC | Oppgir at den møter bilkrav | Standby krever både VDD og VIO |

**Kilder** [DOKUMENTERT]: SN65HVD230 (K46), TCAN1042-Q1 (K47), TJA1051 (K48), TCAN33x (K49), MCP2562 (K50), TCAN1043A-Q1 (K51).

**Anbefaling for bilbruk: TCAN1042HGV-Q1 eller TCAN1042V-Q1, én per buss** [HYPOTESE, basert på K47]
- 3,3 V logikk direkte mot ESP32-C6 (VIO).
- Robust mot kortslutning til batteri og jump start (±58/70 V), og AEC-Q100.
- Standby med fjernvekking (WUP på RXD) fungerer som vekkekilde. 5 V-forsyningen kan slås av i park.
- Listen-only løses i TWAI-kontrolleren (`enable_listen_only`), ikke i transceiveren. TCAN1042 har ikke silent mode.
- Pris hos LCSC: TCAN1042VDRQ1 ca. $0,35–0,68, og TCAN1042HGVDRQ1 ca. $0,85–1,74. [SANNSYNLIG; K71]

**Alternativ for lavest mulig hvilestrøm: TCAN1043A-Q1** [HYPOTESE, basert på K51]
- INH-utgangen kan styre EN på bucken. I sleep er hele 3,3 V-domenet av, og bare ca. 18 µA trekkes (per transceiver).
- Vekking skjer ved CAN-WUP eller lokal WAKE.
- Ulempe: 14 pinner og mer kompleks oppstart.

**Rimelig prototypevalg: MCP2562.** Den har standby med wake og 5 µA.

**Kobling mot bilen** [HYPOTESE]
- **Ingen 120 Ω terminering** på gatewayen. Bussene er allerede terminert i bilen.
- Hold stubben kort. LR-manualen krever at uttvinnet lengde av CAN-ledninger ikke overstiger 40 mm [SANNSYNLIG; K19].
- Legg til CAN-ESD-diode og eventuelt common-mode choke.

**Advarsel** [SANNSYNLIG/HYPOTESE]
- En node som sender på en sovende buss kan vekke hele nettverket og tappe batteriet.
- Gatewayen må **aldri sende** når bilen sover, og skal starte i listen-only.

---

## E. Strøm og beskyttelse i bil

### E.1 Transienter (ISO 7637-2 og ISO 16750-2)

**TI-testoppsett for 12 V** (applikasjonsnotat SNOAA13) [DOKUMENTERT for testoppsettet; K53]

| Puls | Verdi |
|---|---|
| ISO 7637-2 puls 1 | −100 V, Ri 10 Ω, td 2 ms |
| ISO 7637-2 puls 2a | +37 til 50 V, Ri 2 Ω, td 50 µs |
| ISO 7637-2 puls 3a | −100 V, Ri 50 Ω, td 100 ns |
| ISO 7637-2 puls 3b | +100 V, Ri 50 Ω, td 100 ns |
| ISO 7637-2 puls 4 | startprofil |
| ISO 7637-2 puls 5 | load dump (klemt til 38 V i testen) |
| ISO 16750-2 reversert spenning | **−14 V i 60 s** |
| ISO 16750-2 overspenning | **18 V i 60 s** |
| ISO 16750-2 overlagret AC | 2 Vpp, 10 Hz–30 kHz |

**Load dump (ISO 16750-2)**
- Test A (uklemt): Us 79–101 V, Ri 0,5–4 Ω, td 40–400 ms, 10 pulser med 1 min mellomrom. [DOKUMENTERT via TI; K52]
- Noen biler har sentral load dump-suppresjon som klemmer til 35 V i 12 V-systemer. [DOKUMENTERT; K52]
- Om D4 har dette er **UKJENT**.

**Jump start:** 24 V i 60 s er vanlig sitert for 12 V-systemer. [SANNSYNLIG; ikke verifisert i primærkilde]

### E.2 Topologi

```
OBD pin 16 (batteri, sikring 66P) ─┬─ sikring 0,5–1 A (eller polyfuse)
                                    │
                                    ├─ revers-vern: P-FET med gate-zener (≈0 µA)
                                    │     ELLER LM74700-Q1 + N-FET (ideal diode)
                                    │
                                    ├─ TVS: SMCJ26A (1500 W)  [SM8S26A for uklemt load dump]
                                    │
                                    ├─ LMR36506-Q1 buck → 3,3 V (ESP32-C6, VIO)
                                    │
                                    ├─ TPS7B81-Q1 LDO → 5 V (EN fra GPIO) → VCC på TCAN1042 ×2
                                    │
                                    └─ spenningsdeler (høyohmig / FET-svitsjet) → ADC
OBD pin 4/5 (jord) ─────────────────── GND
```

**Kilder for komponentene** [DOKUMENTERT]
- Sikring 66P på C0040-16: K19b.
- SM8S: 6600 W (10/1000 µs), 5200 W (10/10 000 µs), for load dump, AEC-Q101 (K54).

| Krets | Vin | Strøm | Iq | Vurdering |
|---|---|---|---|---|
| **LMR36506-Q1** (K56) | 3–65 V | 0,6 A | **4 µA** | Hovedvalg for 3,3 V. Tåler klemt load dump og 24 V jump start. |
| LMR36006-Q1 (K55) | 4,2–60 V (66 V abs.) | 0,6 A | 26 µA | Ok, men høyere Iq. |
| **LM5164-Q1** (K57) | 6–100 V | 1 A | 10,5 µA (3 µA i shutdown) | Velg hvis du vil tåle uklemt load dump uten SM8S. |
| TPS629210-Q1 (K58) | 3–17 V | 1 A | 4 µA | **For lav Vin** for direkte batteri. Krever forregulering. |
| MP2459 (K61) | 4,5–55 V | 0,5 A | 0,73 mA | **For høy Iq** for parkering. |
| **TPS7B81-Q1** LDO (K59) | 3–40 V (45 V transient) | 150 mA | 2,7 µA | 5 V til transceiver-VCC, med EN. |
| LM74700-Q1 (K60) | 3,2–65 V | – | 80 µA (1 µA i shutdown) | Ideal diode med −65 V revers-vern. Iq spiser av budsjettet. |

**Merknader** [HYPOTESE]
- 0,6 A holder for ESP32-C6 med BLE (uten tung Wi-Fi-bruk). Mål toppstrøm på prototypen.
- To TCAN1042 i normal modus kan trekke opptil ca. 60–70 mA hver ved dominant bit (jf. TCAN1043A-tall, K51). I listen-only sendes aldri dominant. 150 mA fra TPS7B81 er derfor nok.
- Velg TVS-standoff over jump start (≥ 24 V), slik at TVS ikke leder kontinuerlig ved 24 V. SMCJ26A klemmer på ca. 42 V ved full Ipp. Det er under maks Vin på LMR36506 (65 V).

### E.3 Mål for hvilestrøm

**Referanser**
- TI: OEM-er krever typisk under 100 µA per ECU i parkert tilstand (12 V). [DOKUMENTERT; K62]
- Disco3-guide: D4 MY13 skal være under ca. 30 mA totalt (D3 under ca. 22 mA). Det kan ta over 30 minutter før bilen sover. [SANNSYNLIG; K63]
- JLR TSB SSM58437 (L319/L320/L538, 12MY) beskriver quiescent drain fra audioforsterker, med henvisning til SDD-diagnose. Den oppgir ingen generell mA-grense. [DOKUMENTERT; K64]

**Kommersielle adaptere til sammenligning**
- OBDLink CX: under 1 mA (K2). MX+: 2 mA (K3). vLinker MC+: ca. 3 mA (K15b). WiCAN Pro: 2,8 mA / under 1 mA (K68).

**Mål for gatewayen** [HYPOTESE]
- **≤ 1 mA** totalt ved parkering, med **≤ 0,3 mA** som stretch goal.
- Med 1 mA går det med 24 mAh/døgn. Det er ca. 3 % av bilens egen hvilestrøm.

**Budsjett i deep sleep** [HYPOTESE, tall fra K32, K47, K56]

| Post | Strøm |
|---|---|
| C6 | 7 µA |
| LMR36506 | 4 µA |
| 2 × TCAN1042 standby (IIO) | ca. 30 µA |
| Spenningsdeler | ca. 10 µA |
| TPS7B81 (av) | ca. 0 µA |
| **Sum** | **ca. 50–60 µA** |

Med BLE-annonsering eller tilkobling i light sleep (34 µA for chip + radio) blir sannsynlig total **ca. 100–300 µA**. Dette må måles.

### E.4 Sleep og vekking

**Hvilespenning for blybatteri** (BCI, BU-903) [SANNSYNLIG; K65]

| Spenning | Ladetilstand |
|---|---|
| 12,65 V | 100 % |
| 12,45 V | 75 % |
| 12,24 V | 50 % |
| 12,06 V | 25 % |

Batteriet må hvile i minst 4 timer før målingen er riktig.

**Policy** [HYPOTESE]

| Tilstand | Inngang | Gatewayen gjør |
|---|---|---|
| Aktiv | V > 13,2 V (lader), eller CAN-trafikk | TWAI på, BLE 15–30 ms intervall |
| Parkert | V < 13,0 V i over 5 min og ingen CAN-trafikk i over 2 min | TWAI av, transceiver i standby, 5 V av, BLE light sleep med sjelden annonsering (1022,5–1285 ms) |
| Dyp park | V < 12,2 V (ca. 50 %), eller over 72 t parkert | Deep sleep uten BLE. Vekking bare på CAN-WUP eller V > 13,2 V (LP-core eller tidsvekking for ADC) |

- WiCAN bruker tilsvarende logikk: sleep under 13,1 V etter 3 min, vekking ved spenningsstigning. [DOKUMENTERT; K67]
- Om D4 2016 har smart charging som senker ladespenningen under kjøring, er **UKJENT**. Terskler må kalibreres med logging.

### E.5 Ferdige kort

| Kort | MCU / CAN | iOS-egnet | Bilbeskyttelse | Egnet? |
|---|---|---|---|---|
| **WiCAN OBD** | ESP32-C3, 1 TWAI (HS) | Ja: BLE ELM327, virker med Car Scanner og RealDash (K66, K67) | Ja (OBD-produkt) | Godt fase-1-alternativ og god referansefirmware (GPL v3). Ikke MS-CAN. |
| **WiCAN Pro** | ESP32-S3 + OBD-IC; HS/MS/SW-CAN, J1850, K-line | Ja (BLE/Wi-Fi) | 6,5–18 V | **Interessant** for fase 1/1,5 med MS-CAN. BLE-UUID og MS-CAN-kommandoer er UKJENT. Ca. $80 (K68). |
| Macchina A0 | ESP32 classic, 1 CAN | Teknisk mulig | Ja (OBD-plugg) | Prototyping. Har classic-errata og BLE 4.2. Ca. $90 (K72). |
| LilyGo T-CAN485 | ESP32 + SN65HVD231 | Teknisk mulig | **Nei** (5–12 V inn, ikke bilbeskyttet) | Bare benk-test (K73). |
| CANable 2.0 | STM32, USB (slcan/candleLight) | Nei (USB, ikke BLE) | – | Utmerket som sniffer på Mac med SavvyCAN under reverse engineering (K74). |

**Merking**
- WiCAN OBD/Pro-data: DOKUMENTERT i GitHub og meatPi-dokumentasjonen. Pro-detaljer er SANNSYNLIGE (cnx-software). Crowdsupply var blokkert (403).
- Macchina, LilyGo og CANable: SANNSYNLIG.

---

## F. Kostnadseffektiv vei

### F.1 Fase 1 – kommersiell adapter (uke 0–8)

**Plan** [HYPOTESE]
1. Lag et Swift-protokolllag (`OBDTransport`) med implementasjoner for:
   - ELM/STN over BLE (CX, MC+),
   - senere egen gateway (binær GATT/L2CAP).
2. Bygg appen mot **OBDLink CX**: UDS/ISO-TP mot HS-CAN-moduler, `STMA` med filtre for live-data, bakgrunnsmønster (pending connect og restoration).
3. Kjøp **vLinker MC+ BLE** eller **WiCAN Pro** for å kartlegge MS-CAN-IDer (klima, FBH, TPMS).
4. Bruk eventuelt **CANable 2.0 + SavvyCAN** på Mac for rå logging.

**Kostnad fase 1**

Kursene er antatte (ca. 10,5–11 NOK/USD og ca. 11,5 NOK/EUR, HYPOTESE). Prisene er ekskl. frakt og MVA/toll.

| Post | USD/EUR | NOK (ca.) |
|---|---|---|
| OBDLink CX | $79.95 | 840–880 |
| vLinker MC+ BLE | $66.99 / ca. €94 | 700–1 080 |
| (alternativ) WiCAN Pro | ca. $80 | 840–880 |
| (alternativ) OBDLink MX+ | $139.95 / ca. €120 | 1 380–1 540 |
| **Sum, anbefalt (CX + MC+)** | **ca. €130–160** | **ca. 1 550–1 950** |

### F.2 Fase 2 – egen ESP32-C6-gateway (fra uke 8)

**Grov BOM per enhet ved 5–10 stk**

Priser er SANNSYNLIGE der LCSC er kilde, ellers HYPOTESE. Alt er ekskl. MVA.

| Komponent | ca. USD | ca. NOK |
|---|---|---|
| ESP32-C6-WROOM-1-N8 (K70) | 3,0–4,5 | 35–50 |
| 2 × TCAN1042HGVDRQ1 / TCAN1042VDRQ1 (K71) | 0,7–3,5 | 8–40 |
| LMR36506-Q1 + spole + kondensatorer | 2–3 | 20–35 |
| TPS7B81-Q1 (5 V) | ca. 1 | ca. 10 |
| TVS SMCJ26A (SM8S26A: ca. +$1–2) | 0,3–2 | 5–25 |
| P-FET, sikring/polyfuse, zener | ca. 1 | ca. 10 |
| 32,768 kHz-krystall, CAN-ESD, passive komponenter | ca. 2–3 | 20–35 |
| J1962 OBD-hannplugg med hus | 3–8 | 35–90 |
| PCB (2–4 lag, fordelt på 5 stk) og frakt | 5–20 | 50–220 |
| 3D-printet kabinett | – | ca. 20 |
| **Sum per enhet** | **ca. $20–45 / €18–40** | **ca. 230–530** |

**Engangskostnader for utviklingsverktøy** [HYPOTESE]
- ESP32-C6-DevKitC-1: ca. $10–15 (UKJENT nøyaktig).
- To transceiver-breakouts.
- CANable 2.0: ca. $25–40 (UKJENT).
- Strømmåling, f.eks. Nordic PPK2: UKJENT pris.
- Sum ca. 500–1 500 NOK.

### F.3 Sammenligning: kommersiell adapter mot egen ESP32-gateway

| Kriterium | Kommersiell BLE-adapter (CX / MC+) | Egen ESP32-C6-gateway |
|---|---|---|
| Tid til første data | Dager | Uker til måneder |
| Kostnad | 840–1 950 NOK (fase 1) | 230–530 NOK per enhet + 500–1 500 NOK i verktøy + egen tid |
| HS-CAN | Ja | Ja |
| MS-CAN | CX: nei. MC+/MX+/WiCAN Pro: ja, men kommandoer er delvis UKJENT | Ja |
| HS og MS samtidig | Nei (bytte med `STP`) | **Ja** (2 TWAI) |
| Rå monitorering | ASCII. `BUFFER FULL` ved høy last (ELM). STN er bedre. | Binært, filtrert i gatewayen, opptil ca. 80 kB/s |
| Kontroll over BLE (UUID, MTU, DLE, parametre, L2CAP) | Nei | Full |
| AccessorySetupKit / relaunch etter force quit (iOS 26) | Mulig hvis service UUID annonseres (UKJENT per adapter) | Ja, designet for det |
| Hvilestrøm | 1–3 mA (oppgitt) | Mål ≤ 1 mA, sannsynlig 0,1–0,3 mA |
| Vekkelogikk | Fast i produsentens firmware (STSL*) | Egen: spenning + CAN-WUP + policy |
| Sikkerhet (skriving til CAN) | Adapter-PIN. Alle med appen kan sende | LESC-bonding, hviteliste og app-autentisering, Secure Boot og flash encryption |
| Robusthet og sertifisering | Kommersielt testet (CE/FCC) | Eget ansvar. Bruk forhåndssertifisert modul (WROOM). |
| Vedlikehold | Produsentens firmware | Egen firmware og OTA |
| Risiko | Lav teknisk risiko, men begrenset funksjon | Høyere: maskinvarefeil kan påvirke bilens busser |

[HYPOTESE: syntese av seksjon A–E]

---

## Åpne spørsmål

1. **Pinner for MY2016:** Bekreft at C0040-3/11 (MS) og 6/14 (HS) er de samme på D4 MY2016 som i MY2011-koblingsskjemaet (K19b). Bekreft også hvilke moduler som ligger på hvilken buss i D4, og om noen svarer bare via en gateway (CJB).
2. **Nettverksstyring:** Hvordan håndterer JLR network management en ekstern node? Vekker én enkelt ramme hele bilen? Hvor lenge går busstrafikken etter at bilen er låst?
3. **vLinker MC+:** Hvilken kommando bytter til MS-CAN (`STP 53`?), og stemmer GATT-UUID-ene? Verifiser med nRF Connect.
4. **OBDLink MX+:** Hvilken protokollstreng bruker den for External Accessory? Gir OBDLink tillatelse til private og ikke-distribuerte apper?
5. **Carista og Veepeak:** Hvilke nøyaktige GATT-UUID-er bruker de? Kan Carista-adapteren brukes av tredjepartsapper?
6. **Annonsering:** Annonserer kommersielle adaptere service UUID i advertising-pakken? Det avgjør bakgrunnsskann og AccessorySetupKit.
7. **Elektrisk:** Har D4 sentral load dump-klemme? Hvilket jump start-nivå må tåles? Hvilken merkestrøm har sikring 66P (OBD pinne 16)?
8. **Ladespenning:** Har D4 MY2016 smart charging eller IBS som gir lavere ladespenning? Det påvirker terskelen på 13,2 V.
9. **ESP-IDF:** Hvordan tildeles TWAI-kontroller på C6 med to `twai_new_node_onchip()`-noder? Hvordan oppfører listen-only seg med to noder? Har ESP32-C5 CAN FD-støtte i v6.1?
10. **iOS og L2CAP:** Gjenopprettes en L2CAP CoC-kanal etter state restoration og relaunch? Hvordan virker bakgrunnsstruping av høyfrekvente notifications på iOS 26?
11. **Regelverk:** Holder det med forhåndssertifisert modul (CE/RED) for en egen BLE-enhet til privat bruk i Norge?
12. **Strømmåling:** Hva er reell hvilestrøm for prototypen (deep sleep, light sleep med annonsering, tilkoblet tomgang)? Dette må måles før endelig valg mellom TCAN1042 og TCAN1043A.

---

## Kildeliste

**Adaptere, OBD og kommandoer**
- K1 – OBDLink CX Adapter Notes: https://support.obdlink.com/support/solutions/articles/43000746707-obdlink-cx-adapter-notes
- K2 – OBDLink CX produktside: https://www.obdlink.com/products/obdlink-cx/
- K3 – OBDLink MX+ produktside: https://www.obdlink.com/products/obdlink-mxp/
- K4 – OBDLink kompatible apper: https://www.obdlink.com/compatible-apps
- K5 – STN/OBDLink Family Reference and Programming Manual (FRPM): https://www.scantool.net/scantool/downloads/682/obdlink_frpm_f.pdf
- K6 – OBDLink MX protocol commands: https://www.scantool.net/scantool/downloads/118/mx_protocol_commands.pdf
- K7 – ELM327-datablad: https://www.elmelectronics.com/wp-content/uploads/2016/07/ELM327DS.pdf
- K8 – Linux `can327`-dokumentasjon: https://docs.kernel.org/networking/device_drivers/can/can327.html
- K9 – Car Scanner, adapterkompatibilitet: https://www.carscanner.info/?p=40
- K12 – HP Tuners-forum om MX+ (SPP/iAP2): https://forum.hptuners.com/showthread.php?p=550769
- K13 – ABRP, Vgate iCar Pro BLE 4.0: https://abrp.featurebase.app/p/add-odb-support-for-vgate-icar-pro-bluetooth-40-ble-2
- K14 – RVS_BTDriver, vLinker GATT: https://riftvalleysoftware.github.io/RVS_GTDriver/internal/Classes/RVS_BTDriver_Vendor_OBD_ELM327_VLINK/RVS_BLE_GATT_UUID.html
- K14b – RVS_BTDriver, Veepeak GATT: https://riftvalleysoftware.github.io/RVS_GTDriver/internal/Classes/RVS_BTDriver_Vendor_OBD_ELM327_VEEPEAK/RVS_BLE_GATT_UUID.html
- K14c – RVS_BTDriver, Kiwi GATT: https://riftvalleysoftware.github.io/RVS_GTDriver/internal/Classes/RVS_BTDriver_Vendor_OBD_Kiwi/RVS_BLE_GATT_UUID.html
- K15 – Vgate vLinker MC+ produktside: https://vgatemall.com/products-detail/i-5/
- K15b – vLinker MC+ forhandler/manual (3 mA, V2.2): https://manuals.plus/asin/B088LW211V og https://www.fruugo.ie/vgate-vlinker-mc-blebluetooth-40-car-scanner/p-238488001-511456588
- K16 – Kiwi 3 (Newegg): https://www.newegg.com/insider/kiwi3-bluetooth-automotive-performance-scan-tool-2 og https://deals.androidauthority.com/sales/plx-devices-kiwi-3-bluetooth-obd2-obdii-diagnostic-scan-tool
- K17 – Veepeak OBDCheck BLE+ manual: https://manuals.plus/veepeak/obdcheck-ble-plus-obd2-bluetooth-scanner-manual.pdf
- K69 – GAP Diagnostic (IIDTool): https://www.gap-diagnostic.com

**Apple**
- K10 – Apple Developer Forums, External Accessory/MFi FAQ: https://developer.apple.com/forums/thread/4905
- K11 – External Accessory-rammeverket: https://developer.apple.com/documentation/externalaccessory
- K21 – Core Bluetooth Programming Guide, bakgrunn: https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html
- K22 – `scanForPeripherals(withServices:options:)`: https://developer.apple.com/documentation/corebluetooth/cbcentralmanager/scanforperipherals(withservices:options:)
- K23 – TN3115, Bluetooth state restoration app relaunch rules: https://developer.apple.com/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules
- K24 – Apple Developer Forums, DTS om force quit og AccessorySetupKit: https://developer.apple.com/forums/thread/844477
- K25 – AccessorySetupKit: https://developer.apple.com/documentation/accessorysetupkit
- K26 – Accessory Design Guidelines (R32 Update 1), kap. 57: https://developer.apple.com/accessories/Accessory-Design-Guidelines.pdf
- K26b – QA1931 (utdatert): https://developer.apple.com/library/archive/qa/qa1931/_index.html
- K27 – Apple Developer Forums, BLE-gjennomstrømning (DTS): https://developer.apple.com/forums/thread/773555
- K28 – `connect(_:options:)`: https://developer.apple.com/documentation/corebluetooth/cbcentralmanager/connect(_:options:)
- K29 – `CBConnectPeripheralOptionEnableAutoReconnect`: https://developer.apple.com/documentation/corebluetooth/cbconnectperipheraloptionenableautoreconnect
- K30 – `NSBluetoothAlwaysUsageDescription`: https://developer.apple.com/documentation/bundleresources/information-property-list/nsbluetoothalwaysusagedescription
- K31 – `openL2CAPChannel(_:)`: https://developer.apple.com/documentation/corebluetooth/cbperipheral/openl2capchannel(_:)

**Land Rover**
- K18 – L319 418-00 Module Communications Network (PDF): https://www.disco3.co.uk/gallery/albums/userpics/59582/418-00_-_MODULE_COMMUNICATIONS_NETWORK.pdf
- K19 – LR3 Workshop Manual 418-00, beskrivelse: https://workshop-manuals.com/landrover/lr3/418-00_module_communications_network/description_and_operation/page_2627/
- K19b – Discovery 4 MY2011 Electrical Wiring Diagrams (VIN 551545): https://www.disco3.co.uk/gallery/albums/userpics/51608/L319_Discovery_4_MY2011_Electric_Diagram_EN_All_Engines_VIN_551545_-.pdf
- K20 – AutoPi OBD-pinout: https://docs.autopi.io/hardware/accessories/dualdb9-pinout/
- K63 – Disco3, Robbie's guide til hvilestrømmåling: https://www.disco3.co.uk/forum/robbies-guide-battery-quiescent-drain-testing-119574.html
- K64 – JLR TOPIx SSM58437 (12MY audio amplifier quiescent drain): http://topix.landrover.jlrint.com/topix/service/archive/254812/

**Espressif**
- K32 – Espressif-datablad (mønster `<chip>_datasheet_en.pdf`), f.eks. https://www.espressif.com/sites/default/files/documentation/esp32-c6_datasheet_en.pdf (også esp32, esp32-s3, esp32-c3, esp32-h2 og esp32-c5)
- K33 – ESP-IDF TWAI, ESP32-C6 (v6.1): https://docs.espressif.com/projects/esp-idf/en/release-v6.1/esp32c6/api-reference/peripherals/twai.html
- K34 – Migreringsguide 5.5, periferi: https://docs.espressif.com/projects/esp-idf/en/v5.5/esp32c6/migration-guides/release-5.x/5.5/peripherals.html
- K35 – Migreringsguide 6.0, periferi: https://docs.espressif.com/projects/esp-idf/en/stable/esp32/migration-guides/release-6.x/6.0/peripherals.html
- K36 – ESP-IDF releases: https://github.com/espressif/esp-idf/releases
- K37 – ESP-IDF support policy: https://github.com/espressif/esp-idf/blob/master/SUPPORT_POLICY.md
- K38 – ESP32 errata summary: https://docs.espressif.com/projects/esp-chip-errata/en/latest/esp32/02-errata-summary/index.html
- K39 – ESP32 TWAI-erratum (REC change): https://docs.espressif.com/projects/esp-chip-errata/en/latest/esp32/03-errata-description/esp32/twai-rec-change.html
- K40 – ESP32-C6 errata summary: https://docs.espressif.com/projects/esp-chip-errata/en/latest/esp32c6/02-errata-summary/index.html (S3: https://docs.espressif.com/projects/esp-chip-errata/en/latest/esp32s3/02-errata-summary/index.html)
- K41 – NimBLE power_save-eksempel (README): https://github.com/espressif/esp-idf/tree/master/examples/bluetooth/nimble/power_save
- K42 – Sleep modes, ESP32-C6: https://docs.espressif.com/projects/esp-idf/en/stable/esp32c6/api-reference/system/sleep_modes.html
- K43 – Secure Boot v2, ESP32-C6: https://docs.espressif.com/projects/esp-idf/en/stable/esp32c6/security/secure-boot-v2.html
- K44 – Flash encryption, ESP32-C6: https://docs.espressif.com/projects/esp-idf/en/stable/esp32c6/security/flash-encryption.html
- K45 – `ble_conn_mgr`, L2CAP CoC-eksempel: https://components.espressif.com/components/espressif/ble_conn_mgr/examples/ble_l2cap_coc/l2cap_coc_peripheral

**Transceivere**
- K46 – SN65HVD230: https://www.ti.com/lit/ds/symlink/sn65hvd230.pdf
- K47 – TCAN1042-Q1: https://www.ti.com/lit/ds/symlink/tcan1042-q1.pdf
- K48 – TJA1051: https://www.nxp.com/docs/en/data-sheet/TJA1051.pdf
- K49 – TCAN334/330/337: https://www.ti.com/lit/ds/symlink/tcan334.pdf
- K50 – MCP2562 (speil av Microchip-databladet): https://hades.mech.northwestern.edu/images/5/5e/MCP2562.pdf (produktside: https://www.microchip.com/en-us/product/mcp2562)
- K51 – TCAN1043A-Q1: https://www.ti.com/lit/ds/symlink/tcan1043a-q1.pdf

**Strøm og beskyttelse**
- K52 – TI SNOAAA1, Protection against unsuppressed load dump: https://www.ti.com/document-viewer/lit/html/SNOAAA1
- K53 – TI SNOAA13, TLV1805-Q1 EVM ISO testing results: https://www.ti.com/lit/pdf/snoaa13
- K54 – Vishay/Littelfuse SM8S-serien: https://www.mouser.com/datasheet/2/848/SM8S_Series-3304968.pdf
- K55 – LMR36006-Q1: https://www.ti.com/lit/ds/symlink/lmr36006-q1.pdf
- K56 – LMR36506-Q1: https://www.ti.com/lit/ds/symlink/lmr36506-q1.pdf
- K57 – LM5164-Q1: https://www.ti.com/lit/ds/symlink/lm5164-q1.pdf
- K58 – TPS629210-Q1: https://www.ti.com/lit/ds/symlink/tps629210-q1.pdf
- K59 – TPS7B81-Q1: https://www.ti.com/lit/ds/symlink/tps7b81-q1.pdf
- K60 – LM74700-Q1: https://www.ti.com/lit/ds/symlink/lm74700-q1.pdf
- K61 – MP2459: https://www.monolithicpower.com/en/mp2459.html
- K62 – TI SSZT115 (hvilestrøm i bil-ECU-er): https://www.ti.com/lit/pdf/sszt115
- K65 – Battery University, How to measure state-of-charge (BU-903): https://batteryuniversity.com/article/how-to-measure-state-of-charge

**Ferdige kort**
- K66 – WiCAN-firmware (GitHub) og BLE-kilde: https://github.com/meatpiHQ/wican-fw og https://raw.githubusercontent.com/meatpiHQ/wican-fw/main/main/ble.c
- K67 – WiCAN sleep mode-dokumentasjon: https://meatpihq.github.io/wican-fw/config/sleep-mode
- K68 – WiCAN Pro (cnx-software): https://www.cnx-software.com/2024/08/22/wican-pro-esp32-s3-powered-obd-scanner-for-vehicle-diagnostics-with-smart-home-integration/
- K72 – Macchina A0 (SparkFun): https://www.sparkfun.com/products/17493
- K73 – LilyGo T-CAN485 (cnx-software): https://www.cnx-software.com/2021/12/20/ttgo-t-can485-an-esp32-board-with-rs485-can-bus-interfaces/
- K74 – CANable: https://canable.io/index.html

**Priser**
- K70 – LCSC ESP32-C6-WROOM-1-N8: https://www.lcsc.com/product-detail/C5366877.html
- K71 – LCSC TCAN1042HGVDRQ1 / TCAN1042VDRQ1: https://www.lcsc.com/product-detail/C132550.html og https://www.lcsc.com/product-image/C485806.html
