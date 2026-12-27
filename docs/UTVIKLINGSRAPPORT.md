# Utviklingsrapport – Discovery Control X

**Dato:** 10. desember 2026
**Kjøretøy:** Land Rover Discovery 4 (L319), 2016, 3.0 TDV6 306DT, EU, venstreratt
**Status:** Fase 1 – prototype og lab. Ingenting er testet mot bilen ennå.

---

## 1. Kort oppsummert

Systemet består av tre deler. Alle tre bruker den samme protokollen og den samme sikkerhetspolicyen.

| Del | Status | Testet |
|---|---|---|
| iPhone-app (SwiftUI, iOS 18+) | Alle hovedvisninger virker mot innebygd simulator, også status og styring | Bygget i Xcode 27.2 og kjørt i iOS-simulatoren (iPhone 18 Pro). 72 enhetstester i DCXKit |
| ESP32-C6-gateway (fastvare) | Hele fastvaren bygger med ESP-IDF v6.1.1 uten advarsler | 509 sjekker i C-kjernen (clang, ASan, UBSan, `-Werror`), også policy v2 og styring. Ikke testet på maskinvare |
| Forskningslab (Python) | Virtuell buss, simulerte ECU-er, emulator, analyse, signalsøk, fuzzing og AI | 101 tester |

**Ingen data er verifisert på bilen.** Alt som gjelder bilen spesifikt, er merket *Sannsynlig* eller *Hypotese* til eksperimentene EXP-001 og EXP-002 er gjennomført.

**Styring (policy v2)** av luftfjæring, vinduer, lys og motorvarmer virker mot simulatoren. Mot bilen er alt sperret til hver bryter-melding er tatt opp og verifisert (EXP-003 til EXP-005).

![Oversikt i simulator](skjermbilde-oversikt.png)

---

## 2. Verifisert

| Hva | Nivå | Grunnlag |
|---|---|---|
| OBD-II mode 01/03/07/09/0A, PID-skalering og DTC-format | Standard | SAE J1979, J2012, ISO 15031 |
| UDS 0x19, 0x22, 0x3E og negative svar | Standard | ISO 14229 |
| ISO-TP-segmentering, flytkontroll og 7F xx 78 | Standard | ISO 15765-2 |
| To CAN-busser på OBD-kontakten (HS 6/14, MS 3/11) og CCP til ECM (12/13) | Dokumentert for MY2011 | JLR-koblingsskjema L319 MY2011 |
| IIDTool-funksjoner for L319-10 | Dokumentert | GAP-manual V21 / firmware V3.0 |
| ESP-IDF v6.1 TWAI-API for ESP32-C6 | Dokumentert | docs.espressif.com (release-v6.1) |
| Egen protokoll DCX Link v1 | Verifisert i kode | Delte testvektorer passerer i Python, C og Swift |

**Ikke verifisert på bilen:**
- diagnose-ID-er
- støttede PID-er
- busstrafikk
- MS-CAN-tilgang via OBD-kontakten
- om bilen har en gateway som filtrerer trafikk

---

## 3. Implementert

### 3.1 iPhone-app

| Visning | Innhold |
|---|---|
| Oversikt | Tilkoblingsstatus, VIN, nøkkeltall, siste feilkoder, simulatorbanner |
| Live | Grafer (Swift Charts) per PID, PID-velger, «Finn støttede PID-er», verifiseringsmerke per verdi. Live-opptak med logger (lagret på disk), CSV-eksport via deling og favorittsett av PID-er, etter mønster fra IIDControl. Les-bare: opptak lagrer kun verdier som alt er lest |
| Diagnose | Leser feilkoder fra alle moduler, grupperer per modul og dekoder statusbiter. Viser også kommunikasjonslogg og policy. Sletting er blokkert |
| AI-mekaniker | Funn med bevis, neste steg, kilder og usikkerhet. Lokal kunnskapsbase og valgfri Claude-forklaring. VIN deles ikke som standard |
| ECU-utforsker | 39 moduler, busser og policybeslutning per modul. Identifikasjon (22 F1xx) bare der policyen tillater det |
| Funksjonsmatrise | 24 funksjoner etter mønster fra IIDTool og SDD, med DCX-status og policynivå |
| Konfigurasjon (CCF) | Bare dokumentasjon |
| CAN-forskning | Opptak, ID-statistikk, telleverk- og sjekksum-hypoteser, korrelasjon mot turtall, candump-eksport |
| Vedlikehold og rapporter | Servicelogg (SwiftData) og skanningsrapport som Markdown |
| Tilkobling og innstillinger | Simulator, TCP-emulator, ELM327 over BLE og DCX-gateway over BLE. Glem enhet. Nøkler i Keychain |

![AI-mekaniker](skjermbilde-mekaniker.png) ![Live data](skjermbilde-live.png)

### 3.2 DCXKit (Swift Package)

- **DCXCore:**
  - CAN-rammer og ISO-TP
  - OBD-II- og UDS-dekoding
  - policy (default deny)
  - DCX Link-rammer, fragmentering og autentisering
  - simulert bil
  - diagnosemotor
  - kunnskapsbase (BM25)
  - AI-mekaniker og Claude-klient
  - CAN-analyse
- **DCXTransport:**
  - `VehicleLink`-abstraksjon
  - BLE-kanal med gjenoppretting, statebevaring og `forgetDevice()`
  - ELM327-driver
  - TCP-kanal
  - DCX Link-klient
  - kommandolinjeverktøyet `dcx-gateway-emu`

### 3.3 ESP32-C6-gateway

- `components/dcx_core` (portabel C, ingen ESP-avhengigheter):
  - rammer, CRC-16 og fragmentering
  - SHA-256 og HMAC
  - policy
  - ISO-TP-klient
  - gatewayens tilstandsmaskin
  - RAM-logg på 4096 rammer
- `main/`:
  - TWAI-drivere for HS 500k og MS 125k. Begge starter listen-only.
  - NimBLE GATT-server med LE Secure Connections og bonding
  - batteri- og temperaturmåling
  - parkeringslogikk
  - PSK fra egen NVS-partisjon
- Sikkerhet i fastvaren:
  - Det går ikke å sende på bussen uten en autentisert klient i DIAG_READ.
  - Gatewayen sender ikke når bussen er stille (bilen sover).
  - Hver forespørsel går gjennom bilpolicyen.
  - Gatewayen faller tilbake til PASSIVE når klienten kobler fra.
- `firmware/tools/make_psk.py` lager nøkkelen og NVS-filen.

### 3.4 Forskningslab

- `dcxlab demo | serve | capture | analyze | fuzz | vectors | kb | ask`
- Simulerte ECU-er:
  - ECM og TCM med OBD og UDS
  - fire andre moduler som svarer på UDS
  - kringkasting av periodiske rammer
  - injiserte feilkoder
- AI:
  - BM25-kunnskapsbase over 254 dokumenter fra data og rapporter
  - anomalideteksjon (utenfor område, brå endring, fastlåst verdi)
  - mekaniker med samme regler som i appen
  - valgfri Claude-forklaring (`claude-opus-5-5`)
- Hver byte-sekvens i et AI-svar sjekkes mot bilpolicyen og merkes hvis den er blokkert. Ingen kode sender AI-tekst til bilen. En test sjekker at AI-pakken ikke importerer transport.

### 3.5 Status og styring (policy v2)

- `data/signal_catalog.json`: 33 signaler i 8 systemer (drivlinje, elektrisk, bremser, dører, vinduer, lys, luftfjæring, klima og varmer). Hvert signal har en simulatorprofil (syntetisk) og en bilprofil som er tom til signalet er verifisert.
- `data/control_catalog.json`: 10 styrefunksjoner og 5 avviste funksjoner. Ingen har melding for bilen ennå.
- Policy v2 i Python (`control_policy.py`), Swift (`ControlPolicy.swift`) og C-gatewayen (`dcx_control.c`), med felles testvektorer for policy, rammesjekk og signaldekoding.
- DCX Link `CONTROL_REQUEST`/`CONTROL_RESULT` (0x60/0x61) i Python-emulatoren, C-gatewayen og Swift-kodeken. Gatewayen har en generert kopi av katalogen og sjekker alt på nytt med egne bussmålinger.
- slcan-bro mot CANable (`dcxlab/slcan.py`, `dcxlab bench`): labbens eneste vei til en ekte buss. Listen-only som standard, TX bare med `--bench-ack`, bare 11-bit rammer, isolert fra gateway- og bil-policyen. For benk, aldri bil.
- Signalsøk med markører (`discover.py`, `SignalDiscovery.swift`, kommando `dcxlab discover`).
- Simulatoren kringkaster statusrammer direkte fra katalogen, og reagerer på syntetiske bryter-meldinger med egne fartsgrenser.
- Forskningsrapport 03 (`docs/research/03-signaler-og-styring.md`, `signal_findings.json`): 103 funn. Ingen offentlige D4-ID-er. ID-er fra søskenbiler ligger som `vehicle_candidates` i signalkatalogen, alltid som hypoteser. D4-fartsgrensene for luftfjæringen er dokumentert og brukt i simulatoren.
- Policy v2 krever at en bryter-melding er målt uten teller og sjekksum, og at ingen annen modul sender samme ID.
- Simulatorens syntetiske ID-er er flyttet til 0x6A0–0x6F3, bort fra publiserte JLR-ID-er.
- Appen: «Status og styring» (fra Oversikt og Mer) og «Finn signal». Automatisk tilgangshøyde kan slås på mot simulatoren. Den utløses bare når bilen settes i park, ikke når den slås på mens bilen allerede står parkert.

![Status og styring i simulator](skjermbilde-status.png)

### 3.6 Prosjekt-skills (`.claude/skills/`)

| Skill | Bruk |
|---|---|
| `d4-diag-research` | Legge inn eller kontrollere fakta om bilen, med kilde og verifiseringsnivå |
| `dcx-can-lab` | Kjøre lab, emulator, analyse, fuzzing og alle testsuiter |
| `dcx-safety-review` | Sjekkliste for endringer i policy, transport, fastvare, AI og data |

---

## 4. Testet

| Suite | Resultat | Kommando |
|---|---|---|
| Python-lab | 109 tester OK | `cd lab && python3 -m unittest discover -s tests` |
| C-kjerne (ASan/UBSan) | 509 sjekker, 0 feil | `make -C firmware/host-tests` |
| DCXKit | 75 tester OK (60 + 15) | `cd ios/Packages/DCXKit && swift test` |
| iOS-app | BUILD SUCCEEDED | `xcodebuild … -scheme DiscoveryControlX` |
| ESP32-C6-fastvare | Bygger med ESP-IDF v6.1.1, 0 advarsler med `-Wextra -Werror`. Bilbygg og benkbygg med deep sleep | `idf.py build` i `firmware/dcx-gateway` |
| Benkkort med klassisk ESP32 (WROOM-32, 4 MB) | Benkbygg flashet 27.12.2026. Starter uten krasj, CAN i listen-only uten transceiver, og annonserer som `DCX-BENCH-4296`. Macen finner tjeneste-UUID-en over BLE. Appen på en iPhone 11 Pro Max (iOS 27.2.1) er sammenkoblet, kryptert og autentisert med den offentlige labbnøkkelen. Appen koblet til igjen av seg selv 8 s etter omstart av kortet, og autentiserte på nytt 1 s etter omstart av appen. Uten benk-jumper avviste kortet alle fire forsøk fra appen. Testen avdekket et tidsavbrudd i NimBLE 30 s etter ny tilkobling, fordi fastvaren ba om kryptering på en alt kryptert forbindelse. Det er rettet og kontrollert på kortet. Ny sammenkobling etter at telefonen har glemt kortet virker, men først på tredje tilkobling i begge forsøkene. Appen teller ikke lenger tiden iOS bruker på å spørre om sammenkobling (dekket av en test i DCXKit). Bilbygg for denne brikken stopper med feil, slik det skal | Se `firmware/README.md` |
| Manuell test i simulator | Oversikt, Live, Diagnose, Mekaniker, ECU-utforsker og Status og styring virker mot simulert bil. Innvendig lys ble slått på fra appen og lest tilbake. Automatisk tilgangshøyde utløste én gang da simulatorbilen parkerte etter kjøring. Live-opptak: ta opp, lagre, forkaste, gi nytt navn, slette og dele som CSV. Den eksporterte filen var lik opptaket (320 målinger). Favorittsett: lagre, bruke, slette og beholde etter omstart | Skjermbilder i `docs/` |

**Viktige sikkerhetstester:**
- Policyvektorene er like i alle tre språk.
- Et sveip over alle UDS-tjenester bekrefter at bare lesing er tillatt mot bil.
- Fire forbudte forespørsler gir ingen CAN-sending fra gatewayen.
- Diagnose når bussen er stille gir ingen sending.
- Feil nøkkel og gjentatt AUTH blir avvist.
- Gatewayen faller tilbake til PASSIVE ved frakobling.
- AI-svar som foreslår `31 01 FF 00` blir merket med L3.
- Policy v2-vektorene er like i Python, C og Swift. Gatewayen sender ingen styring mot bilen, og ikke med gamle målinger, gjenbrukt bekreftelse eller feil modus. Ingen styrefunksjon slipper gjennom mot bilen uten verifisert opptak og verifiserte signaler. Diagnose-ID-er (0x700–0x7FF) kan aldri sendes som styring.
- Simulert bil nekter tilgangshøyde i fart, slik som den ekte.

**Ikke testet:**
- fastvaren på ESP32-C6 (flash, BLE, CAN, strøm)
- CAN på benkkortet med klassisk ESP32
- BLE mot ESP32-C6-gateway eller ELM327-adapter
- TCP-emulatoren mot appen (koden finnes, men ikke kjørt i denne økten)
- Claude API med ekte nøkkel (bare testet med falsk SDK)
- alt mot bilen

---

## 5. Usikkert

| Spørsmål | Hvorfor det betyr noe | Neste steg |
|---|---|---|
| Gir OBD-kontakten full HS-CAN-trafikk, eller filtrerer en gateway? | Passiv analyse kan være umulig fra OBD | EXP-001 |
| Hvilke diagnose-ID-er har MY2016 diesel? ID-ene kommer fra LR4 bensin (US) | ECU-utforskeren bruker dem | EXP-002, deretter 22 F1xx på verifiserte ID-er |
| Når kan MS-CAN nås fra OBD pinne 3/11, og med hvilken adapter? | Komfortmoduler (BCM, HVAC, dører) | Motstandsmåling og passiv lytting med gateway eller MX+ |
| Hvilke PID-er støtter 306DT-ECM-en, også DPF (7A/7B/7C/8B)? | DPF-overvåking | EXP-002 |
| Hvilken modul kringkaster CCF? | Kun dokumentasjon nå | Passiv logg + GAP-dokumentasjon |
| Bruker bilen smartlading? | Spenningsterskler for parkering | Logg spenning over flere turer |
| Oppfører NimBLE, TWAI og ADC seg som forventet på ekte ESP32-C6? | Koden er bare kjørt på klassisk ESP32 (oppstart, BLE og autentisering) | Flash et C6-kort og test på benk |
| Hvorfor avviser iPhone den første sammenkoblingen (`encryption change: 1288`) når telefonen har glemt kortet? Mulige årsaker: kortet har fortsatt den gamle paringen, eller appen ligger i bakgrunnen | Bare første gangs sammenkobling. Appen prøver igjen av seg selv | Gjenta med appen i forgrunnen, og med slettet paring på kortet |
| Hvilestrøm for gatewayen | Krav: ≤ 1 mA ved parkering | Mål på benk |
| Bruker D4 2016 11-bit eller 29-bit ID-er? D3 bruker 29-bit (sannsynlig) | Avgjør hvilke kandidater som er relevante | IDE-biten i opptaket fra EXP-001 |
| Hvilke biter viser dører, vinduer, lys, gir, parkeringsbrems og luftfjæring? Ingen offentlige D4-ID-er finnes. Søskenbiler bruker blant annet 0x337 (dører), 0x295 (turtall), 0x477 (tenning) og 0x3B9 (EPB) | Statusskjermen og forutsetningene for styring | EXP-003 med «Finn signal», som viser kandidatene som hint |
| Sender høydebryteren og nøkkelens vindusfunksjon en melding på bussen? Kildene er uenige om høydebryteren er kablet eller sitter på HS CAN (S350) | Avgjør om policy v2-styring er mulig. Meldinger med teller, sjekksum eller en annen sender kan ikke brukes | EXP-004 og EXP-005 |
| Har bilen en vatermodus eller automatisk tilgangshøyde fra fabrikk? Ikke funnet for D4 (rapport 03 §3.1). Finnes på Velar 2021 | DCX må ha egen logikk i gatewayen | Ingen. Bekreft i bilens meny |
| Hvilken melding styrer motorvarmeren (FFBH) på MS CAN? | Fjernstart fra appen | Passiv logg mens tidsuret starter varmeren |

---

## 6. Maskinvarebehov

**Fase 1 (nå, uten lodding):**
- En BLE OBD-adapter:
  - **vLinker MC+** når MS-CAN trengs
  - **OBDLink CX** for bare HS-CAN
- **CANable 2.0** med SavvyCAN på Mac for passiv lytting på benk og verifisering av listen-only.
- Batterilader eller stabil strømforsyning ved lange økter.

**Fase 2 (egen gateway):**

| Komponent | Valg |
|---|---|
| MCU | ESP32-C6-WROOM-1-N8 (devkit for benk) |
| Transceiver | 2 × TCAN1042HGV-Q1 |
| Strøm | LMR36506-Q1 (3,3 V), TPS7B81-Q1 (5 V med EN) |
| Vern | Sikring, revers-vern, SMCJ26A TVS, CAN-ESD-dioder |
| Måleutstyr | µA-meter, strømbegrenset labbforsyning |

Detaljer: [hardware/README.md](../hardware/README.md). Ingenting skal i bilen før hvilestrøm, vekking og vern er målt.

---

## 7. Isolerte eksperimenter

Eksperimentene ligger i `lab/experiments/`. De følger arbeidsflyten spørsmål → hypotese → eksperiment → observasjon.

| ID | Miljø | Nivå | Spørsmål |
|---|---|---|---|
| EXP-001 | vehicle-passive | L0 | Hvilke CAN-ID-er går på HS-CAN, med hvilken periode? |
| EXP-002 | vehicle-read | L1 | Hvilke mode 01-PID-er støtter ECM, og hvilke moduler svarer på 0x7DF? |
| EXP-003 | vehicle-passive | L0 | Hvilke biter viser dører, vinduer, lys, gir, parkeringsbrems og luftfjæringshøyde? |
| EXP-004 | vehicle-passive | L0 | Hvilken melding sender høydebryteren for luftfjæringen? |
| EXP-005 | vehicle-passive | L0 | Hvilke meldinger gir global vindusåpning/-lukking og innvendig lys? |

I labben (allerede gjort):
- fuzzing av egne parsere (DCX Link, ISO-TP, OBD/UDS-dekoding) og av simulatoren
- syntetiske CAN-opptak med telleverk og sjekksum, med analyse som finner dem som hypoteser

**Merk:** Forskningsrapport 01 foreslår en begrenset ID-skanning (0x700–0x7F7 med 3E 00). Policy v1 tillater ikke det mot uverifiserte adresser. Skanningen krever en egen beslutning og en egen policyutvidelse med testvektorer.

---

## 8. Sammenligning med GAP IIDTool

IIDTool er brukt som funksjonell inspirasjon. DCX kopierer ingen protokoll eller kode.

| IIDTool-funksjon | DCX nå |
|---|---|
| Feilkoder alle systemer | Implementert. Lesing fra alle moduler som svarer. Sletting er blokkert |
| Live data | Implementert for standard PID-er. Produsentdata er under forskning (L2-lesing) |
| Sanntidslogging av live-data, favorittsett, e-post/CSV-eksport | Implementert som les-bare: live-opptak med logger på disk, CSV-eksport via deling, favorittsett av PID-er. Opptak lagrer kun alt-leste verdier |
| ECU-info | Implementert (22 F1xx) bare på verifiserte adresser |
| EAS-høyde, kalibrering og servicemodus | Bare dokumentasjon (L3/L4). Høydevalg som bilens egen bryter (hev, senk, tilgang) planlegges med policy v2 |
| Status for dører, vinduer, lys og luftfjæring | Skjerm og signalsøk implementert. Bilsignalene må finnes med EXP-003 |
| EPB-service, servicereset, batteribytte | Bare dokumentasjon (L3) |
| CCF-redigering | Bare dokumentasjon (L4). Skal ikke skrives |
| ECU-flash, nøkler | Aldri |
| BLE-app på iPhone | Implementert (Core Bluetooth, egen gateway eller ELM327) |
| — | **I tillegg:** passiv CAN-forskning, AI-mekaniker med kilder, lab med simulator, anomalideteksjon og vedlikeholdslogg |

---

## 9. Prioriteringer

1. **Kjør EXP-002 med kommersiell adapter.** Les VIN, PID-støtte og feilkoder (bare L1). Oppdater `data/obd_pids.json`.
2. **Kjør EXP-001 med CANable eller adapter i monitor-modus.** Dette avklarer om OBD-kontakten gir rå trafikk.
3. **Kjør EXP-003 med gatewayen** når den er testet på benk. Finn statussignalene med «Finn signal» og bekreft dem i et nytt opptak.
4. **Gjenta BLE-testen på et ESP32-C6-kort,** som er brikken for bilen. Sammenkobling og autentisering fra en ekte iPhone virker på benkkortet (klassisk ESP32).
5. **Sett opp gatewayen på benk** mot CANable og simulator. Mål listen-only, autentisering og hvilestrøm. slcan-broen (`dcxlab bench`) er laget; mål den mot CANable på benk.
6. **Verifiser diagnose-ID-er** med 22 F1xx. Flytt hver ID fra *Sannsynlig* til *Verifisert* i ECU-matrisen bare med lagret logg.
7. **Produsentdata (L2):** Finn DID-er for DPF-sot og luftfjæringshøyde ved å logge IIDTool passivt, hvis du har tilgang til IIDTool.
8. **Ta opp bryter-meldinger (EXP-004, EXP-005).** `CONTROL_REQUEST` finnes i gatewayen. Test sending på benk før noe sendes til bilen.
9. **Prototype av kretskort (rev A)** etter benkmålinger.
10. **TestFlight-bygg** når BLE er verifisert mot ekte maskinvare.

---

## 10. Hvordan kjøre

```bash
cd lab && python3 -m dcxlab demo
cd lab && python3 -m dcxlab serve          # deretter Mer → Tilkobling → «Gateway-emulator (TCP)» i appen
cd lab && python3 -m dcxlab ask "Hva betyr P2002?"
cd lab && python3 -m dcxlab bench /dev/tty.usbmodem1411                 # lytt på benk-buss (CANable, listen-only)
cd lab && python3 -m dcxlab bench /dev/tty.usbmodem1411 --uds 7E0 7E8 2EF1900102 --bench-ack  # skriv på benk
make -C firmware/host-tests
open ios/DiscoveryControlX.xcodeproj
```

For Claude-forklaringer i labben:

```bash
pip install anthropic
ant auth login   # eller sett ANTHROPIC_API_KEY
python3 -m dcxlab ask "Hvorfor får jeg P0087?" --llm
```

I appen legger du API-nøkkelen inn under Mer → Innstillinger. Den lagres i Keychain.
